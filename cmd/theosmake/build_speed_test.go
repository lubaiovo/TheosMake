package main

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

func TestControlFieldMatchesGrepAndCut(t *testing.T) {
	body := []byte("Package: com.example.demo\r\nversion: 1.2.3\nArchitecture:iphoneos-arm\nName: A B  C\nDescription: x\n Version: folded\n")
	for name, want := range map[string]string{
		"Package": "com.example.demo", "Version": "1.2.3", "Architecture": "Architecture:iphoneos-arm",
		"Name": "A B  C", "Missing": "",
	} {
		if got := controlFieldValue(body, name); got != want {
			t.Fatalf("%s = %q, want %q", name, got, want)
		}
	}
}

func TestBuildJobsReplaceStaleEnvironment(t *testing.T) {
	isolatedSettings(t)
	got := withBuildJobs([]string{"A=1", "theosmake_jobs=999"})
	if len(got) != 2 || got[0] != "A=1" || !strings.HasPrefix(got[1], "THEOSMAKE_JOBS=") || strings.HasSuffix(got[1], "=999") {
		t.Fatalf("unexpected environment %v", got)
	}
	if err := os.MkdirAll(filepath.Dir(os.Getenv("THEOSMAKE_SETTINGS")), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(os.Getenv("THEOSMAKE_SETTINGS"), []byte("{broken"), 0600); err != nil {
		t.Fatal(err)
	}
	if got := withBuildJobs([]string{"A=1", "THEOSMAKE_JOBS=999"}); len(got) != 1 {
		t.Fatalf("invalid settings were exported: %v", got)
	}
}

func TestPackageVersionIgnoresLeftoverLockAndSerializes(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("_THEOS_LOCAL_DATA_DIR", dir)
	path := filepath.Join(dir, "packages", "com.example.demo-1.0")
	if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path+".lock", nil, 0600); err != nil {
		t.Fatal(err)
	}
	started := time.Now()
	const builds = 8
	var wg sync.WaitGroup
	errs := make(chan error, builds)
	for range builds {
		wg.Add(1)
		go func() {
			defer wg.Done()
			errs <- packageVersion([]string{"-N", "com.example.demo", "-V", "1.0"})
		}()
	}
	wg.Wait()
	close(errs)
	for err := range errs {
		if err != nil {
			t.Fatal(err)
		}
	}
	if body, err := os.ReadFile(path); err != nil || string(body) != "8" {
		t.Fatalf("build number = %q, %v", body, err)
	}
	if elapsed := time.Since(started); elapsed > 4*time.Second {
		t.Fatalf("leftover lock delayed packaging by %v", elapsed)
	}
	if _, err := os.Stat(path + ".lock"); !os.IsNotExist(err) {
		t.Fatal("leftover lock was not removed")
	}
}

func TestNamedMutexSurvivesKilledOwner(t *testing.T) {
	path := filepath.Join(os.Getenv("THEOSMAKE_TEST_MUTEX_DIR"), "held")
	if os.Getenv("THEOSMAKE_TEST_MUTEX_DIR") != "" {
		locked, _, err := namedPathMutex("Test", path)
		if err != nil {
			t.Fatal(err)
		}
		locked(func() { os.WriteFile(path, nil, 0600); time.Sleep(time.Minute) })
		return
	}
	dir := t.TempDir()
	path = filepath.Join(dir, "held")
	child := exec.Command(os.Args[0], "-test.run=^TestNamedMutexSurvivesKilledOwner$")
	child.Env = append(os.Environ(), "THEOSMAKE_TEST_MUTEX_DIR="+dir)
	if err := child.Start(); err != nil {
		t.Fatal(err)
	}
	for deadline := time.Now().Add(20 * time.Second); ; time.Sleep(20 * time.Millisecond) {
		if _, err := os.Stat(path); err == nil {
			break
		}
		if time.Now().After(deadline) {
			child.Process.Kill()
			t.Fatal("child did not take the mutex")
		}
	}
	child.Process.Kill()
	child.Wait()
	locked, release, err := namedPathMutex("Test", path)
	if err != nil {
		t.Fatal(err)
	}
	defer release()
	done := make(chan error, 1)
	go func() { done <- locked(func() {}) }()
	select {
	case err := <-done:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("mutex stayed locked after its owner was killed")
	}
}

func TestSyncSkipsUnchangedAndCopiesChangedFiles(t *testing.T) {
	root := t.TempDir()
	source, dest := filepath.Join(root, "source"), filepath.Join(root, "dest")
	os.MkdirAll(source, 0755)
	file := filepath.Join(source, "a.txt")
	stamp := time.Now().Add(-time.Hour).Truncate(time.Second)
	write := func(path, body string, when time.Time) {
		t.Helper()
		if err := os.WriteFile(path, []byte(body), 0644); err != nil {
			t.Fatal(err)
		}
		if err := os.Chtimes(path, when, when); err != nil {
			t.Fatal(err)
		}
	}
	run := func(want string) {
		t.Helper()
		if err := syncFiles([]string{"-a", source + "/", dest}); err != nil {
			t.Fatal(err)
		}
		if body, _ := os.ReadFile(filepath.Join(dest, "a.txt")); string(body) != want {
			t.Fatalf("destination = %q, want %q", body, want)
		}
	}
	write(file, "one", stamp)
	run("one")
	write(filepath.Join(dest, "a.txt"), "ONE", stamp) // Equal size and time: left alone.
	run("ONE")
	write(file, "two", stamp.Add(time.Second))
	run("two")
	write(file, "three", stamp.Add(time.Second))
	run("three")
}
