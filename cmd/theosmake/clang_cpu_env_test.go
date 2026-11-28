package main

import (
	"encoding/json"
	"os"
	"os/exec"
	"reflect"
	"strings"
	"testing"
)

func TestClangChildEnvironmentDefault(t *testing.T) {
	parent := make([]string, 4, 8)
	copy(parent, []string{
		"PATH=C:\\native-tools",
		"THEOSMAKE_SCEV_EQCACHE_STATS=C:\\existing-stats.json",
		"THEOSMAKE_SCEV_EQCACHE_EXTRA=unchanged",
		"=C:=C:\\project",
	})
	backing := parent[:cap(parent)]
	for i := len(parent); i < len(backing); i++ {
		backing[i] = "unused-parent-storage"
	}
	before := append([]string(nil), backing...)
	child := clangChildEnvironment(parent)
	want := append(append([]string(nil), parent...), "THEOSMAKE_SCEV_EQCACHE=cpu")
	if !reflect.DeepEqual(child, want) {
		t.Fatalf("compiler child env = %q, want %q", child, want)
	}
	if !reflect.DeepEqual(backing, before) {
		t.Fatal("default policy changed parent entries or unused backing storage")
	}
	child[0] = "child-owned-change"
	if !reflect.DeepEqual(backing, before) {
		t.Fatal("default policy shares writable backing storage with the parent")
	}
	if got := clangChildEnvironment(nil); !reflect.DeepEqual(got, []string{"THEOSMAKE_SCEV_EQCACHE=cpu"}) {
		t.Fatalf("empty parent env = %q", got)
	}
}

func TestClangChildEnvironmentPreservesExplicitValues(t *testing.T) {
	for _, entry := range []string{
		"THEOSMAKE_SCEV_EQCACHE=off",
		"THEOSMAKE_SCEV_EQCACHE=cpu",
		"THEOSMAKE_SCEV_EQCACHE=count",
		"THEOSMAKE_SCEV_EQCACHE=oracle",
		"THEOSMAKE_SCEV_EQCACHE=unknown-user-choice",
		"THEOSMAKE_SCEV_EQCACHE=",
		"theosmake_scev_eqcache=off",
		"TheosMake_Scev_EqCache=custom",
	} {
		t.Run(entry, func(t *testing.T) {
			parent := []string{"PATH=C:\\native-tools", entry, "OTHER=value=with=equals"}
			before := append([]string(nil), parent...)
			if got := clangChildEnvironment(parent); !reflect.DeepEqual(got, before) {
				t.Fatalf("explicit child env = %q, want unchanged %q", got, before)
			}
			if !reflect.DeepEqual(parent, before) {
				t.Fatal("explicit policy changed parent env")
			}
		})
	}
	// Keep caller-provided duplicates untouched; child launch owns OS deduplication.
	duplicates := []string{"THEOSMAKE_SCEV_EQCACHE=off", "theosmake_scev_eqcache=cpu"}
	if got := clangChildEnvironment(duplicates); !reflect.DeepEqual(got, duplicates) {
		t.Fatalf("caller-provided duplicate keys changed: %q", got)
	}
}

const clangCPUEnvChildMarker = "THEOSMAKE_CPU_ENV_TEST_CHILD"

func TestClangCPUEnvChild(t *testing.T) {
	if os.Getenv(clangCPUEnvChildMarker) != "1" {
		return
	}
	if err := json.NewEncoder(os.Stdout).Encode(os.Environ()); err != nil {
		os.Exit(2)
	}
	os.Exit(0)
}

func TestClangChildEnvironmentAtProcessBoundary(t *testing.T) {
	executable, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	processBefore := os.Environ()
	var parent []string
	for _, entry := range processBefore {
		key, _, _ := strings.Cut(entry, "=")
		if !strings.EqualFold(key, "THEOSMAKE_SCEV_EQCACHE") && !strings.EqualFold(key, clangCPUEnvChildMarker) {
			parent = append(parent, entry)
		}
	}
	parent = append(parent, clangCPUEnvChildMarker+"=1")
	for _, explicit := range []string{"", "THEOSMAKE_SCEV_EQCACHE=off", "THEOSMAKE_SCEV_EQCACHE=", "theosmake_scev_eqcache=custom"} {
		input := append([]string(nil), parent...)
		if explicit != "" {
			input = append(input, explicit)
		}
		cmd := exec.Command(executable, "-test.run=^TestClangCPUEnvChild$")
		cmd.Env = clangChildEnvironment(input)
		output, err := cmd.Output()
		if err != nil {
			t.Fatalf("own test child failed: %v", err)
		}
		var actual []string
		if err := json.Unmarshal(output, &actual); err != nil {
			t.Fatalf("own child env JSON: %v; output %q", err, output)
		}
		want := "cpu"
		if explicit != "" {
			_, want, _ = strings.Cut(explicit, "=")
		}
		count := 0
		for _, entry := range actual {
			key, value, _ := strings.Cut(entry, "=")
			if strings.EqualFold(key, "THEOSMAKE_SCEV_EQCACHE") {
				count++
				if value != want {
					t.Fatalf("child mode = %q, want %q", value, want)
				}
			} else if strings.HasPrefix(strings.ToUpper(key), "THEOSMAKE_") {
				found := false
				for _, original := range input {
					if original == entry {
						found = true
						break
					}
				}
				if !found {
					t.Fatalf("policy introduced unrelated child experiment %q", entry)
				}
			}
		}
		if count != 1 {
			t.Fatalf("child mode count = %d, want 1", count)
		}
	}
	if !reflect.DeepEqual(os.Environ(), processBefore) {
		t.Fatal("compiler child policy changed the current process environment")
	}
}
