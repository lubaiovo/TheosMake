package main

import (
	"archive/tar"
	"bytes"
	"compress/gzip"
	"crypto/sha256"
	"encoding/binary"
	"io"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
)

func TestDependencyPaths(t *testing.T) {
	input := "C:/build/a.o: \\\n C:\\src\\file.c C:\\a\\a\\h.h path\\ with\\ spaces.h\n"
	want := "C:/build/a.o: \\\n C:/src/file.c C:/a/a/h.h path\\ with\\ spaces.h\n"
	if got := normalizeDependencyPaths(input); got != want {
		t.Fatalf("got %q want %q", got, want)
	}
}

func TestBuildDirectoriesAfterArchiveExtraction(t *testing.T) {
	root := t.TempDir()
	if err := ensureBuildDirectories(root); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"home", "tmp"} {
		info, err := os.Stat(filepath.Join(root, name))
		if err != nil || !info.IsDir() {
			t.Fatalf("missing build directory %s: %v", name, err)
		}
	}
	file := filepath.Join(root, "home", "settings")
	if err := os.WriteFile(file, []byte("keep"), 0644); err != nil {
		t.Fatal(err)
	}
	if err := ensureBuildDirectories(root); err != nil {
		t.Fatal(err)
	}
	if body, err := os.ReadFile(file); err != nil || string(body) != "keep" {
		t.Fatalf("existing contents changed: %q %v", body, err)
	}
	conflict := t.TempDir()
	if err := os.WriteFile(filepath.Join(conflict, "tmp"), []byte("file"), 0644); err != nil {
		t.Fatal(err)
	}
	if err := ensureBuildDirectories(conflict); err == nil {
		t.Fatal("conflicting temporary-directory file was accepted")
	}
}

func TestPackageDeterminismAndMetadata(t *testing.T) {
	root := t.TempDir()
	stage := filepath.Join(root, "stage")
	for _, dir := range []string{"DEBIAN", "usr/bin"} {
		if err := os.MkdirAll(filepath.Join(stage, dir), 0755); err != nil {
			t.Fatal(err)
		}
	}
	files := map[string]string{
		"DEBIAN/control":  "Package: dev.theosmake.test\nVersion: 1.2.3\nArchitecture: iphoneos-arm\nMaintainer: Test\nDescription: Test package\n",
		"DEBIAN/postinst": "#!/bin/sh\nexit 0\n", "usr/bin/hello": "#!/bin/sh\necho hello\n",
	}
	for path, body := range files {
		if err := os.WriteFile(filepath.Join(stage, path), []byte(body), 0644); err != nil {
			t.Fatal(err)
		}
	}
	t.Setenv("SOURCE_DATE_EPOCH", "1000000000")
	a, b := filepath.Join(root, "a.deb"), filepath.Join(root, "b.deb")
	for _, out := range []string{a, b} {
		if err := buildDeb([]string{"-Zgzip", "-z1", "-b", stage, out}); err != nil {
			t.Fatal(err)
		}
	}
	first, _ := os.ReadFile(a)
	second, _ := os.ReadFile(b)
	if !bytes.Equal(first, second) {
		t.Fatal("fixed-epoch package differs")
	}
	if !bytes.HasPrefix(first, []byte("!<arch>\n")) {
		t.Fatal("missing ar header")
	}
	r := bytes.NewReader(first[8:])
	var members []string
	executableCount := 0
	for r.Len() > 0 {
		header := make([]byte, 60)
		if _, err := io.ReadFull(r, header); err != nil {
			t.Fatal(err)
		}
		name := strings.TrimSuffix(strings.TrimSpace(string(header[:16])), "/")
		members = append(members, name)
		size, err := strconv.ParseInt(strings.TrimSpace(string(header[48:58])), 10, 64)
		if err != nil {
			t.Fatal(err)
		}
		body := make([]byte, size)
		if _, err = io.ReadFull(r, body); err != nil {
			t.Fatal(err)
		}
		if size%2 != 0 {
			r.ReadByte()
		}
		if !strings.HasSuffix(name, "tar.gz") {
			continue
		}
		gz, err := gzip.NewReader(bytes.NewReader(body))
		if err != nil {
			t.Fatal(err)
		}
		tr := tar.NewReader(gz)
		for {
			entry, err := tr.Next()
			if err == io.EOF {
				break
			}
			if err != nil {
				t.Fatal(err)
			}
			if entry.Uid != 0 || entry.Gid != 0 {
				t.Fatal("incorrect ownership")
			}
			if strings.HasSuffix(entry.Name, "postinst") || strings.HasSuffix(entry.Name, "bin/hello") {
				executableCount++
				if entry.Mode != 0755 {
					t.Fatalf("wrong executable mode: %o", entry.Mode)
				}
			}
			if entry.ModTime.Unix() != 1000000000 {
				t.Fatal("SOURCE_DATE_EPOCH ignored")
			}
			if name == "data.tar.gz" && strings.Contains(entry.Name, "DEBIAN") {
				t.Fatal("control included in data archive")
			}
		}
		gz.Close()
	}
	if strings.Join(members, ",") != "debian-binary,control.tar.gz,data.tar.gz" || executableCount != 2 {
		t.Fatal("missing archive members", members)
	}
	if err := buildDeb([]string{"-Zxz", "-b", stage, a}); err == nil {
		t.Fatal("unsupported compression accepted")
	}
	if err := os.WriteFile(filepath.Join(stage, "DEBIAN/control"), []byte("Package: broken\n"), 0644); err != nil {
		t.Fatal(err)
	}
	if err := buildDeb([]string{"-b", stage, a}); err == nil {
		t.Fatal("invalid control accepted")
	}
	after, _ := os.ReadFile(a)
	if !bytes.Equal(first, after) {
		t.Fatal("failed build replaced valid package")
	}
}

func TestSyncTrailingSlashAndExclusion(t *testing.T) {
	root := t.TempDir()
	src := filepath.Join(root, "source")
	dst := filepath.Join(root, "dest")
	for _, dir := range []string{"nested", ".git"} {
		if err := os.MkdirAll(filepath.Join(src, dir), 0755); err != nil {
			t.Fatal(err)
		}
	}
	os.WriteFile(filepath.Join(src, "nested/file.txt"), []byte("data"), 0644)
	os.WriteFile(filepath.Join(src, ".git/config"), []byte("excluded"), 0644)
	if err := syncFiles([]string{"-a", src + "/", dst, "--exclude", ".git"}); err != nil {
		t.Fatal(err)
	}
	if data, err := os.ReadFile(filepath.Join(dst, "nested/file.txt")); err != nil || string(data) != "data" {
		t.Fatal("bad trailing slash semantics", err)
	}
	if _, err := os.Stat(filepath.Join(dst, ".git")); !os.IsNotExist(err) {
		t.Fatal("exclude failed")
	}
	if err := syncFiles([]string{"--delete", src, dst}); err == nil {
		t.Fatal("unsupported option accepted")
	}
}

func TestSignatureDetectsTampering(t *testing.T) {
	data := make([]byte, 256)
	for i := 0; i < 64; i++ {
		data[i] = byte(i)
	}
	be := binary.BigEndian
	cd := make([]byte, 84)
	be.PutUint32(cd, 0xfade0c02)
	be.PutUint32(cd[4:], uint32(len(cd)))
	be.PutUint32(cd[16:], 52)
	be.PutUint32(cd[20:], 44)
	be.PutUint32(cd[28:], 1)
	be.PutUint32(cd[32:], 64)
	cd[36] = 32
	cd[37] = 2
	cd[39] = 12
	copy(cd[44:], "test\x00")
	digest := sha256.Sum256(data[:64])
	copy(cd[52:], digest[:])
	blob := data[128:]
	be.PutUint32(blob, 0xfade0cc0)
	be.PutUint32(blob[4:], uint32(20+len(cd)))
	be.PutUint32(blob[8:], 1)
	be.PutUint32(blob[16:], 20)
	copy(blob[20:], cd)
	if _, err := verifySignature(data, 128, uint32(20+len(cd))); err != nil {
		t.Fatal(err)
	}
	data[0] ^= 1
	if _, err := verifySignature(data, 128, uint32(20+len(cd))); err == nil {
		t.Fatal("tampering accepted")
	}
	if _, err := verifySignature(data, 240, 99); err == nil {
		t.Fatal("invalid range accepted")
	}
}
