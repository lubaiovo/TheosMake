package main

import (
	"archive/tar"
	"bufio"
	"compress/gzip"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"
)

func controlFields(body []byte) (map[string]string, error) {
	fields := map[string]string{}
	scanner := bufio.NewScanner(strings.NewReader(string(body)))
	last := ""
	for scanner.Scan() {
		line := strings.TrimSuffix(scanner.Text(), "\r")
		if strings.TrimSpace(line) == "" {
			continue
		}
		if strings.HasPrefix(line, " ") || strings.HasPrefix(line, "\t") {
			if last == "" {
				return nil, errors.New("control continuation without field")
			}
			fields[last] += "\n" + line
			continue
		}
		key, value, ok := strings.Cut(line, ":")
		if !ok {
			return nil, fmt.Errorf("invalid control line %q", line)
		}
		key = strings.ToLower(strings.TrimSpace(key))
		if _, ok := fields[key]; ok {
			return nil, fmt.Errorf("duplicate control field %s", key)
		}
		fields[key] = strings.TrimSpace(value)
		last = key
	}
	if err := scanner.Err(); err != nil {
		return nil, err
	}
	for _, key := range []string{"package", "version", "architecture", "maintainer", "description"} {
		if fields[key] == "" {
			return nil, fmt.Errorf("control missing required field %s", key)
		}
	}
	if !regexp.MustCompile(`^[a-z0-9][a-z0-9+.-]+$`).MatchString(fields["package"]) {
		return nil, errors.New("invalid Debian package name")
	}
	if !regexp.MustCompile(`^[a-zA-Z0-9][a-zA-Z0-9+:.~\-]*$`).MatchString(fields["version"]) {
		return nil, errors.New("invalid Debian version")
	}
	if !regexp.MustCompile(`^[a-z0-9][a-z0-9\-]*$`).MatchString(fields["architecture"]) {
		return nil, errors.New("invalid Debian architecture")
	}
	return fields, nil
}

// controlFieldValue mirrors grep -i "^Name:" control | cut -d' ' -f2- as used
// by Theos, including how $(shell) joins several matching lines.
func controlFieldValue(body []byte, name string) string {
	var values []string
	prefix := name + ":"
	for _, line := range strings.Split(string(body), "\n") {
		line = strings.TrimSuffix(line, "\r")
		if len(line) < len(prefix) || !strings.EqualFold(line[:len(prefix)], prefix) {
			continue
		}
		if _, value, ok := strings.Cut(line, " "); ok {
			line = value
		}
		values = append(values, line)
	}
	return strings.Join(values, " ")
}

func printControlField(args []string) error {
	if len(args) != 2 {
		return errors.New("control-field expects a field name and a control file")
	}
	body, err := os.ReadFile(args[1])
	if err != nil {
		return err
	}
	fmt.Println(controlFieldValue(body, args[0]))
	return nil
}

func packageMode(name string, info os.FileInfo, path string) int64 {
	if info.IsDir() {
		return 0755
	}
	if info.Mode()&os.ModeSymlink != 0 {
		return 0777
	}
	base := filepath.Base(name)
	for _, script := range []string{"preinst", "postinst", "prerm", "postrm", "config", "extrainst_"} {
		if base == script && strings.HasPrefix(name, "DEBIAN/") {
			return 0755
		}
	}
	if info.Mode().Perm()&0111 != 0 {
		return 0755
	}
	if f, err := os.Open(path); err == nil {
		defer f.Close()
		var prefix [4]byte
		n, _ := f.Read(prefix[:])
		if n >= 2 && string(prefix[:2]) == "#!" {
			return 0755
		}
		if n == 4 && (string(prefix[:]) == "\xcf\xfa\xed\xfe" || string(prefix[:]) == "\xca\xfe\xba\xbe") {
			return 0755
		}
	}
	return 0644
}

// debSymlinkTarget converts a symlink target read on Windows into the POSIX
// form stored in a Debian archive. os.Symlink on Windows rewrites '/' to '\'
// in the stored target, so os.Readlink returns backslashes that would be
// literal filename characters on iOS. Targets that only make sense on the
// build host (drive letters, UNC or NT object paths) cannot be packaged.
func debSymlinkTarget(target string) (string, error) {
	if target == "" {
		return "", errors.New("symlink has an empty target")
	}
	if strings.HasPrefix(target, `\??\`) || strings.HasPrefix(target, `\\`) || strings.HasPrefix(target, "//") || filepath.VolumeName(target) != "" {
		return "", fmt.Errorf("symlink target %q is a Windows host path; use a relative target or a device path such as /var/jb/usr/lib", target)
	}
	return strings.ReplaceAll(target, `\`, "/"), nil
}

// unsafeArchivePath reports whether a tar member name could escape the
// extraction root: an absolute name or any ".." path component.
func unsafeArchivePath(name string) bool {
	clean := strings.TrimPrefix(name, "./")
	if strings.HasPrefix(clean, "/") {
		return true
	}
	for _, part := range strings.Split(clean, "/") {
		if part == ".." {
			return true
		}
	}
	return false
}

func archiveTree(stage string, control bool, level int, epoch *time.Time, modes map[string]string) (string, error) {
	f, err := os.CreateTemp("", "theosmake-archive-*.tar.gz")
	if err != nil {
		return "", err
	}
	name := f.Name()
	success := false
	defer func() {
		f.Close()
		if !success {
			os.Remove(name)
		}
	}()
	gz, err := gzip.NewWriterLevel(f, level)
	if err != nil {
		return "", err
	}
	tw := tar.NewWriter(gz)
	root := stage
	if control {
		root = filepath.Join(stage, "DEBIAN")
	}
	err = filepath.WalkDir(root, func(path string, d os.DirEntry, walkErr error) error {
		if walkErr != nil {
			return walkErr
		}
		rel, err := filepath.Rel(root, path)
		if err != nil {
			return err
		}
		if !control && rel == "DEBIAN" {
			return filepath.SkipDir
		}
		if rel == "." {
			return nil
		}
		info, err := os.Lstat(path)
		if err != nil {
			return err
		}
		link := ""
		if info.Mode()&os.ModeSymlink != 0 {
			link, err = os.Readlink(path)
			if err != nil {
				return err
			}
			if link, err = debSymlinkTarget(link); err != nil {
				return fmt.Errorf("%s: %w", filepath.ToSlash(rel), err)
			}
		}
		h, err := tar.FileInfoHeader(info, link)
		if err != nil {
			return err
		}
		h.Name = "./" + filepath.ToSlash(rel)
		h.Uid = 0
		h.Gid = 0
		h.Uname = "root"
		h.Gname = "root"
		modeName := filepath.ToSlash(rel)
		if control {
			modeName = "DEBIAN/" + modeName
		}
		h.Mode = packageMode(modeName, info, path)
		if override, ok := modes[modeName]; ok {
			mode, err := strconv.ParseInt(override, 8, 32)
			if err != nil || mode < 0 || mode > 07777 {
				return fmt.Errorf("invalid mode %q for %s", override, modeName)
			}
			h.Mode = mode
		}
		if epoch != nil {
			h.ModTime = *epoch
		}
		h.AccessTime = time.Time{}
		h.ChangeTime = time.Time{}
		if err = tw.WriteHeader(h); err != nil {
			return err
		}
		if info.Mode().IsRegular() {
			source, err := os.Open(path)
			if err != nil {
				return err
			}
			_, err = io.Copy(tw, source)
			closeErr := source.Close()
			if err != nil {
				return err
			}
			return closeErr
		}
		return nil
	})
	if err != nil {
		return "", err
	}
	if err = tw.Close(); err != nil {
		return "", err
	}
	if err = gz.Close(); err != nil {
		return "", err
	}
	if err = f.Close(); err != nil {
		return "", err
	}
	success = true
	return name, nil
}

func arMember(writer io.Writer, name string, reader io.Reader, size int64) error {
	if len(name) > 15 {
		return errors.New("ar member name too long")
	}
	if _, err := fmt.Fprintf(writer, "%-16s%-12d%-6d%-6d%-8o%-10d`\n", name+"/", 0, 0, 0, 0100644, size); err != nil {
		return err
	}
	if n, err := io.Copy(writer, reader); err != nil {
		return err
	} else if n != size {
		return errors.New("archive source size changed")
	}
	if size%2 != 0 {
		_, err := writer.Write([]byte{'\n'})
		return err
	}
	return nil
}

func buildDeb(args []string) error {
	level := gzip.BestSpeed
	var positional []string
	for i := 0; i < len(args); i++ {
		arg := args[i]
		switch {
		case arg == "-b" || arg == "--build" || arg == "--root-owner-group":
		case arg == "-Zgzip" || arg == "-Zgz":
		case strings.HasPrefix(arg, "-z"):
			value := strings.TrimPrefix(arg, "-z")
			if value == "" && i+1 < len(args) {
				i++
				value = args[i]
			}
			n, err := strconv.Atoi(value)
			if err != nil || n < 0 || n > 9 {
				return errors.New("gzip level must be 0..9")
			}
			level = n
		case strings.HasPrefix(arg, "-"):
			return fmt.Errorf("unsupported dpkg-deb option %s; native writer supports -b, -Zgzip, -z0..9", arg)
		default:
			positional = append(positional, arg)
		}
	}
	if len(positional) != 2 {
		return errors.New("usage: dpkg-deb -Zgzip -z1 -b STAGING OUTPUT.deb")
	}
	stage, err := filepath.Abs(positional[0])
	if err != nil {
		return err
	}
	control, err := os.ReadFile(filepath.Join(stage, "DEBIAN", "control"))
	if err != nil {
		return err
	}
	if _, err = controlFields(control); err != nil {
		return err
	}
	var epoch *time.Time
	if value := os.Getenv("SOURCE_DATE_EPOCH"); value != "" {
		seconds, err := strconv.ParseInt(value, 10, 64)
		if err != nil || seconds < 0 {
			return errors.New("invalid SOURCE_DATE_EPOCH")
		}
		t := time.Unix(seconds, 0)
		epoch = &t
	}
	modes := map[string]string{}
	if path := os.Getenv("THEOSMAKE_PACKAGE_MODES"); path != "" {
		body, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		if err = json.Unmarshal(body, &modes); err != nil {
			return err
		}
	}
	controlArchive, err := archiveTree(stage, true, level, epoch, modes)
	if err != nil {
		return err
	}
	defer os.Remove(controlArchive)
	dataArchive, err := archiveTree(stage, false, level, epoch, modes)
	if err != nil {
		return err
	}
	defer os.Remove(dataArchive)
	out, err := filepath.Abs(positional[1])
	if err != nil {
		return err
	}
	if err = os.MkdirAll(filepath.Dir(out), 0755); err != nil {
		return err
	}
	tmp, err := os.CreateTemp(filepath.Dir(out), ".theosmake-*.deb")
	if err != nil {
		return err
	}
	defer func() { tmp.Close(); os.Remove(tmp.Name()) }()
	if _, err = tmp.WriteString("!<arch>\n"); err != nil {
		return err
	}
	if err = arMember(tmp, "debian-binary", strings.NewReader("2.0\n"), 4); err != nil {
		return err
	}
	for _, member := range []struct{ name, path string }{{"control.tar.gz", controlArchive}, {"data.tar.gz", dataArchive}} {
		f, err := os.Open(member.path)
		if err != nil {
			return err
		}
		info, err := f.Stat()
		if err != nil {
			f.Close()
			return err
		}
		err = arMember(tmp, member.name, f, info.Size())
		f.Close()
		if err != nil {
			return err
		}
	}
	if err = tmp.Close(); err != nil {
		return err
	}
	if err = os.Rename(tmp.Name(), out); err != nil {
		return err
	}
	return nil
}

type debEntry struct {
	Name string `json:"name"`
	Mode string `json:"mode"`
	UID  int    `json:"uid"`
	GID  int    `json:"gid"`
	Type byte   `json:"type"`
	Link string `json:"link,omitempty"`
	Size int64  `json:"size"`
}

func inspectDeb(args []string) (int, error) {
	if len(args) != 1 {
		return 2, errors.New("inspect-deb expects a path")
	}
	f, err := os.Open(args[0])
	if err != nil {
		return 1, err
	}
	defer f.Close()
	header := make([]byte, 8)
	if _, err = io.ReadFull(f, header); err != nil || string(header) != "!<arch>\n" {
		return 1, errors.New("not an ar archive")
	}
	members := []string{}
	entries := map[string][]debEntry{}
	var control map[string]string
	for {
		h := make([]byte, 60)
		_, err := io.ReadFull(f, h)
		if err == io.EOF {
			break
		}
		if err != nil {
			return 1, err
		}
		if string(h[58:]) != "`\n" {
			return 1, errors.New("invalid ar member header")
		}
		name := strings.TrimSuffix(strings.TrimSpace(string(h[:16])), "/")
		size, err := strconv.ParseInt(strings.TrimSpace(string(h[48:58])), 10, 64)
		if err != nil || size < 0 {
			return 1, errors.New("invalid ar member size")
		}
		members = append(members, name)
		limit := &io.LimitedReader{R: f, N: size}
		if name == "debian-binary" {
			body, err := io.ReadAll(limit)
			if err != nil || string(body) != "2.0\n" {
				return 1, errors.New("invalid Debian format version")
			}
		} else if name == "control.tar.gz" || name == "data.tar.gz" {
			gz, err := gzip.NewReader(limit)
			if err != nil {
				return 1, err
			}
			tr := tar.NewReader(gz)
			for {
				entry, err := tr.Next()
				if err == io.EOF {
					break
				}
				if err != nil {
					gz.Close()
					return 1, err
				}
				clean := strings.TrimPrefix(entry.Name, "./")
				if unsafeArchivePath(entry.Name) {
					gz.Close()
					return 1, fmt.Errorf("unsafe tar path %q", entry.Name)
				}
				if entry.Typeflag == tar.TypeSymlink && strings.Contains(entry.Linkname, `\`) {
					gz.Close()
					return 1, fmt.Errorf("symlink %q has a Windows-style target %q", entry.Name, entry.Linkname)
				}
				entries[name] = append(entries[name], debEntry{entry.Name, fmt.Sprintf("%04o", entry.Mode), entry.Uid, entry.Gid, entry.Typeflag, entry.Linkname, entry.Size})
				if name == "control.tar.gz" && clean == "control" {
					body, err := io.ReadAll(io.LimitReader(tr, 4<<20))
					if err != nil {
						return 1, err
					}
					control, err = controlFields(body)
					if err != nil {
						return 1, err
					}
				}
			}
			if _, err = io.Copy(io.Discard, gz); err != nil {
				gz.Close()
				return 1, err
			}
			gz.Close()
		} else {
			return 1, fmt.Errorf("unexpected Debian archive member %s", name)
		}
		if _, err = io.Copy(io.Discard, limit); err != nil {
			return 1, err
		}
		if limit.N != 0 {
			return 1, errors.New("truncated ar member")
		}
		if size%2 != 0 {
			var padding [1]byte
			if _, err = io.ReadFull(f, padding[:]); err != nil {
				return 1, err
			}
			if padding[0] != '\n' {
				return 1, errors.New("invalid ar padding")
			}
		}
	}
	if strings.Join(members, ",") != "debian-binary,control.tar.gz,data.tar.gz" || control == nil {
		return 1, errors.New("incomplete Debian package")
	}
	return 0, printJSON(map[string]any{"path": args[0], "members": members, "control": control, "entries": entries})
}
