package main

import (
	"os"
	"reflect"
	"strings"
	"testing"
)

func TestLongDarwinLinkCommandPreservesArguments(t *testing.T) {
	want := []string{"-flavor", "darwin", "-arch", "arm64e", "-platform_version", "ios", "14.0", "16.4", "-o", `C:\有 空格\a"b.dylib`, "", strings.Repeat("x", 25000), "@rpath/Test.dylib"}
	args, cleanup, err := darwinLinkerCommandArgs(want)
	if err != nil {
		t.Fatal(err)
	}
	defer cleanup()
	if len(args) != 3 || !strings.HasPrefix(args[2], "@") {
		t.Fatalf("no response file: %v", args)
	}
	got, err := expandDarwinResponseFiles(args)
	if err != nil || !reflect.DeepEqual(got, want) {
		t.Fatalf("roundtrip differs: %v", err)
	}
	path := args[2][1:]
	cleanup()
	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Fatalf("response file remains: %v", err)
	}
}
