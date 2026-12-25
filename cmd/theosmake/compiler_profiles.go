package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
)

const compilerProfileEnvironment = "THEOSMAKE_COMPILER"

type compilerPreference struct {
	Schema   int    `json:"schema"`
	Compiler string `json:"compiler"`
}

func normalizeCompilerProfile(name string) (string, error) {
	name = strings.ToLower(strings.TrimSpace(name))
	if name == "" {
		return "standard", nil
	}
	switch name {
	case "standard", "hikari", "ollvm":
		return name, nil
	default:
		return "", fmt.Errorf("unknown compiler %q; choose standard, hikari or ollvm", name)
	}
}

// Keep this separate from settings.json: the stable helper deliberately rejects
// unknown settings fields, and remains usable alongside the extension helper.
func compilerPreferencePath() (string, error) {
	settingsPath, err := userSettingsPath()
	if err != nil {
		return "", err
	}
	return filepath.Join(filepath.Dir(settingsPath), "compiler.json"), nil
}

func readCompilerPreference() (string, error) {
	path, err := compilerPreferencePath()
	if err != nil {
		return "", err
	}
	file, err := os.Open(path)
	if errors.Is(err, os.ErrNotExist) {
		return "standard", nil
	}
	if err != nil {
		return "", err
	}
	defer file.Close()
	if info, err := file.Stat(); err != nil {
		return "", err
	} else if info.Size() > 4096 {
		return "", errors.New("compiler preference exceeds 4 KiB")
	}
	var preference compilerPreference
	decoder := json.NewDecoder(io.LimitReader(file, 4097))
	decoder.DisallowUnknownFields()
	if err = decoder.Decode(&preference); err != nil {
		return "", fmt.Errorf("read compiler preference: %w", err)
	}
	var extra any
	if err = decoder.Decode(&extra); err != io.EOF {
		return "", errors.New("compiler preference must contain one JSON object")
	}
	if preference.Schema != 1 || preference.Compiler == "" {
		return "", errors.New("compiler preference requires schema 1 and a compiler name")
	}
	return normalizeCompilerProfile(preference.Compiler)
}

func saveCompilerPreference(profile string) error {
	profile, err := normalizeCompilerProfile(profile)
	if err != nil {
		return err
	}
	path, err := compilerPreferencePath()
	if err != nil {
		return err
	}
	if err = os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		return err
	}
	data, err := json.MarshalIndent(compilerPreference{Schema: 1, Compiler: profile}, "", "  ")
	if err != nil {
		return err
	}
	file, err := os.CreateTemp(filepath.Dir(path), ".compiler-*.tmp")
	if err != nil {
		return err
	}
	defer os.Remove(file.Name())
	if _, err = file.Write(append(data, '\n')); err == nil {
		err = file.Sync()
	}
	closeErr := file.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	return os.Rename(file.Name(), path)
}

func environmentCompilerProfile(environment []string) (string, bool) {
	for _, entry := range environment {
		key, value, ok := strings.Cut(entry, "=")
		if ok && strings.EqualFold(key, compilerProfileEnvironment) {
			return value, true
		}
	}
	return "", false
}

func selectedCompilerProfile(environment []string) (string, error) {
	if profile, ok := environmentCompilerProfile(environment); ok {
		return normalizeCompilerProfile(profile)
	}
	return readCompilerPreference()
}

func compilerBuildEnvironment(environment []string) ([]string, error) {
	profile, present := environmentCompilerProfile(environment)
	if !present {
		var err error
		profile, err = readCompilerPreference()
		if err != nil {
			return nil, err
		}
	}
	result := make([]string, 0, len(environment)+1)
	for _, entry := range environment {
		key, _, _ := strings.Cut(entry, "=")
		if !strings.EqualFold(key, compilerProfileEnvironment) {
			result = append(result, entry)
		}
	}
	return append(result, compilerProfileEnvironment+"="+profile), nil
}

func compilerExecutable(root, name, profile string) string {
	// Driver mode, rather than a second copy of a 75-MiB executable, selects
	// C++ for every profile; see compilerProfileArguments.
	if profile == "standard" {
		return filepath.Join(root, "toolchain", "windows", "iphone", "bin", "clang.exe")
	}
	// Both families are statically linked into the extension compiler.
	return filepath.Join(root, "toolchains", "obfuscation", "bin", "clang.exe")
}

func compilerProfileArguments(root, name, profile string, args []string) []string {
	result := append([]string(nil), args...)
	if name == "clang++" {
		result = append([]string{"--driver-mode=g++"}, result...)
	}
	if profile == "standard" {
		return result
	}
	// The optional compiler shares the exact standard SDK headers and linker.
	// Moving clang.exe must not move its resource-directory discovery to an
	// empty extension tree. An explicit caller resource directory still wins.
	hasResource := false
	for _, arg := range args {
		if arg == "-resource-dir" || strings.HasPrefix(arg, "-resource-dir=") {
			hasResource = true
		}
	}
	if !hasResource {
		result = append([]string{"-resource-dir", filepath.Join(root, "toolchain", "windows", "iphone", "lib", "clang", "19")}, result...)
	}
	if !compilerNeedsObfuscation(args) {
		return result
	}
	flags := []string{"-hikari"}
	if profile == "ollvm" {
		flags = []string{"-fla", "-bcf", "-sub"}
	}
	for _, flag := range flags {
		present := false
		for i, arg := range args {
			if arg == "-mllvm" && i+1 < len(args) && (args[i+1] == flag || strings.HasPrefix(args[i+1], flag+"=")) {
				present = true
			}
		}
		if !present {
			result = append(result, "-mllvm", flag)
		}
	}
	return result
}

func compilerNeedsObfuscation(args []string) bool {
	for _, arg := range args {
		switch arg {
		case "-E", "-M", "-MM", "-fsyntax-only", "--version", "-dumpmachine", "-dumpversion", "-print-resource-dir", "-print-search-dirs", "--help", "-help", "-cc1as":
			return false
		}
	}
	for _, arg := range args {
		if arg == "-c" || arg == "-S" || arg == "-emit-llvm" || strings.HasPrefix(arg, "@") {
			return true
		}
		// A direct compile-and-link command still needs the selected passes.
		switch strings.ToLower(filepath.Ext(arg)) {
		case ".c", ".cc", ".cpp", ".cxx", ".m", ".mm", ".ll", ".bc":
			return true
		}
	}
	return false
}

func compilerCommand(args []string) (int, error) {
	if len(args) == 0 {
		profile, err := selectedCompilerProfile(os.Environ())
		if err != nil {
			return 1, err
		}
		fmt.Println(profile)
		return 0, nil
	}
	if len(args) != 1 {
		return 2, errors.New("compiler expects standard, hikari or ollvm")
	}
	profile, err := normalizeCompilerProfile(args[0])
	if err != nil {
		return 2, err
	}
	root, err := homeDir()
	if err != nil {
		return 1, err
	}
	if info, err := os.Stat(compilerExecutable(root, "clang", profile)); err != nil || !info.Mode().IsRegular() {
		return 1, fmt.Errorf("%s compiler is not installed", profile)
	}
	if err = saveCompilerPreference(profile); err != nil {
		return 1, err
	}
	fmt.Println("Default compiler:", profile)
	return 0, nil
}
