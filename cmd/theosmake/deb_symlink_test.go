package main

import (
	"archive/tar"
	"bytes"
	"compress/gzip"
	"os"
	"path/filepath"
	"testing"
)

func TestDebSymlinkTargetUsesPOSIXSeparators(t *testing.T) {
	for input, want := range map[string]string{
		`..\lib\libfoo.1.dylib`:              "../lib/libfoo.1.dylib",
		`libfoo.1.dylib`:                     "libfoo.1.dylib",
		`\var\jb\usr\lib\libsubstrate.dylib`: "/var/jb/usr/lib/libsubstrate.dylib",
		"../already/posix":                   "../already/posix",
	} {
		got, err := debSymlinkTarget(input)
		if err != nil || got != want {
			t.Errorf("debSymlinkTarget(%q) = %q, %v; want %q", input, got, err, want)
		}
	}
	for _, input := range []string{"", `C:\Users\dev\lib.dylib`, `C:lib.dylib`, `\\server\share\x`, `\??\C:\x`, "//server/share/x"} {
		if got, err := debSymlinkTarget(input); err == nil {
			t.Errorf("debSymlinkTarget(%q) = %q; want an error for a host-only target", input, got)
		}
	}
}

func TestUnsafeArchivePathRejectsEmbeddedParents(t *testing.T) {
	for name, unsafe := range map[string]bool{
		"./usr/lib/x.dylib":  false,
		"./a..b/c":           false,
		"./":                 false,
		"/etc/passwd":        true,
		"./../x":             true,
		"..":                 true,
		"./usr/../../etc/x":  true,
		"usr/lib/../../../x": true,
		"./usr/lib/..":       true,
	} {
		if got := unsafeArchivePath(name); got != unsafe {
			t.Errorf("unsafeArchivePath(%q) = %v; want %v", name, got, unsafe)
		}
	}
}

// writeTestDeb assembles a Debian archive by hand so tests can produce member
// shapes the native writer refuses to create.
func writeTestDeb(t *testing.T, path string, data []tar.Header) {
	t.Helper()
	member := func(headers []tar.Header, bodies map[string]string) []byte {
		var buffer bytes.Buffer
		gz := gzip.NewWriter(&buffer)
		tw := tar.NewWriter(gz)
		for _, h := range headers {
			body := bodies[h.Name]
			h.Size = int64(len(body))
			if err := tw.WriteHeader(&h); err != nil {
				t.Fatal(err)
			}
			if _, err := tw.Write([]byte(body)); err != nil {
				t.Fatal(err)
			}
		}
		if err := tw.Close(); err != nil {
			t.Fatal(err)
		}
		if err := gz.Close(); err != nil {
			t.Fatal(err)
		}
		return buffer.Bytes()
	}
	control := "Package: dev.test.link\nVersion: 1.0\nArchitecture: iphoneos-arm64\nMaintainer: Test\nDescription: test\n"
	controlTar := member([]tar.Header{{Name: "./control", Mode: 0644, Typeflag: tar.TypeReg}}, map[string]string{"./control": control})
	dataTar := member(data, nil)
	var out bytes.Buffer
	out.WriteString("!<arch>\n")
	for _, m := range []struct {
		name string
		body []byte
	}{{"debian-binary", []byte("2.0\n")}, {"control.tar.gz", controlTar}, {"data.tar.gz", dataTar}} {
		if err := arMember(&out, m.name, bytes.NewReader(m.body), int64(len(m.body))); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.WriteFile(path, out.Bytes(), 0644); err != nil {
		t.Fatal(err)
	}
}

func TestInspectDebRejectsUnsafeMembersAndWindowsLinks(t *testing.T) {
	dir := t.TempDir()
	cases := map[string]tar.Header{
		"parent.deb":    {Name: "./usr/../../etc/x", Mode: 0644, Typeflag: tar.TypeReg},
		"backslash.deb": {Name: "./usr/lib/libfoo.dylib", Mode: 0777, Typeflag: tar.TypeSymlink, Linkname: `..\lib\libfoo.1.dylib`},
	}
	for name, header := range cases {
		path := filepath.Join(dir, name)
		writeTestDeb(t, path, []tar.Header{header})
		if code, err := inspectDeb([]string{path}); err == nil || code == 0 {
			t.Errorf("%s: inspect-deb accepted an unsafe member (code %d)", name, code)
		}
	}
	good := filepath.Join(dir, "good.deb")
	writeTestDeb(t, good, []tar.Header{{Name: "./usr/lib/libfoo.dylib", Mode: 0777, Typeflag: tar.TypeSymlink, Linkname: "libfoo.1.dylib"}})
	stdout := os.Stdout
	devnull, err := os.OpenFile(os.DevNull, os.O_WRONLY, 0)
	if err != nil {
		t.Fatal(err)
	}
	os.Stdout = devnull
	code, err := inspectDeb([]string{good})
	os.Stdout = stdout
	devnull.Close()
	if err != nil || code != 0 {
		t.Fatalf("inspect-deb rejected a valid relative symlink: %d %v", code, err)
	}
}

// A real Windows symlink must reach the package with '/' separators. Creating
// one needs Developer Mode or the symlink privilege, so skip when unavailable.
func TestBuildDebStoresPOSIXSymlinkTargets(t *testing.T) {
	stage := t.TempDir()
	for _, dir := range []string{"DEBIAN", "usr/lib"} {
		if err := os.MkdirAll(filepath.Join(stage, filepath.FromSlash(dir)), 0755); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.WriteFile(filepath.Join(stage, "DEBIAN", "control"), []byte("Package: dev.test.link\nVersion: 1.0\nArchitecture: iphoneos-arm64\nMaintainer: Test\nDescription: test\n"), 0644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(stage, "usr", "lib", "libfoo.1.dylib"), []byte("x"), 0644); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink("../lib/libfoo.1.dylib", filepath.Join(stage, "usr", "lib", "libfoo.dylib")); err != nil {
		t.Skipf("symlinks unavailable on this host: %v", err)
	}
	out := filepath.Join(t.TempDir(), "link.deb")
	if err := buildDeb([]string{"-b", stage, out}); err != nil {
		t.Fatal(err)
	}
	// inspect-deb rejects backslash targets, so success proves POSIX storage.
	stdout := os.Stdout
	devnull, err := os.OpenFile(os.DevNull, os.O_WRONLY, 0)
	if err != nil {
		t.Fatal(err)
	}
	os.Stdout = devnull
	code, err := inspectDeb([]string{out})
	os.Stdout = stdout
	devnull.Close()
	if err != nil || code != 0 {
		t.Fatalf("package symlink target was not stored in POSIX form: %d %v", code, err)
	}
}
