package main

import (
	"encoding/binary"
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"unicode/utf16"
)

func TestDarwinResponseGNUTokenization(t *testing.T) {
	for _, tc := range []struct {
		name string
		text string
		want []string
	}{
		{"whitespace", " \t-a\r\n-b \n", []string{"-a", "-b"}},
		{"empty-quoted", `"" '' a""b """"`, []string{"", "", "ab", ""}},
		{"quoted-fragments", `prefix" space"' suffix' "a'b" 'c"d'`, []string{"prefix space suffix", "a'b", `c"d`}},
		{"backslashes-even-in-single-quotes", `'a\ b' a\ b "a\\b" 'a\'b'`, []string{"a b", "a b", `a\b`, "a'b"}},
		{"gnu-not-windows-paths", `"C:\目录\项目\file.o" "C:\\目录\\项目\\file.o"`, []string{`C:目录项目file.o`, `C:\目录\项目\file.o`}},
		{"unicode", `-o "中文 路径/产物.dylib"`, []string{"-o", "中文 路径/产物.dylib"}},
		{"unterminated-double-quote", `one "two three`, []string{"one", "two three"}},
		{"unterminated-empty-quote", `one '`, []string{"one", ""}},
		{"trailing-backslash", `one tail\`, []string{"one", `tail\`}},
		{"escaped-newline-is-not-splicing", "one\\\ntwo", []string{"one\ntwo"}},
		{"no-shell-expansion-or-comments", `#comment $HOME *.o %TEMP%`, []string{"#comment", "$HOME", "*.o", "%TEMP%"}},
		{"only-four-whitespace-bytes", "a\vb\fc\u00a0d", []string{"a\vb\fc\u00a0d"}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			got, err := tokenizeDarwinGNUResponse(tc.text)
			if err != nil || !reflect.DeepEqual(got, tc.want) {
				t.Fatalf("got %#v / %v; want %#v", got, err, tc.want)
			}
		})
	}
}

func writeDarwinResponse(t *testing.T, path string, body []byte) {
	t.Helper()
	if err := os.WriteFile(path, body, 0600); err != nil {
		t.Fatal(err)
	}
}

func darwinResponseUTF16(text string, order binary.ByteOrder) []byte {
	units := append([]uint16{0xfeff}, utf16.Encode([]rune(text))...)
	body := make([]byte, 2*len(units))
	for i, unit := range units {
		order.PutUint16(body[2*i:], unit)
	}
	return body
}

func TestDarwinResponseBOMsAndQuotedUnicodePaths(t *testing.T) {
	text := `-arch arm64e -o "中文 路径/产物😀.dylib" ""`
	for _, tc := range []struct {
		name string
		body []byte
	}{
		{"utf8", []byte(text)},
		{"utf8-bom", append([]byte{0xef, 0xbb, 0xbf}, []byte(text)...)},
		{"utf16-le", darwinResponseUTF16(text, binary.LittleEndian)},
		{"utf16-be", darwinResponseUTF16(text, binary.BigEndian)},
	} {
		t.Run(tc.name, func(t *testing.T) {
			path := filepath.Join(t.TempDir(), "参数 文件.rsp")
			writeDarwinResponse(t, path, tc.body)
			got, err := expandDarwinResponseFiles([]string{"before", "@" + path, "after"})
			want := []string{"before", "-arch", "arm64e", "-o", "中文 路径/产物😀.dylib", "", "after"}
			if err != nil || !reflect.DeepEqual(got, want) {
				t.Fatalf("got %#v / %v; want %#v", got, err, want)
			}
		})
	}
}

func TestDarwinResponseRejectsInvalidUTF16(t *testing.T) {
	for name, body := range map[string][]byte{
		"odd":          {0xff, 0xfe, 0x61},
		"high-at-eof":  {0xff, 0xfe, 0x00, 0xd8},
		"high-then-a":  {0xff, 0xfe, 0x00, 0xd8, 0x61, 0x00},
		"isolated-low": {0xfe, 0xff, 0xdc, 0x00},
	} {
		t.Run(name, func(t *testing.T) {
			path := filepath.Join(t.TempDir(), "invalid.rsp")
			writeDarwinResponse(t, path, body)
			if _, err := expandDarwinResponseFiles([]string{"@" + path}); err == nil || !strings.Contains(err.Error(), "UTF-16") {
				t.Fatalf("expected UTF-16 decode failure, got %v", err)
			}
		})
	}
}

func TestDarwinResponseNestedUsesWorkingDirectory(t *testing.T) {
	// No t.Parallel: cwd is process-wide. Do not adopt configuration-file
	// RelativeNames semantics for MachOOptTable's default ExpansionContext.
	cwd, err := os.Getwd()
	if err != nil {
		t.Fatal(err)
	}
	directory := t.TempDir()
	if err := os.Mkdir(filepath.Join(directory, "sub"), 0700); err != nil {
		t.Fatal(err)
	}
	writeDarwinResponse(t, filepath.Join(directory, "sub", "outer.rsp"), []byte(`-arch @inner.rsp -o "中文 产物.dylib"`))
	writeDarwinResponse(t, filepath.Join(directory, "inner.rsp"), []byte(`arm64e -platform_version ios 14.0 16.5`))
	writeDarwinResponse(t, filepath.Join(directory, "sub", "inner.rsp"), []byte(`wrong-parent-relative`))
	if err := os.Chdir(directory); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		if err := os.Chdir(cwd); err != nil {
			t.Error(err)
		}
	})
	got, err := expandDarwinResponseFiles([]string{"@sub/outer.rsp"})
	want := []string{"-arch", "arm64e", "-platform_version", "ios", "14.0", "16.5", "-o", "中文 产物.dylib"}
	if err != nil || !reflect.DeepEqual(got, want) {
		t.Fatalf("got %#v / %v; want %#v", got, err, want)
	}
	output, err := validateArm64eLink(got)
	if err != nil || output != "中文 产物.dylib" {
		t.Fatalf("expanded arm64e strategy got %q / %v", output, err)
	}
}

func TestDarwinResponseMissingAndRepeatedFiles(t *testing.T) {
	directory := t.TempDir()
	missing := "@" + filepath.Join(directory, "missing.rsp")
	path := filepath.Join(directory, "repeat.rsp")
	writeDarwinResponse(t, path, []byte(`one "" two`))
	input := []string{missing, "-install_name", "@rpath/NoSuchTheosMakeLibrary.dylib", "@" + path, "@" + path}
	copyOfInput := append([]string(nil), input...)
	got, err := expandDarwinResponseFiles(input)
	want := []string{missing, "-install_name", "@rpath/NoSuchTheosMakeLibrary.dylib", "one", "", "two", "one", "", "two"}
	if err != nil || !reflect.DeepEqual(got, want) || !reflect.DeepEqual(input, copyOfInput) {
		t.Fatalf("got %#v / %v; want %#v; input %#v", got, err, want, input)
	}
}

func TestDarwinResponseArm64ePolicySeesExpandedArguments(t *testing.T) {
	for _, tc := range []struct {
		name string
		text string
		want string
		fail bool
	}{
		{"old-ios", `-arch arm64e -iphoneos_version_min 13.7 -o old.dylib`, "", true},
		{"ios14", `-arch arm64e -platform_version ios 14.0 16.5 -o "路径 with space.dylib"`, "路径 with space.dylib", false},
		{"arm64", `-arch arm64 -iphoneos_version_min 13.0 -o normal.dylib`, "", false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			path := filepath.Join(t.TempDir(), "policy.rsp")
			writeDarwinResponse(t, path, []byte(tc.text))
			args, err := expandDarwinResponseFiles([]string{"@" + path})
			if err != nil {
				t.Fatal(err)
			}
			output, err := validateArm64eLink(args)
			if (err != nil) != tc.fail || output != tc.want {
				t.Fatalf("policy got %q / %v; want %q, fail=%v", output, err, tc.want, tc.fail)
			}
		})
	}
}

func TestDarwinResponseCycleAndFileIdentity(t *testing.T) {
	directory := t.TempDir()
	a := filepath.Join(directory, "a.rsp")
	b := filepath.Join(directory, "b.rsp")
	quotePath := func(path string) string { return `"@` + filepath.ToSlash(path) + `"` }
	writeDarwinResponse(t, a, []byte(quotePath(b)))
	writeDarwinResponse(t, b, []byte(quotePath(a)))
	if _, err := expandDarwinResponseFiles([]string{"@" + a}); err == nil || !strings.Contains(err.Error(), "recursive") {
		t.Fatalf("expected include-cycle failure, got %v", err)
	}
	t.Run("hardlink", func(t *testing.T) {
		alias := filepath.Join(directory, "alias.rsp")
		if err := os.Link(a, alias); err != nil {
			t.Skipf("hard links unavailable: %v", err)
		}
		writeDarwinResponse(t, a, []byte(quotePath(alias)))
		if _, err := expandDarwinResponseFiles([]string{"@" + a}); err == nil || !strings.Contains(err.Error(), "recursive") {
			t.Fatalf("expected file-identity cycle failure, got %v", err)
		}
	})
}

func TestDarwinResponseDepthLimit(t *testing.T) {
	directory := t.TempDir()
	paths := make([]string, maxDarwinResponseDepth+1)
	for i := range paths {
		paths[i] = filepath.Join(directory, fmt.Sprintf("%02d.rsp", i))
	}
	for i, path := range paths {
		text := "leaf"
		if i+1 < len(paths) {
			text = `"@` + filepath.ToSlash(paths[i+1]) + `"`
		}
		writeDarwinResponse(t, path, []byte(text))
	}
	if _, err := expandDarwinResponseFiles([]string{"@" + paths[0]}); err == nil || !strings.Contains(err.Error(), "depth limit") {
		t.Fatalf("expected depth failure, got %v", err)
	}
	got, err := expandDarwinResponseFiles([]string{"@" + paths[1]})
	if err != nil || !reflect.DeepEqual(got, []string{"leaf"}) {
		t.Fatalf("exact depth limit should pass, got %#v / %v", got, err)
	}
}

func TestDarwinResponseResourceLimits(t *testing.T) {
	t.Run("bytes", func(t *testing.T) {
		path := filepath.Join(t.TempDir(), "large.rsp")
		file, err := os.Create(path)
		if err != nil {
			t.Fatal(err)
		}
		if err := file.Truncate(maxDarwinResponseBytes + 1); err != nil {
			file.Close()
			t.Fatal(err)
		}
		if err := file.Close(); err != nil {
			t.Fatal(err)
		}
		if _, err := expandDarwinResponseFiles([]string{"@" + path}); err == nil || !strings.Contains(err.Error(), "byte limit") {
			t.Fatalf("expected byte limit, got %v", err)
		}
	})
	t.Run("total-bytes-counts-repeat", func(t *testing.T) {
		path := filepath.Join(t.TempDir(), "spaces.rsp")
		writeDarwinResponse(t, path, []byte(strings.Repeat(" ", maxDarwinResponseBytes/2+1)))
		if _, err := expandDarwinResponseFiles([]string{"@" + path, "@" + path}); err == nil || !strings.Contains(err.Error(), "byte limit") {
			t.Fatalf("expected cumulative byte limit, got %v", err)
		}
	})
	t.Run("file-count", func(t *testing.T) {
		path := filepath.Join(t.TempDir(), "empty.rsp")
		writeDarwinResponse(t, path, nil)
		args := make([]string, maxDarwinResponseFiles+1)
		for i := range args {
			args[i] = "@" + path
		}
		if _, err := expandDarwinResponseFiles(args); err == nil || !strings.Contains(err.Error(), "file limit") {
			t.Fatalf("expected file limit, got %v", err)
		}
	})
	t.Run("expanded-arguments", func(t *testing.T) {
		path := filepath.Join(t.TempDir(), "arguments.rsp")
		writeDarwinResponse(t, path, []byte(strings.Repeat(`"" `, maxDarwinResponseArgs+1)))
		if _, err := expandDarwinResponseFiles([]string{"@" + path}); err == nil || !strings.Contains(err.Error(), "token count") {
			t.Fatalf("expected token limit, got %v", err)
		}
	})
	t.Run("directory", func(t *testing.T) {
		if _, err := expandDarwinResponseFiles([]string{"@" + t.TempDir()}); err == nil || !strings.Contains(err.Error(), "regular file") {
			t.Fatalf("expected non-file rejection, got %v", err)
		}
	})
	t.Run("nul", func(t *testing.T) {
		path := filepath.Join(t.TempDir(), "embedded-zero.rsp")
		writeDarwinResponse(t, path, []byte("-arch arm64e\x00arm64"))
		if _, err := expandDarwinResponseFiles([]string{"@" + path}); err == nil || !strings.Contains(err.Error(), "NUL") {
			t.Fatalf("expected NUL rejection, got %v", err)
		}
	})
}
