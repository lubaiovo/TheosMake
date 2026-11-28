package main

import (
	"os"
	"path/filepath"
	"testing"
)

func isolatedSettings(t *testing.T) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), "用户 配置", "settings.json")
	t.Setenv("THEOSMAKE_SETTINGS", path)
	return path
}

func TestUserSettingsRoundTrip(t *testing.T) {
	path := isolatedSettings(t)
	settings, err := readUserSettings()
	if err != nil || settings != (userSettings{Schema: 1}) {
		t.Fatalf("missing settings: %+v, %v", settings, err)
	}
	for _, jobs := range []int{2, 0, 4} {
		want := userSettings{Schema: 1, MaxJobs: jobs}
		if err = saveUserSettings(want); err != nil {
			t.Fatal(err)
		}
		if settings, err = readUserSettings(); err != nil || settings != want {
			t.Fatalf("round trip: %+v, %v", settings, err)
		}
	}
	files, err := filepath.Glob(filepath.Join(filepath.Dir(path), ".settings-*.tmp"))
	if err != nil || len(files) != 0 {
		t.Fatalf("temporary files remain: %v, %v", files, err)
	}
}

func TestUserSettingsRejectCorruption(t *testing.T) {
	path := isolatedSettings(t)
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		t.Fatal(err)
	}
	for _, data := range []string{"", "null", `{}`, `{"schema":2}`, `{"schema":1}`, `{"schema":1,"maxJobs":null}`, `{"schema":1,"maxJobs":1,"maxJobs":0}`, `{"Schema":1,"maxJobs":1}`, `{"schema":1,"maxJobs":-1}`, `{"schema":1,"maxJobs":65537}`, `{"schema":1,"maxJobs":1.5}`, `{"schema":1,"typo":2}`, `{"schema":1} {"schema":1}`, string(make([]byte, 65537))} {
		if err := os.WriteFile(path, []byte(data), 0600); err != nil {
			t.Fatal(err)
		}
		if _, err := readUserSettings(); err == nil {
			t.Fatalf("accepted invalid settings %q", data[:min(len(data), 100)])
		}
	}
}

func TestInvalidSettingsSavePreservesFile(t *testing.T) {
	path := isolatedSettings(t)
	if err := saveUserSettings(userSettings{Schema: 1, MaxJobs: 2}); err != nil {
		t.Fatal(err)
	}
	before, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	for _, settings := range []userSettings{{Schema: 0}, {Schema: 1, MaxJobs: -1}} {
		if err = saveUserSettings(settings); err == nil {
			t.Fatal("saved invalid settings")
		}
	}
	after, err := os.ReadFile(path)
	if err != nil || string(before) != string(after) {
		t.Fatalf("existing file changed: %v", err)
	}
}

func TestSettingsPathRequiresAbsoluteOverride(t *testing.T) {
	for _, path := range []string{"", "relative.json", `C:settings.json`} {
		t.Setenv("THEOSMAKE_SETTINGS", path)
		if _, err := userSettingsPath(); err == nil {
			t.Fatalf("accepted relative override %q", path)
		}
	}
}

func TestConfiguredJobs(t *testing.T) {
	for _, tc := range []struct{ jobs, cpus, want int }{{0, 16, 16}, {2, 16, 2}, {64, 16, 16}, {0, 0, 1}, {1, 16, 1}} {
		if got := configuredJobs(userSettings{Schema: 1, MaxJobs: tc.jobs}, tc.cpus); got != tc.want {
			t.Fatalf("jobs=%d cpus=%d: got %d want %d", tc.jobs, tc.cpus, got, tc.want)
		}
	}
}
