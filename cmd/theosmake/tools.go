package main

import (
	"errors"
	"os"
	"path/filepath"
	"strings"
)

func runTheosScript(name string, args []string) (int, error) {
	root, err := homeDir()
	if err != nil {
		return 1, err
	}
	return runWithNICAffinity(filepath.Join(root, "perl", "perl", "bin", "perl.exe"), append([]string{filepath.Join(root, "theos", "bin", name)}, args...), buildEnv(root), name == "nic.pl")
}

// Resolve against the bundled tool directories, never the caller's stale PATH.
// This avoids accidentally selecting Git's MSYS Perl or another make installation.
func bundledTool(root, name string) (string, error) {
	if name == "" || name == "." || name == ".." || strings.ContainsAny(name, `/\\:`) {
		return "", errors.New("exec expects a bundled tool name, without a path")
	}
	if !strings.HasSuffix(strings.ToLower(name), ".exe") {
		name += ".exe"
	}
	switch strings.ToLower(name) {
	case "ssh.exe", "scp.exe", "sftp.exe", "ssh-keygen.exe":
		return nativeSSHTool(root, name)
	}
	for _, dir := range []string{"bin", "perl/perl/bin", "toolchain/windows/iphone/bin"} {
		path := filepath.Join(root, filepath.FromSlash(dir), name)
		if info, err := os.Stat(path); err == nil && info.Mode().IsRegular() {
			return path, nil
		}
	}
	return "", errors.New("bundled tool not found; run theosmake doctor to check this installation")
}

func runNativeTool(args []string) (int, error) {
	if len(args) == 0 {
		return 2, errors.New("exec requires a bundled tool name and optional arguments")
	}
	root, err := homeDir()
	if err != nil {
		return 1, err
	}
	path, err := bundledTool(root, args[0])
	if err != nil {
		return 2, err
	}
	return run(path, args[1:], buildEnv(root))
}
