//go:build windows

package main

import (
	"os"
	"strings"
	"testing"
)

const jobChildVariable = "THEOSMAKE_TEST_JOB_CHILD"

// Child half of TestNestedHelpersReuseOwnerJob: exit 0 only when the job owner
// marked this process and the kernel confirms job membership.
func TestManagedJobChild(t *testing.T) {
	if os.Getenv(jobChildVariable) != "1" {
		t.Skip("child process only")
	}
	if !insideManagedJob() {
		os.Exit(3)
	}
	os.Exit(0)
}

func TestNestedHelpersReuseOwnerJob(t *testing.T) {
	t.Setenv(managedJobVariable, "")
	if insideManagedJob() {
		t.Fatal("an unmarked process must create its own job")
	}
	env := append(os.Environ(), jobChildVariable+"=1")
	code, err := run(os.Args[0], []string{"-test.run=^TestManagedJobChild$"}, env)
	if err != nil || code != 0 {
		t.Fatalf("child started by the job owner did not see a managed job: code %d err %v", code, err)
	}
}

func TestManagedJobMarkerReplacesExistingSpelling(t *testing.T) {
	env := withManagedJobMarker([]string{"PATH=x", "theosmake_build_job=0", "A=b"})
	count := 0
	for _, entry := range env {
		if name, value, _ := strings.Cut(entry, "="); strings.EqualFold(name, managedJobVariable) {
			count++
			if value != "1" {
				t.Fatalf("marker value %q", value)
			}
		}
	}
	if count != 1 || env[0] != "PATH=x" || env[1] != "A=b" {
		t.Fatalf("unexpected environment %q", env)
	}
}
