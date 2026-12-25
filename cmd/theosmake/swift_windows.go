//go:build windows

package main

import (
	"crypto/sha256"
	"fmt"
	"path/filepath"
	"runtime"
	"strings"
	"syscall"
	"unsafe"
)

func swiftOutputMutex(path string) (func(func()) error, func(), error) {
	return namedPathMutex("SwiftOutput", path)
}

// namedPathMutex serializes helpers which share one file, identified by path.
func namedPathMutex(purpose, path string) (func(func()) error, func(), error) {
	if path == "-" {
		return func(f func()) error { f(); return nil }, func() {}, nil
	}
	key := sha256.Sum256([]byte(strings.ToLower(filepath.Clean(path))))
	name, _ := syscall.UTF16PtrFromString(fmt.Sprintf("Local\\TheosMake.%s.%x", purpose, key[:16]))
	handle, _, err := processKernel.NewProc("CreateMutexW").Call(0, 0, uintptr(unsafe.Pointer(name)))
	if handle == 0 {
		return nil, nil, fmt.Errorf("create %s mutex: %w", purpose, err)
	}
	close := func() { syscall.CloseHandle(syscall.Handle(handle)) }
	lock := func(f func()) error {
		runtime.LockOSThread()
		defer runtime.UnlockOSThread()
		result, _, err := processKernel.NewProc("WaitForSingleObject").Call(handle, 0xffffffff)
		if result != 0 && result != 0x80 {
			return fmt.Errorf("wait for %s mutex: %w", purpose, err)
		}
		defer processKernel.NewProc("ReleaseMutex").Call(handle)
		f()
		return nil
	}
	return lock, close, nil
}
