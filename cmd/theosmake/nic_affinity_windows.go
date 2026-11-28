//go:build windows

package main

import (
	"fmt"
	"syscall"
	"unsafe"
)

var getProcessAffinity = processKernel.NewProc("GetProcessAffinityMask")
var setProcessAffinity = processKernel.NewProc("SetProcessAffinityMask")

// Constrain only the NIC interpreter, while it is still suspended. On the
// validation host, several native Perl versions intermittently corrupt object
// state with unrestricted scheduling; fixed-processor runs avoid the failure.
// This is a documented compatibility measure, not a diagnosis of its cause.
// Make, Clang, other Perl tools, and the parent process keep their own affinity.
func constrainNICProcess(pid int) error {
	h, err := syscall.OpenProcess(0x0200|0x0400, false, uint32(pid)) // SET_INFORMATION | QUERY_INFORMATION
	if err != nil {
		return fmt.Errorf("open suspended NIC process: %w", err)
	}
	defer syscall.CloseHandle(h)
	var allowed, system uintptr
	ok, _, callErr := getProcessAffinity.Call(uintptr(h), uintptr(unsafe.Pointer(&allowed)), uintptr(unsafe.Pointer(&system)))
	if ok == 0 || allowed == 0 {
		return fmt.Errorf("query NIC processor affinity: mask=%#x: %v", allowed, callErr)
	}
	// Select the lowest processor already allowed by the parent/Windows job.
	// Never widen an existing affinity restriction or alter system-wide settings.
	selected := allowed & -allowed
	ok, _, callErr = setProcessAffinity.Call(uintptr(h), selected)
	if ok == 0 {
		return fmt.Errorf("set NIC processor affinity: %w", callErr)
	}
	var actual uintptr
	ok, _, callErr = getProcessAffinity.Call(uintptr(h), uintptr(unsafe.Pointer(&actual)), uintptr(unsafe.Pointer(&system)))
	if ok == 0 || actual != selected {
		return fmt.Errorf("verify NIC processor affinity: got=%#x expected=%#x: %v", actual, selected, callErr)
	}
	return nil
}
