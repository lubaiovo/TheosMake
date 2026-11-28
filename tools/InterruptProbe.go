//go:build windows

// Development-only probe. Its hidden child console isolates Ctrl+C from the
// invoking terminal, so testing interruption cannot signal the user's shell.
package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"syscall"
	"time"
	"unsafe"
)

func main() {
	if err := probe(); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

func descendants(parent uint32) ([]uint32, error) {
	snapshot, err := syscall.CreateToolhelp32Snapshot(syscall.TH32CS_SNAPPROCESS, 0)
	if err != nil {
		return nil, err
	}
	defer syscall.CloseHandle(snapshot)
	entry := syscall.ProcessEntry32{Size: uint32(unsafe.Sizeof(syscall.ProcessEntry32{}))}
	parents := map[uint32]uint32{}
	names := map[uint32]string{}
	for err = syscall.Process32First(snapshot, &entry); err == nil; err = syscall.Process32Next(snapshot, &entry) {
		parents[entry.ProcessID] = entry.ParentProcessID
		names[entry.ProcessID] = syscall.UTF16ToString(entry.ExeFile[:])
	}
	seen := map[uint32]bool{parent: true}
	changed := true
	for changed {
		changed = false
		for child, p := range parents {
			if seen[p] && !seen[child] {
				seen[child] = true
				changed = true
			}
		}
	}
	var children []uint32
	for child := range seen {
		if child != parent && names[child] != "conhost.exe" {
			children = append(children, child)
		}
	}
	return children, nil
}

func probe() error {
	if len(os.Args) != 3 {
		return fmt.Errorf("usage: InterruptProbe.exe MAKE DIRECTORY")
	}
	makePath, err := filepath.Abs(os.Args[1])
	if err != nil {
		return err
	}
	dir, err := filepath.Abs(os.Args[2])
	if err != nil {
		return err
	}
	if err = os.MkdirAll(dir, 0755); err != nil {
		return err
	}
	fixture := "include $(THEOS)/makefiles/common.mk\n.PHONY: interrupt-probe\ninterrupt-probe:\n\t@echo ready > started; sleep 30; echo completed > completed\ninclude $(THEOS_MAKE_PATH)/aggregate.mk\n"
	if err = os.WriteFile(filepath.Join(dir, "Makefile"), []byte(fixture), 0644); err != nil {
		return err
	}
	kernel := syscall.NewLazyDLL("kernel32.dll")
	freeConsole := kernel.NewProc("FreeConsole")
	attachConsole := kernel.NewProc("AttachConsole")
	setHandler := kernel.NewProc("SetConsoleCtrlHandler")
	generate := kernel.NewProc("GenerateConsoleCtrlEvent")
	command, err := syscall.UTF16PtrFromString(syscall.EscapeArg(makePath) + " interrupt-probe COLOR=0")
	if err != nil {
		return err
	}
	cwd, _ := syscall.UTF16PtrFromString(dir)
	startup := syscall.StartupInfo{Cb: uint32(unsafe.Sizeof(syscall.StartupInfo{})), Flags: 1, ShowWindow: 0}
	var process syscall.ProcessInformation
	if err = syscall.CreateProcess(nil, command, nil, nil, false, 0x10, nil, cwd, &startup, &process); err != nil {
		return err
	}
	defer syscall.CloseHandle(process.Process)
	defer syscall.CloseHandle(process.Thread)
	stopped := false
	defer func() {
		if !stopped {
			syscall.TerminateProcess(process.Process, 1)
		}
	}()
	deadline := time.Now().Add(10 * time.Second)
	for {
		if _, err = os.Stat(filepath.Join(dir, "started")); err == nil {
			break
		}
		if time.Now().After(deadline) {
			return fmt.Errorf("child build did not start")
		}
		time.Sleep(50 * time.Millisecond)
	}
	// Wait until the recipe has a live descendant, not merely a buffered log.
	children, err := descendants(process.ProcessId)
	if err != nil {
		return err
	}
	if len(children) == 0 {
		return fmt.Errorf("recipe has no live child to interrupt")
	}
	var childHandles []syscall.Handle
	var childPIDs []uint32
	for _, pid := range children {
		h, err := syscall.OpenProcess(syscall.SYNCHRONIZE, false, pid)
		if err == nil {
			childHandles = append(childHandles, h)
			childPIDs = append(childPIDs, pid)
			defer syscall.CloseHandle(h)
		}
	}
	freeConsole.Call()
	ok, _, callErr := attachConsole.Call(uintptr(process.ProcessId))
	if ok == 0 {
		return fmt.Errorf("attach child console: %v", callErr)
	}
	defer freeConsole.Call()
	setHandler.Call(0, 1)
	start := time.Now()
	ok, _, callErr = generate.Call(0, 0)
	if ok == 0 {
		return fmt.Errorf("generate Ctrl+C: %v", callErr)
	}
	result, err := syscall.WaitForSingleObject(process.Process, 10000)
	if err != nil {
		return err
	}
	if result != syscall.WAIT_OBJECT_0 {
		return fmt.Errorf("build did not stop after Ctrl+C")
	}
	stopped = true
	var code uint32
	syscall.GetExitCodeProcess(process.Process, &code)
	if code == 0 {
		return fmt.Errorf("interrupted build reported success")
	}
	for i, handle := range childHandles {
		status, err := syscall.WaitForSingleObject(handle, 5000)
		if err != nil || status != syscall.WAIT_OBJECT_0 {
			return fmt.Errorf("descendant %d still running after Ctrl+C", childPIDs[i])
		}
	}
	if _, err = os.Stat(filepath.Join(dir, "completed")); err == nil {
		return fmt.Errorf("interrupted recipe completed")
	}
	return json.NewEncoder(os.Stdout).Encode(map[string]any{"ctrlC": true, "exitCode": code, "stoppedSeconds": time.Since(start).Seconds(), "completed": false, "childPID": process.ProcessId, "descendantsStopped": len(childHandles)})
}
