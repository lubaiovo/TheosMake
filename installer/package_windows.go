package main

import (
	"archive/zip"
	"context"
	"crypto/sha256"
	"debug/pe"
	"encoding/binary"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"time"
)

const packageMagic = "THEOSMAKEPKG0001"
const footerSize = 64

type packageReader struct {
	file           *os.File
	reader         *zip.Reader
	offset, length int64
	hash           [32]byte
	total          uint64
}

func openPackage() (*packageReader, error) {
	name, err := os.Executable()
	if err != nil {
		return nil, err
	}
	return openPackageFile(name)
}

func openPackageFile(name string) (_ *packageReader, err error) {
	f, err := os.Open(name)
	if err != nil {
		return nil, err
	}
	defer func() {
		if err != nil {
			f.Close()
		}
	}()
	st, err := f.Stat()
	if err != nil {
		return nil, err
	}
	if st.Size() < footerSize {
		return nil, fmt.Errorf("安装文件不完整：缺少离线环境包")
	}
	b, footerOffset, err := locatePackageFooter(f, st.Size())
	if err != nil {
		return nil, err
	}
	off, size := binary.LittleEndian.Uint64(b[16:24]), binary.LittleEndian.Uint64(b[24:32])
	end := uint64(footerOffset)
	if off < 1024 || off >= end || size != end-off {
		return nil, fmt.Errorf("离线包范围无效")
	}
	p := &packageReader{file: f, offset: int64(off), length: int64(size)}
	copy(p.hash[:], b[32:64])
	p.reader, err = zip.NewReader(io.NewSectionReader(f, p.offset, p.length), p.length)
	if err != nil {
		return nil, fmt.Errorf("读取离线包失败：%w", err)
	}
	p.total, err = validateEntries(p.reader.File)
	if err != nil {
		return nil, err
	}
	return p, nil
}

// Signing the completed EXE appends an aligned WIN_CERTIFICATE table after our
// footer. The security directory's VirtualAddress is a file offset, unlike the
// other PE data directories. This locates the payload; it does not authenticate
// a signature or identify a publisher. Windows/Authenticode performs that job.
func locatePackageFooter(f *os.File, fileSize int64) ([footerSize]byte, int64, error) {
	var footer [footerSize]byte
	if _, err := f.ReadAt(footer[:], fileSize-footerSize); err != nil {
		return footer, 0, err
	}
	if string(footer[:16]) == packageMagic {
		return footer, fileSize - footerSize, nil
	}
	image, err := pe.NewFile(f)
	if err != nil {
		return footer, 0, fmt.Errorf("安装文件缺少有效的离线环境包，请重新下载完整 EXE")
	}
	defer image.Close() // NewFile does not own or close the underlying os.File.
	var security pe.DataDirectory
	var headerSize uint32
	switch header := image.OptionalHeader.(type) {
	case *pe.OptionalHeader64:
		if header.NumberOfRvaAndSizes <= pe.IMAGE_DIRECTORY_ENTRY_SECURITY {
			return footer, 0, fmt.Errorf("PE 文件未声明证书目录")
		}
		security, headerSize = header.DataDirectory[pe.IMAGE_DIRECTORY_ENTRY_SECURITY], header.SizeOfHeaders
	case *pe.OptionalHeader32:
		if header.NumberOfRvaAndSizes <= pe.IMAGE_DIRECTORY_ENTRY_SECURITY {
			return footer, 0, fmt.Errorf("PE 文件未声明证书目录")
		}
		security, headerSize = header.DataDirectory[pe.IMAGE_DIRECTORY_ENTRY_SECURITY], header.SizeOfHeaders
	default:
		return footer, 0, fmt.Errorf("PE 可选头无效")
	}
	start, length := uint64(security.VirtualAddress), uint64(security.Size)
	if start < 1024+footerSize || start&7 != 0 || length < 8 || length&7 != 0 ||
		start > uint64(fileSize) || length > uint64(fileSize)-start || start+length != uint64(fileSize) {
		return footer, 0, fmt.Errorf("PE 证书表范围无效或文件被截断")
	}
	if uint64(headerSize) > start {
		return footer, 0, fmt.Errorf("PE 证书表与文件头重叠")
	}
	for _, section := range image.Sections {
		if uint64(section.Offset)+uint64(section.Size) > start {
			return footer, 0, fmt.Errorf("PE 证书表与节数据重叠")
		}
	}
	if err := validateCertificateTable(f, start, length); err != nil {
		return footer, 0, err
	}
	// SignTool inserts only the 0..7 zero bytes needed to align the table.
	// Searching this bounded interval keeps arbitrary trailing overlays invalid.
	for padding := int64(0); padding < 8; padding++ {
		position := int64(start) - padding - footerSize
		if _, err := f.ReadAt(footer[:], position); err != nil {
			return footer, 0, err
		}
		if string(footer[:16]) != packageMagic {
			continue
		}
		var zeros [7]byte
		if padding != 0 {
			if _, err := f.ReadAt(zeros[:padding], int64(start)-padding); err != nil {
				return footer, 0, err
			}
			for _, value := range zeros[:padding] {
				if value != 0 {
					return footer, 0, fmt.Errorf("PE 证书表前的对齐填充无效")
				}
			}
		}
		return footer, position, nil
	}
	return footer, 0, fmt.Errorf("PE 证书表前未找到有效的离线包页脚")
}

func validateCertificateTable(f *os.File, start, length uint64) error {
	end := start + length
	for position, count := start, 0; position < end; count++ {
		// Real signing chains use a handful of records. Bound malformed input
		// independently of the file size before walking certificate records.
		if count >= 1024 || end-position < 8 {
			return fmt.Errorf("PE 证书表记录无效")
		}
		var header [8]byte
		if _, err := f.ReadAt(header[:], int64(position)); err != nil {
			return err
		}
		size := uint64(binary.LittleEndian.Uint32(header[:4]))
		revision := binary.LittleEndian.Uint16(header[4:6])
		if size < 8 || size > end-position || (revision != 0x100 && revision != 0x200) {
			return fmt.Errorf("PE 证书记录长度或版本无效")
		}
		aligned := (size + 7) &^ uint64(7)
		if aligned > end-position {
			return fmt.Errorf("PE 证书记录被截断")
		}
		var zeros [7]byte
		padding := aligned - size
		if padding != 0 {
			if _, err := f.ReadAt(zeros[:padding], int64(position+size)); err != nil {
				return err
			}
			for _, value := range zeros[:padding] {
				if value != 0 {
					return fmt.Errorf("PE 证书记录对齐填充无效")
				}
			}
		}
		position += aligned
	}
	return nil
}

func safeEntryName(name string) (string, error) {
	if name == "" || strings.ContainsAny(name, "\\:\x00") || strings.HasPrefix(name, "/") {
		return "", fmt.Errorf("不安全的包内路径：%q", name)
	}
	name = strings.TrimSuffix(name, "/")
	for _, part := range strings.Split(name, "/") {
		if part == "" || part == "." || part == ".." || strings.TrimRight(part, " .") != part || strings.ContainsAny(part, "<>\"|?*") {
			return "", fmt.Errorf("不安全的包内路径：%q", name)
		}
		for _, r := range part {
			if r < 32 {
				return "", fmt.Errorf("包内路径含控制字符")
			}
		}
		base := strings.ToUpper(strings.SplitN(part, ".", 2)[0])
		runes := []rune(base)
		if base == "CON" || base == "PRN" || base == "AUX" || base == "NUL" || base == "CONIN$" || base == "CONOUT$" || (len(runes) == 4 && (strings.HasPrefix(base, "COM") || strings.HasPrefix(base, "LPT")) && strings.ContainsRune("123456789¹²³", runes[3])) {
			return "", fmt.Errorf("包内路径含 Windows 保留名：%q", name)
		}
	}
	return filepath.FromSlash(name), nil
}

func validateEntries(files []*zip.File) (uint64, error) {
	if len(files) == 0 || len(files) > 200000 {
		return 0, fmt.Errorf("环境包文件数无效")
	}
	seen := make(map[string]bool, len(files))
	var total uint64
	for _, f := range files {
		n, err := safeEntryName(f.Name)
		if err != nil {
			return 0, err
		}
		if f.Mode()&(os.ModeSymlink|os.ModeDevice|os.ModeNamedPipe|os.ModeSocket) != 0 {
			return 0, fmt.Errorf("环境包不允许符号链接或特殊文件：%s", f.Name)
		}
		key := strings.ToLower(n)
		if _, ok := seen[key]; ok {
			return 0, fmt.Errorf("环境包存在重复路径：%s", f.Name)
		}
		seen[key] = f.FileInfo().IsDir()
		if f.UncompressedSize64 > 32<<30 || total > (128<<30)-f.UncompressedSize64 {
			return 0, fmt.Errorf("环境包解压大小超出限制")
		}
		total += f.UncompressedSize64
	}
	for key := range seen {
		for parent := filepath.Dir(key); parent != "."; parent = filepath.Dir(parent) {
			if dir, ok := seen[parent]; ok && !dir {
				return 0, fmt.Errorf("环境包存在文件/目录冲突：%s", key)
			}
		}
	}
	return total, nil
}

func (p *packageReader) verify(ctx context.Context, progress func(int)) error {
	h := sha256.New()
	r := io.NewSectionReader(p.file, p.offset, p.length)
	buf := make([]byte, 1<<20)
	var done int64
	last := time.Time{}
	for {
		if err := ctx.Err(); err != nil {
			return err
		}
		n, err := r.Read(buf)
		if n > 0 {
			h.Write(buf[:n])
			done += int64(n)
		}
		if time.Since(last) > 100*time.Millisecond {
			progress(int(done * 12 / p.length))
			last = time.Now()
		}
		if err == io.EOF {
			break
		}
		if err != nil {
			return err
		}
	}
	if string(h.Sum(nil)) != string(p.hash[:]) {
		return fmt.Errorf("离线包 SHA-256 校验失败，安装文件可能损坏，请重新下载")
	}
	progress(12)
	return nil
}

func (p *packageReader) extract(ctx context.Context, root string, progress func(int, string)) error {
	var done uint64
	last := time.Time{}
	for _, f := range p.reader.File {
		if err := ctx.Err(); err != nil {
			return err
		}
		rel, err := safeEntryName(f.Name)
		if err != nil {
			return err
		}
		name := filepath.Join(root, rel)
		if !strings.HasPrefix(strings.ToLower(name), strings.ToLower(root+string(os.PathSeparator))) {
			return fmt.Errorf("拒绝越界解压")
		}
		if f.FileInfo().IsDir() {
			if err = os.MkdirAll(name, 0700); err != nil {
				return err
			}
			continue
		}
		if err = os.MkdirAll(filepath.Dir(name), 0700); err != nil {
			return err
		}
		r, err := f.Open()
		if err != nil {
			return err
		}
		out, err := os.OpenFile(name, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
		if err != nil {
			r.Close()
			return err
		}
		n, copyErr := io.Copy(out, &contextReader{ctx: ctx, r: io.LimitReader(r, int64(f.UncompressedSize64)+1)})
		closeErr := out.Close()
		r.Close()
		if copyErr != nil {
			return fmt.Errorf("解压 %s：%w", f.Name, copyErr)
		}
		if closeErr != nil {
			return closeErr
		}
		if uint64(n) != f.UncompressedSize64 {
			return fmt.Errorf("文件大小校验失败：%s", f.Name)
		}
		done += uint64(n)
		if time.Since(last) > 100*time.Millisecond {
			progress(13+int(done*47/max(p.total, 1)), f.Name)
			last = time.Now()
		}
	}
	progress(60, "")
	return nil
}

type contextReader struct {
	ctx context.Context
	r   io.Reader
}

func (r *contextReader) Read(b []byte) (int, error) {
	if err := r.ctx.Err(); err != nil {
		return 0, err
	}
	return r.r.Read(b)
}
