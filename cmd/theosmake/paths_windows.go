//go:build windows

package main

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"unicode"
	"unsafe"
)

func makePath(path string) (string, error) {
	absolute, err := filepath.Abs(path)
	if err != nil {
		return "", err
	}
	if !strings.ContainsFunc(absolute, unicode.IsSpace) {
		return absolute, nil
	}
	input, err := syscall.UTF16PtrFromString(absolute)
	if err != nil {
		return "", err
	}
	buffer := make([]uint16, 32768)
	proc := syscall.NewLazyDLL("kernel32.dll").NewProc("GetShortPathNameW")
	n, _, callErr := proc.Call(uintptr(unsafe.Pointer(input)), uintptr(unsafe.Pointer(&buffer[0])), uintptr(len(buffer)))
	if n == 0 || n >= uintptr(len(buffer)) {
		return "", fmt.Errorf("cannot resolve build directory %q: %v", absolute, callErr)
	}
	short := syscall.UTF16ToString(buffer[:n])
	if strings.ContainsFunc(short, unicode.IsSpace) {
		return "", fmt.Errorf("Theos does not support spaces in build paths, and Windows has no short name for %q; use a directory without spaces", absolute)
	}
	return short, nil
}

// Convert the working directory and GNU Make -C options in order. Only the
// child's working path changes; no source tree is copied or renamed.
func prepareMakePaths(args []string) ([]string, error) {
	cwd, err := os.Getwd()
	if err != nil {
		return nil, err
	}
	short, err := makePath(cwd)
	if err != nil {
		return nil, err
	}
	if err = os.Chdir(short); err != nil {
		return nil, err
	}
	result := append([]string(nil), args...)
	base := short
	for i := 0; i < len(result); i++ {
		arg := result[i]
		if arg == "--" {
			break
		}
		value, prefix := "", ""
		switch {
		case arg == "-C" || arg == "--directory":
			if i+1 >= len(result) {
				continue // Let GNU Make report its normal missing-argument error.
			}
			i++
			value = result[i]
		case strings.HasPrefix(arg, "--directory="):
			prefix, value = "--directory=", strings.TrimPrefix(arg, "--directory=")
		case strings.HasPrefix(arg, "-C"):
			prefix, value = "-C", strings.TrimPrefix(arg, "-C")
		default:
			continue
		}
		if !filepath.IsAbs(value) {
			value = filepath.Join(base, value)
		}
		path, err := makePath(value)
		if err != nil {
			return nil, err
		}
		result[i], base = prefix+path, path
	}
	return result, nil
}
