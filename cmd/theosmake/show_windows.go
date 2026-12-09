//go:build windows

package main

import (
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
)

// explorerSelectCommandLine builds the raw command line for Explorer. Explorer
// parses "/select,<path>" itself and does not follow CommandLineToArgvW, so the
// path is quoted as one unit after the comma rather than escaped by os/exec.
func explorerSelectCommandLine(explorer, target string) (string, error) {
	if strings.ContainsAny(target, "\"\r\n") {
		return "", fmt.Errorf("cannot pass path %q to Explorer", target)
	}
	return `"` + explorer + `" /select,"` + target + `"`, nil
}

// showInExplorer replaces upstream Theos's "cygpath -aw | explorer /select,"
// recipe on Windows: it accepts the POSIX-style or relative path recorded in
// .theos/last_package, and does not report Explorer's exit status, which is 1
// even after the window opens successfully.
func showInExplorer(args []string) (int, error) {
	if len(args) != 1 || strings.TrimSpace(args[0]) == "" {
		return 2, errors.New("show-in-explorer expects one package path; build with make package first")
	}
	target, err := filepath.Abs(filepath.FromSlash(strings.TrimSpace(args[0])))
	if err != nil {
		return 1, err
	}
	if _, err = os.Stat(target); err != nil {
		return 1, fmt.Errorf("package not found: %w", err)
	}
	explorer := filepath.Join(os.Getenv("SystemRoot"), "explorer.exe")
	if !filepath.IsAbs(explorer) {
		return 1, errors.New("SystemRoot is not set; cannot locate explorer.exe")
	}
	line, err := explorerSelectCommandLine(explorer, target)
	if err != nil {
		return 2, err
	}
	cmd := exec.Command(explorer)
	cmd.SysProcAttr = &syscall.SysProcAttr{CmdLine: line}
	if err = cmd.Start(); err != nil {
		return 1, err
	}
	return 0, cmd.Process.Release()
}
