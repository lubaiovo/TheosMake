package main

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/sha256"
	"debug/pe"
	"encoding/binary"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func testPackage(t *testing.T, files map[string]string) string {
	t.Helper()
	var buf bytes.Buffer
	w := zip.NewWriter(&buf)
	for name, data := range files {
		f, e := w.Create(name)
		if e != nil {
			t.Fatal(e)
		}
		f.Write([]byte(data))
	}
	if e := w.Close(); e != nil {
		t.Fatal(e)
	}
	data := append(make([]byte, 1024), buf.Bytes()...)
	var footer [footerSize]byte
	copy(footer[:16], packageMagic)
	binary.LittleEndian.PutUint64(footer[16:24], 1024)
	binary.LittleEndian.PutUint64(footer[24:32], uint64(buf.Len()))
	hash := sha256.Sum256(buf.Bytes())
	copy(footer[32:], hash[:])
	name := filepath.Join(t.TempDir(), "setup.exe")
	if e := os.WriteFile(name, append(data, footer[:]...), 0600); e != nil {
		t.Fatal(e)
	}
	return name
}

func TestOfflinePackageIntegrityAndExtraction(t *testing.T) {
	name := testPackage(t, map[string]string{"runtime/中文目录/header.h": "content\n", "metadata.json": "{}"})
	p, e := openPackageFile(name)
	if e != nil {
		t.Fatal(e)
	}
	defer p.file.Close()
	if e = p.verify(context.Background(), func(int) {}); e != nil {
		t.Fatal(e)
	}
	dest := t.TempDir()
	if e = p.extract(context.Background(), dest, func(int, string) {}); e != nil {
		t.Fatal(e)
	}
	got, e := os.ReadFile(filepath.Join(dest, "runtime", "中文目录", "header.h"))
	if e != nil || string(got) != "content\n" {
		t.Fatalf("extraction: %q %v", got, e)
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if p.verify(ctx, func(int) {}) == nil {
		t.Fatal("ignored cancellation")
	}
}

func TestCorruptedOrTruncatedPackageRejected(t *testing.T) {
	name := testPackage(t, map[string]string{"a": "content"})
	data, _ := os.ReadFile(name)
	data[1024+30] ^= 1
	if e := os.WriteFile(name, data, 0600); e != nil {
		t.Fatal(e)
	}
	p, e := openPackageFile(name)
	if e == nil {
		defer p.file.Close()
		if p.verify(context.Background(), func(int) {}) == nil {
			t.Fatal("corrupted data accepted")
		}
	}
	if e = os.WriteFile(name, data[:len(data)-1], 0600); e != nil {
		t.Fatal(e)
	}
	if p, e = openPackageFile(name); e == nil {
		p.file.Close()
		t.Fatal("truncated footer accepted")
	}
}

func TestZipEscapeAndWindowsAliasRejected(t *testing.T) {
	for _, name := range []string{"../escape", "/absolute", "C:/escape", `dir\escape`, "dir/../escape", "file:stream", "dir./a", "dir/a ", "CON.txt", "a/NUL", "lpt1.h", "COM¹.h", "LPT²", "dir//a", "a\x00b"} {
		t.Run(strings.ReplaceAll(name, "/", "_"), func(t *testing.T) {
			if _, e := safeEntryName(name); e == nil {
				t.Fatalf("accepted %q", name)
			}
		})
	}
	for _, files := range []map[string]string{{"A.h": "1", "a.h": "2"}, {"dir": "file", "dir/header.h": "2"}, {"../escape": "bad"}} {
		name := testPackage(t, files)
		if p, e := openPackageFile(name); e == nil {
			p.file.Close()
			t.Fatal("unsafe archive accepted")
		}
	}
}

func TestUnsafeDestinationsRejected(t *testing.T) {
	for _, name := range []string{`C:\`, `.`, `C:\has space\TheosMake`, `\\server\share\TheosMake`, `C:\somewhere\NUL`, `C:\somewhere\bad.`} {
		if _, e := validateDestination(name); e == nil {
			t.Errorf("accepted destination %q", name)
		}
	}
}

// These fixtures contain structurally valid WIN_CERTIFICATE records with
// deliberately invalid signature bytes. They exercise footer location only;
// none is an Authenticode signature or evidence of publisher authentication.
func testCertificatePackage(t *testing.T, padding int) (string, []byte, int, int, int) {
	t.Helper()
	exe, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	prefix, err := os.ReadFile(exe)
	if err != nil {
		t.Fatal(err)
	}
	image, err := pe.NewFile(bytes.NewReader(prefix))
	if err != nil {
		t.Fatal(err)
	}
	defer image.Close()
	peOffset := int(binary.LittleEndian.Uint32(prefix[0x3c:0x40]))
	optionalOffset := peOffset + 4 + 20
	directoryOffset := 0
	switch image.OptionalHeader.(type) {
	case *pe.OptionalHeader64:
		directoryOffset = optionalOffset + 112
	case *pe.OptionalHeader32:
		directoryOffset = optionalOffset + 96
	default:
		t.Fatal("test executable has no supported optional header")
	}
	slot := directoryOffset + pe.IMAGE_DIRECTORY_ENTRY_SECURITY*8
	unsigned := testPackage(t, map[string]string{"runtime/test.h": "offline payload\n"})
	original, err := os.ReadFile(unsigned)
	if err != nil {
		t.Fatal(err)
	}
	payload := original[1024 : len(original)-footerSize]
	extra := (8 - (len(prefix)+len(payload)+footerSize+padding)%8) % 8
	prefix = append(prefix, make([]byte, extra)...)
	var footer [footerSize]byte
	copy(footer[:16], packageMagic)
	binary.LittleEndian.PutUint64(footer[16:24], uint64(len(prefix)))
	binary.LittleEndian.PutUint64(footer[24:32], uint64(len(payload)))
	hash := sha256.Sum256(payload)
	copy(footer[32:], hash[:])
	data := append(prefix, payload...)
	footerOffset := len(data)
	data = append(data, footer[:]...)
	data = append(data, make([]byte, padding)...)
	certificateOffset := len(data)
	certificate := make([]byte, 24)
	binary.LittleEndian.PutUint32(certificate[:4], 17)
	binary.LittleEndian.PutUint16(certificate[4:6], 0x200)
	binary.LittleEndian.PutUint16(certificate[6:8], 2)
	copy(certificate[8:], "not-a-sig")
	data = append(data, certificate...)
	binary.LittleEndian.PutUint32(data[slot:slot+4], uint32(certificateOffset))
	binary.LittleEndian.PutUint32(data[slot+4:slot+8], uint32(len(certificate)))
	name := filepath.Join(t.TempDir(), "certificate-table-placeholder.exe")
	if err := os.WriteFile(name, data, 0600); err != nil {
		t.Fatal(err)
	}
	return name, data, slot, certificateOffset, footerOffset
}

func TestPackageFooterBeforeCertificateTable(t *testing.T) {
	for padding := 0; padding < 8; padding++ {
		t.Run(fmt.Sprintf("alignment-%d", padding), func(t *testing.T) {
			name, _, _, _, footerOffset := testCertificatePackage(t, padding)
			p, err := openPackageFile(name)
			if err != nil {
				t.Fatal(err)
			}
			defer p.file.Close()
			if p.offset+p.length != int64(footerOffset) {
				t.Fatal("payload range did not end at footer")
			}
			if err := p.verify(context.Background(), func(int) {}); err != nil {
				t.Fatal(err)
			}
			dest := t.TempDir()
			if err := p.extract(context.Background(), dest, func(int, string) {}); err != nil {
				t.Fatal(err)
			}
			content, err := os.ReadFile(filepath.Join(dest, "runtime", "test.h"))
			if err != nil || string(content) != "offline payload\n" {
				t.Fatalf("extraction: %q %v", content, err)
			}
		})
	}
}

func TestMalformedCertificateTableRejected(t *testing.T) {
	_, fixture, slot, certificateOffset, footerOffset := testCertificatePackage(t, 3)
	tests := []struct {
		name   string
		mutate func([]byte) []byte
	}{
		{"truncated-file", func(b []byte) []byte { return b[:len(b)-1] }},
		{"out-of-bounds-offset", func(b []byte) []byte { binary.LittleEndian.PutUint32(b[slot:], uint32(len(b)+8)); return b }},
		{"out-of-bounds-size", func(b []byte) []byte { binary.LittleEndian.PutUint32(b[slot+4:], ^uint32(0)); return b }},
		{"table-does-not-end-at-eof", func(b []byte) []byte { return append(b, 0) }},
		{"unaligned-offset", func(b []byte) []byte { binary.LittleEndian.PutUint32(b[slot:], uint32(certificateOffset+1)); return b }},
		{"too-short-table", func(b []byte) []byte { binary.LittleEndian.PutUint32(b[slot+4:], 4); return b }},
		{"truncated-record", func(b []byte) []byte { binary.LittleEndian.PutUint32(b[certificateOffset:], 25); return b }},
		{"short-record", func(b []byte) []byte { binary.LittleEndian.PutUint32(b[certificateOffset:], 7); return b }},
		{"invalid-revision", func(b []byte) []byte { binary.LittleEndian.PutUint16(b[certificateOffset+4:], 0); return b }},
		{"nonzero-table-alignment", func(b []byte) []byte { b[certificateOffset-1] = 1; return b }},
		{"nonzero-record-alignment", func(b []byte) []byte { b[len(b)-1] = 1; return b }},
		{"payload-must-end-at-footer", func(b []byte) []byte {
			binary.LittleEndian.PutUint64(b[footerOffset+24:], uint64(footerOffset))
			return b
		}},
		{"footer-too-far-before-table", func(b []byte) []byte {
			b = append(append(append([]byte{}, b[:certificateOffset]...), make([]byte, 8)...), b[certificateOffset:]...)
			binary.LittleEndian.PutUint32(b[slot:], uint32(certificateOffset+8))
			return b
		}},
	}
	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			name := filepath.Join(t.TempDir(), "malformed.exe")
			data := test.mutate(append([]byte{}, fixture...))
			if err := os.WriteFile(name, data, 0600); err != nil {
				t.Fatal(err)
			}
			if p, err := openPackageFile(name); err == nil {
				p.file.Close()
				t.Fatal("malformed certificate layout accepted")
			}
		})
	}
}

func TestEOFFooterHasPriorityOverCertificateDirectory(t *testing.T) {
	_, fixture, _, _, _ := testCertificatePackage(t, 0)
	// An apparent new EOF footer must be validated strictly. It cannot cause
	// fallback to the older valid footer when its payload range is invalid.
	footer := make([]byte, footerSize)
	copy(footer[:16], packageMagic)
	binary.LittleEndian.PutUint64(footer[16:], 1024)
	binary.LittleEndian.PutUint64(footer[24:], 1)
	data := append(fixture, footer...)
	name := filepath.Join(t.TempDir(), "invalid-eof-footer.exe")
	if err := os.WriteFile(name, data, 0600); err != nil {
		t.Fatal(err)
	}
	if p, err := openPackageFile(name); err == nil {
		p.file.Close()
		t.Fatal("invalid EOF footer was bypassed")
	}
}
