package main

import (
	"fmt"
	"os"
	"strings"
)

func normalizeDependencyPaths(body string) string {
	var result strings.Builder
	for i := 0; i < len(body); i++ {
		if body[i] == '\\' && i+1 < len(body) {
			next := body[i+1]
			if next == '\\' {
				result.WriteByte('/')
				i++
				continue
			}
			if next != ' ' && next != '\t' && next != '\r' && next != '\n' && next != '#' && next != ':' {
				result.WriteByte('/')
				continue
			}
		}
		result.WriteByte(body[i])
	}
	return result.String()
}

// Apply the CPU policy only to the compiler child, preserving explicit values.
func clangChildEnvironment(parent []string) []string {
	const key = "THEOSMAKE_SCEV_EQCACHE"
	for _, entry := range parent {
		name, _, _ := strings.Cut(entry, "=")
		if strings.EqualFold(name, key) {
			return parent
		}
	}
	child := make([]string, len(parent)+1)
	copy(child, parent)
	child[len(parent)] = key + "=cpu"
	return child
}

func clang(name string, args []string) (int, error) {
	root, err := homeDir()
	if err != nil {
		return 1, err
	}
	profile, err := selectedCompilerProfile(os.Environ())
	if err != nil {
		return 1, err
	}
	executable := compilerExecutable(root, name, profile)
	if info, statErr := os.Stat(executable); statErr != nil || !info.Mode().IsRegular() {
		return 1, fmt.Errorf("%s compiler is not installed: %s", profile, executable)
	}
	compilerArgs := compilerProfileArguments(root, name, profile, args)
	code, err := run(executable, compilerArgs, clangChildEnvironment(os.Environ()))
	if err != nil || code != 0 {
		return code, err
	}
	for i, arg := range args {
		dep := ""
		if arg == "-MF" && i+1 < len(args) {
			dep = args[i+1]
		} else if strings.HasPrefix(arg, "-MF") && len(arg) > 3 {
			dep = arg[3:]
		}
		if dep != "" {
			body, err := os.ReadFile(dep)
			if err != nil {
				return 1, err
			}
			normalized := normalizeDependencyPaths(string(body))
			if normalized != string(body) {
				if err = os.WriteFile(dep, []byte(normalized), 0644); err != nil {
					return 1, err
				}
			}
		}
	}
	return 0, nil
}
