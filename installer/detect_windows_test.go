package main

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"testing"
)

func detectionFixture(t *testing.T, name string) string {
	t.Helper()
	root := filepath.Join(t.TempDir(), name)
	if err := os.MkdirAll(root, 0700); err != nil {
		t.Fatal(err)
	}
	marker, _ := json.Marshal(map[string]any{"backend": "win32", "version": "0.1.4-dev"})
	owner, _ := json.Marshal(map[string]any{"schema": 1, "destination": root})
	for name, data := range map[string][]byte{".theosmake-runtime.json": marker, ".theosmake-install.json": owner} {
		if err := os.WriteFile(filepath.Join(root, name), data, 0600); err != nil {
			t.Fatal(err)
		}
	}
	return root
}

func TestDetectionMissingAndStalePaths(t *testing.T) {
	root := filepath.Join(t.TempDir(), "missing")
	called := false
	result := detectCandidates(context.Background(), []string{root, root}, "", func(context.Context, string) error { called = true; return nil })
	if result.Status != "missing" || called {
		t.Fatalf("unexpected detection %+v called=%v", result, called)
	}
}

func TestDetectionDamagedIsNotReady(t *testing.T) {
	root := detectionFixture(t, "broken")
	result := detectCandidates(context.Background(), []string{root}, "", func(context.Context, string) error { return errors.New("missing compiler") })
	if result.Status != "damaged" || result.Destination != root || result.Detail != "missing compiler" {
		t.Fatalf("%+v", result)
	}
	if err := os.Remove(filepath.Join(root, ".theosmake-install.json")); err != nil {
		t.Fatal(err)
	}
	called := false
	result = detectCandidates(context.Background(), []string{root}, "", func(context.Context, string) error { called = true; return nil })
	if result.Status != "damaged" || called {
		t.Fatalf("unowned directory executed probe: %+v", result)
	}
}

func TestDetectionFindsHealthyInstallAfterBrokenOne(t *testing.T) {
	broken := detectionFixture(t, "broken")
	healthy := detectionFixture(t, "healthy")
	called := map[string]int{}
	result := detectCandidates(context.Background(), []string{broken, broken, healthy}, "", func(_ context.Context, path string) error {
		called[path]++
		if path == broken {
			return errors.New("broken")
		}
		return nil
	})
	if result.Status != "ready" || result.Destination != healthy || result.Version != "0.1.4-dev" || called[broken] != 1 || called[healthy] != 1 {
		t.Fatalf("%+v probes=%v", result, called)
	}
}

func TestExternalTheosIsNotClaimedReady(t *testing.T) {
	result := detectCandidates(context.Background(), nil, `C:\OtherTheos`, func(context.Context, string) error { t.Fatal("unexpected probe"); return nil })
	if result.Status != "external" {
		t.Fatalf("%+v", result)
	}
}
