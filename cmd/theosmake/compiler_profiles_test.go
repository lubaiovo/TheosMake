package main

import (
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
)

func TestCompilerPreferenceAndEnvironment(t *testing.T) {
	settingsPath := isolatedSettings(t)
	if got, err := selectedCompilerProfile(nil); err != nil || got != "standard" {
		t.Fatalf("default = %q, %v", got, err)
	}
	for _, profile := range []string{"hikari", "ollvm", "standard"} {
		if err := saveCompilerPreference(profile); err != nil {
			t.Fatal(err)
		}
		if got, err := selectedCompilerProfile(nil); err != nil || got != profile {
			t.Fatalf("saved = %q, %v; want %q", got, err, profile)
		}
		if got, err := selectedCompilerProfile([]string{"theosmake_compiler=HIKARI"}); err != nil || got != "hikari" {
			t.Fatalf("environment = %q, %v", got, err)
		}
	}
	if _, err := os.Stat(settingsPath); !os.IsNotExist(err) {
		t.Fatalf("compiler selection modified stable CPU settings: %v", err)
	}
	if err := saveCompilerPreference("ollvm"); err != nil {
		t.Fatal(err)
	}
	if err := saveCompilerPreference("../../invalid"); err == nil {
		t.Fatal("accepted arbitrary compiler path")
	}
	if got, err := readCompilerPreference(); err != nil || got != "ollvm" {
		t.Fatalf("failed save changed preference = %q, %v", got, err)
	}
	for _, invalid := range []string{"null", `{}`, `{"schema":2,"compiler":"hikari"}`, `{"schema":1,"compiler":"other"}`, `{"schema":1,"compiler":"hikari","extra":true}`, `{"schema":1,"compiler":"hikari"} {}`, strings.Repeat(" ", 4097)} {
		path, _ := compilerPreferencePath()
		if err := os.WriteFile(path, []byte(invalid), 0600); err != nil {
			t.Fatal(err)
		}
		if _, err := readCompilerPreference(); err == nil {
			t.Fatalf("accepted corrupted compiler preference %q", invalid[:min(len(invalid), 80)])
		}
	}
}

func TestCompilerBuildEnvironment(t *testing.T) {
	isolatedSettings(t)
	if err := saveCompilerPreference("hikari"); err != nil {
		t.Fatal(err)
	}
	parent := []string{"PATH=unchanged", "OTHER=1"}
	got, err := compilerBuildEnvironment(parent)
	if want := append(append([]string(nil), parent...), "THEOSMAKE_COMPILER=hikari"); err != nil || !reflect.DeepEqual(got, want) {
		t.Fatalf("default environment = %v, %v; want %v", got, err, want)
	}
	if !reflect.DeepEqual(parent, []string{"PATH=unchanged", "OTHER=1"}) {
		t.Fatal("mutated parent environment")
	}
	got, err = compilerBuildEnvironment([]string{"PATH=unchanged", "theosmake_compiler=ollvm"})
	if err != nil || !reflect.DeepEqual(got, []string{"PATH=unchanged", "THEOSMAKE_COMPILER=ollvm"}) {
		t.Fatalf("explicit environment = %v, %v", got, err)
	}
	// GNU Make gets to apply its own command-line/Makefile precedence. A bad
	// inherited value can still be overridden by make THEOSMAKE_COMPILER=standard.
	got, err = compilerBuildEnvironment([]string{"THEOSMAKE_COMPILER=invalid"})
	if err != nil || !reflect.DeepEqual(got, []string{"THEOSMAKE_COMPILER=invalid"}) {
		t.Fatalf("prematurely rejected inherited value: %v, %v", got, err)
	}
}

func TestCompilerProfileCommandPlan(t *testing.T) {
	root := filepath.Join(t.TempDir(), "环境 路径")
	args := []string{"-target", "arm64e-apple-ios14.0", "-c", "test.mm", "-o", "test.o"}
	for _, profile := range []string{"standard", "hikari", "ollvm"} {
		for _, driver := range []string{"clang", "clang++"} {
			got := compilerProfileArguments(root, driver, profile, args)
			if !reflect.DeepEqual(args, []string{"-target", "arm64e-apple-ios14.0", "-c", "test.mm", "-o", "test.o"}) {
				t.Fatal("mutated caller arguments")
			}
			if profile == "standard" {
				want := args
				if driver == "clang++" {
					want = append([]string{"--driver-mode=g++"}, args...)
				}
				if !reflect.DeepEqual(got, want) || !strings.HasSuffix(compilerExecutable(root, driver, profile), filepath.Join("iphone", "bin", "clang.exe")) {
					t.Fatalf("standard command changed: %v", got)
				}
				continue
			}
			if !strings.HasSuffix(compilerExecutable(root, driver, profile), filepath.Join("toolchains", "obfuscation", "bin", "clang.exe")) {
				t.Fatal("extension executable escaped fixed toolchain directory")
			}
			if got[0] != "-resource-dir" || got[1] != filepath.Join(root, "toolchain", "windows", "iphone", "lib", "clang", "19") {
				t.Fatalf("resource path = %v", got[:2])
			}
			if driver == "clang++" && got[2] != "--driver-mode=g++" {
				t.Fatalf("lost C++ driver mode: %v", got)
			}
			want := []string{"-mllvm", "-hikari"}
			if profile == "ollvm" {
				want = []string{"-mllvm", "-fla", "-mllvm", "-bcf", "-mllvm", "-sub"}
			}
			if !reflect.DeepEqual(got[len(got)-len(want):], want) {
				t.Fatalf("profile %s flags = %v", profile, got)
			}
		}
	}
	got := compilerProfileArguments(root, "clang", "ollvm", append(append([]string(nil), args...), "-mllvm", "-bcf=false"))
	for _, arg := range got {
		if arg == "-bcf" {
			t.Fatalf("overrode explicit disabled pass: %v", got)
		}
	}
	got = compilerProfileArguments(root, "clang", "hikari", []string{"-resource-dir=C:/custom", "-c", "test.c"})
	for _, arg := range got {
		if arg == "-resource-dir" {
			t.Fatal("overrode explicit resource directory")
		}
	}
}

func TestCompilerProfileOnlyInjectsForCodeGeneration(t *testing.T) {
	for _, args := range [][]string{{"--version"}, {"-v"}, {"-print-resource-dir"}, {"-E", "test.c"}, {"-M", "test.c"}, {"-fsyntax-only", "test.mm"}, {"-dynamiclib", "test.o", "-o", "test.dylib"}} {
		got := compilerProfileArguments("C:/runtime", "clang", "ollvm", args)
		for _, arg := range got {
			if arg == "-mllvm" {
				t.Fatalf("injected pass into query/preprocessor/link command %v", args)
			}
		}
	}
	for _, args := range [][]string{{"-c", "test.c"}, {"-S", "test.mm"}, {"test.cpp", "-o", "app"}, {"-v", "-c", "test.c"}, {"@compile.rsp"}} {
		if !compilerNeedsObfuscation(args) {
			t.Fatalf("missed code generation command %v", args)
		}
	}
}
