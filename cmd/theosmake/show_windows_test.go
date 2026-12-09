//go:build windows

package main

import (
	"os"
	"path/filepath"
	"testing"
)

func TestExplorerSelectCommandLineQuotesPathAfterComma(t *testing.T) {
	got, err := explorerSelectCommandLine(`C:\Windows\explorer.exe`, `C:\dev\我的 项目\packages\a_1.0_iphoneos-arm64.deb`)
	if err != nil {
		t.Fatal(err)
	}
	want := `"C:\Windows\explorer.exe" /select,"C:\dev\我的 项目\packages\a_1.0_iphoneos-arm64.deb"`
	if got != want {
		t.Fatalf("command line = %s\nwant %s", got, want)
	}
	if _, err := explorerSelectCommandLine(`C:\Windows\explorer.exe`, `C:\a"b.deb`); err == nil {
		t.Fatal("a quote in the path must be refused")
	}
}

func TestShowInExplorerRequiresExistingPackage(t *testing.T) {
	if code, err := showInExplorer(nil); err == nil || code != 2 {
		t.Fatalf("missing argument: code %d err %v", code, err)
	}
	missing := filepath.ToSlash(filepath.Join(t.TempDir(), "packages", "missing.deb"))
	if code, err := showInExplorer([]string{missing}); err == nil || code != 1 {
		t.Fatalf("missing package: code %d err %v", code, err)
	}
	if _, err := os.Stat(missing); err == nil {
		t.Fatal("test fixture unexpectedly exists")
	}
}
