//go:build windows

package main

import (
	"fmt"
	"os"
	"os/exec"
	"syscall"
	"unsafe"
)

// Every launched command and its descendants belong to a Windows job. Closing
// or cancelling the job prevents orphaned compiler/recipe processes.
type processJob struct{ handle syscall.Handle }
type jobBasicLimit struct {
	ProcessTime       int64
	JobTime           int64
	Flags             uint32
	MinimumWorkingSet uintptr
	MaximumWorkingSet uintptr
	ActiveProcesses   uint32
	Affinity          uintptr
	Priority          uint32
	Scheduling        uint32
}
type jobExtendedLimit struct {
	Basic             jobBasicLimit
	IO                [6]uint64
	ProcessMemory     uintptr
	JobMemory         uintptr
	PeakProcessMemory uintptr
	PeakJobMemory     uintptr
}

var processKernel = syscall.NewLazyDLL("kernel32.dll")
var createJob = processKernel.NewProc("CreateJobObjectW")
var setJob = processKernel.NewProc("SetInformationJobObject")
var assignJob = processKernel.NewProc("AssignProcessToJobObject")
var terminateJob = processKernel.NewProc("TerminateJobObject")
var isProcessInJob = processKernel.NewProc("IsProcessInJob")

// insideManagedJob reports whether an ancestor TheosMake helper already placed
// this process in its kill-on-close job. Both the inherited marker and the
// kernel's view must agree; the marker alone never skips job creation.
func insideManagedJob() bool {
	if os.Getenv(managedJobVariable) != "1" {
		return false
	}
	current, err := syscall.GetCurrentProcess()
	if err != nil {
		return false
	}
	var inJob int32
	ok, _, _ := isProcessInJob.Call(uintptr(current), 0, uintptr(unsafe.Pointer(&inJob)))
	return ok != 0 && inJob != 0
}

// Suspend before the first user instruction, assign the process to its job,
// then resume. Otherwise a fast child could spawn outside the job.
func prepareJobProcess(cmd *exec.Cmd) {
	cmd.SysProcAttr = &syscall.SysProcAttr{CreationFlags: 0x00000004} // CREATE_SUSPENDED
}

func resumeJobProcess(pid int) error {
	snapshot, err := syscall.CreateToolhelp32Snapshot(0x00000004, 0) // TH32CS_SNAPTHREAD
	if err != nil {
		return fmt.Errorf("snapshot suspended thread: %w", err)
	}
	defer syscall.CloseHandle(snapshot)
	type threadEntry struct {
		Size, Usage, ID, ProcessID  uint32
		BasePriority, DeltaPriority int32
		Flags                       uint32
	}
	entry := threadEntry{}
	entry.Size = uint32(unsafe.Sizeof(entry))
	first := processKernel.NewProc("Thread32First")
	next := processKernel.NewProc("Thread32Next")
	open := processKernel.NewProc("OpenThread")
	resume := processKernel.NewProc("ResumeThread")
	for ok, _, _ := first.Call(uintptr(snapshot), uintptr(unsafe.Pointer(&entry))); ok != 0; ok, _, _ = next.Call(uintptr(snapshot), uintptr(unsafe.Pointer(&entry))) {
		if entry.ProcessID != uint32(pid) {
			continue
		}
		handle, _, callErr := open.Call(0x0002, 0, uintptr(entry.ID)) // THREAD_SUSPEND_RESUME
		if handle == 0 {
			return fmt.Errorf("open suspended thread: %w", callErr)
		}
		count, _, callErr := resume.Call(handle)
		syscall.CloseHandle(syscall.Handle(handle))
		if uint32(count) == 0xffffffff {
			return fmt.Errorf("resume process thread: %w", callErr)
		}
		return nil
	}
	return fmt.Errorf("no suspended thread found for process %d", pid)
}

func newProcessJob() (*processJob, error) {
	handle, _, err := createJob.Call(0, 0)
	if handle == 0 {
		return nil, fmt.Errorf("create process job: %w", err)
	}
	job := &processJob{syscall.Handle(handle)}
	info := jobExtendedLimit{}
	info.Basic.Flags = 0x2000 // JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
	ok, _, err := setJob.Call(handle, 9, uintptr(unsafe.Pointer(&info)), unsafe.Sizeof(info))
	if ok == 0 {
		job.close()
		return nil, fmt.Errorf("configure process job: %w", err)
	}
	return job, nil
}
func (j *processJob) assign(pid int) error {
	h, err := syscall.OpenProcess(0x0100|0x0001, false, uint32(pid))
	if err != nil {
		return err
	}
	defer syscall.CloseHandle(h)
	ok, _, err := assignJob.Call(uintptr(j.handle), uintptr(h))
	if ok == 0 {
		return fmt.Errorf("assign process job: %w", err)
	}
	return nil
}
func (j *processJob) terminate(code uint32) { terminateJob.Call(uintptr(j.handle), uintptr(code)) }
func (j *processJob) close() {
	if j.handle != 0 {
		syscall.CloseHandle(j.handle)
		j.handle = 0
	}
}
