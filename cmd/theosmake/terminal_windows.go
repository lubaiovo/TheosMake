//go:build windows

package main

import (
	"syscall"
	"unsafe"
)

func enableTerminal() func() {
	kernel := syscall.NewLazyDLL("kernel32.dll")
	getMode := kernel.NewProc("GetConsoleMode")
	setMode := kernel.NewProc("SetConsoleMode")
	setCP := kernel.NewProc("SetConsoleOutputCP")
	getCP := kernel.NewProc("GetConsoleOutputCP")
	oldCP, _, _ := getCP.Call()
	setCP.Call(65001)
	type mode struct {
		handle syscall.Handle
		value  uint32
	}
	var modes []mode
	for _, id := range []int{syscall.STD_OUTPUT_HANDLE, syscall.STD_ERROR_HANDLE} {
		h, err := syscall.GetStdHandle(id)
		if err != nil {
			continue
		}
		var old uint32
		ok, _, _ := getMode.Call(uintptr(h), uintptr(unsafe.Pointer(&old)))
		if ok != 0 {
			setMode.Call(uintptr(h), uintptr(old|4))
			modes = append(modes, mode{h, old})
		}
	}
	return func() {
		for _, m := range modes {
			setMode.Call(uintptr(m.handle), uintptr(m.value))
		}
		if oldCP != 0 {
			setCP.Call(oldCP)
		}
	}
}
