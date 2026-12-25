package main

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"testing"
)

func TestVerifyManifestFilesReportsIssuesInManifestOrder(t *testing.T) {
	root := t.TempDir()
	var files []runtimeFile
	for i := 0; i < 64; i++ {
		rel := fmt.Sprintf("dir%d/file%d.bin", i%5, i)
		body := []byte(fmt.Sprintf("content %d", i))
		if err := os.MkdirAll(filepath.Join(root, filepath.Dir(filepath.FromSlash(rel))), 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(root, filepath.FromSlash(rel)), body, 0644); err != nil {
			t.Fatal(err)
		}
		sum := sha256.Sum256(body)
		files = append(files, runtimeFile{Path: rel, Size: int64(len(body)), SHA256: hex.EncodeToString(sum[:])})
	}
	files[7].SHA256 = files[8].SHA256
	files[20].Size++
	if err := os.Remove(filepath.Join(root, filepath.FromSlash(files[41].Path))); err != nil {
		t.Fatal(err)
	}
	want := []string{files[7].Path + ": checksum mismatch", files[20].Path + ": type/size mismatch", files[41].Path + ": missing"}
	for _, workers := range []int{1, 4, 64} {
		if got := verifyManifestFiles(root, files, workers); !reflect.DeepEqual(got, want) {
			t.Fatalf("workers=%d: got %q want %q", workers, got, want)
		}
	}
}

func TestVerifyRuntimeWithOptionalSwift(t *testing.T) {
	root := t.TempDir()
	t.Setenv("THEOSMAKE_HOME", root)
	write := func(name, body string) runtimeFile {
		path := filepath.Join(root, filepath.FromSlash(name))
		if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(body), 0644); err != nil {
			t.Fatal(err)
		}
		return runtimeFile{Path: name, Size: int64(len(body)), SHA256: fmt.Sprintf("%x", sha256.Sum256([]byte(body)))}
	}
	manifest := func(name string, files ...runtimeFile) {
		body, _ := json.Marshal(runtimeManifest{Schema: 1, Files: files})
		write(name, string(body))
	}
	check := func(label string, want int, wantError bool) {
		if code, err := verifyRuntime(nil); code != want || (err != nil) != wantError {
			t.Fatalf("%s: code %d, error %v", label, code, err)
		}
	}
	manifest("runtime-manifest.json", write("bin/a.exe", "a"), write("theos/makefiles/common.mk", "rules"))
	check("without Swift", 0, false)
	entry := write("toolchains/swift/toolchain/b.exe", "b")
	entry.Path = "toolchain/b.exe"
	manifest(swiftComponentManifest, entry)
	check("with Swift", 0, false)
	write("toolchains/swift/toolchain/b.exe", "c")
	check("changed Swift", 1, false)
	entry.Path = "../../bin/a.exe"
	manifest(swiftComponentManifest, entry)
	check("unsafe path", 1, true)
}
