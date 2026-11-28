package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestBundledToolIgnoresExternalPath(t *testing.T) {
	root := t.TempDir()
	native := filepath.Join(root, "perl", "perl", "bin", "perl.exe")
	if err := os.MkdirAll(filepath.Dir(native), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(native, []byte("owned fixture"), 0600); err != nil {
		t.Fatal(err)
	}
	external := t.TempDir()
	if err := os.WriteFile(filepath.Join(external, "perl.exe"), []byte("external"), 0600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", external)
	for _, name := range []string{"perl", "perl.exe", "PERL.EXE"} {
		path, err := bundledTool(root, name)
		if err != nil || !strings.EqualFold(filepath.Clean(path), filepath.Clean(native)) {
			t.Fatalf("%q: %q, %v", name, path, err)
		}
	}
	for _, name := range []string{"", "../perl", `C:\perl.exe`, "x/y", "unknown", ".", ".."} {
		if _, err := bundledTool(root, name); err == nil {
			t.Fatalf("unexpected accepted tool %q", name)
		}
	}
}
