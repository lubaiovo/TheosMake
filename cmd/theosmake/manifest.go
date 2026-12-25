package main

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
)

type runtimeFile struct {
	Path   string `json:"path"`
	Size   int64  `json:"size"`
	SHA256 string `json:"sha256"`
}
type runtimeManifest struct {
	Schema int           `json:"schema"`
	Files  []runtimeFile `json:"files"`
}

// verifyManifestFile checks one entry and returns "" or an issue description.
func verifyManifestFile(root string, entry runtimeFile) string {
	path := filepath.Join(root, filepath.FromSlash(entry.Path))
	info, err := os.Lstat(path)
	if err != nil {
		return entry.Path + ": missing"
	}
	if !info.Mode().IsRegular() || info.Size() != entry.Size {
		return entry.Path + ": type/size mismatch"
	}
	f, err := os.Open(path)
	if err != nil {
		return entry.Path + ": " + err.Error()
	}
	h := sha256.New()
	_, err = io.Copy(h, f)
	f.Close()
	if err != nil || !strings.EqualFold(hex.EncodeToString(h.Sum(nil)), entry.SHA256) {
		return entry.Path + ": checksum mismatch"
	}
	return ""
}

// verifyManifestFiles hashes the runtime (about 20,000 files, roughly 1 GB)
// with a bounded worker pool and reports issues in manifest order.
func verifyManifestFiles(root string, files []runtimeFile, workers int) []string {
	if workers < 1 {
		workers = 1
	}
	if workers > 16 {
		workers = 16 // Disk bandwidth, not CPU, bounds larger pools.
	}
	results := make([]string, len(files))
	next := make(chan int)
	var wg sync.WaitGroup
	for w := 0; w < workers; w++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for i := range next {
				results[i] = verifyManifestFile(root, files[i])
			}
		}()
	}
	for i := range files {
		next <- i
	}
	close(next)
	wg.Wait()
	issues := []string{}
	for _, issue := range results {
		if issue != "" {
			issues = append(issues, issue)
		}
	}
	return issues
}

func readManifest(path string) (runtimeManifest, error) {
	var manifest runtimeManifest
	body, err := os.ReadFile(path)
	if err != nil {
		return manifest, err
	}
	if err = json.Unmarshal(body, &manifest); err != nil {
		return manifest, err
	}
	if manifest.Schema != 1 || len(manifest.Files) == 0 {
		return manifest, fmt.Errorf("invalid manifest %s", path)
	}
	return manifest, nil
}

// swiftComponentManifest lists the optional Swift toolchain, relative to its
// own directory, because it is installed separately from the runtime.
const swiftComponentManifest = "toolchains/swift/component.json"

func verifyRuntime(args []string) (int, error) {
	root, err := homeDir()
	if err != nil {
		return 1, err
	}
	manifest, err := readManifest(filepath.Join(root, "runtime-manifest.json"))
	if err != nil {
		return 1, fmt.Errorf("runtime manifest: %w", err)
	}
	component, componentErr := readManifest(filepath.Join(root, filepath.FromSlash(swiftComponentManifest)))
	if componentErr == nil {
		for _, entry := range component.Files {
			// Checked before the prefix, which would hide an absolute path.
			if !filepath.IsLocal(filepath.FromSlash(entry.Path)) {
				return 1, fmt.Errorf("unsafe manifest path %q", entry.Path)
			}
			entry.Path = "toolchains/swift/" + entry.Path
			manifest.Files = append(manifest.Files, entry)
		}
	} else if !errors.Is(componentErr, os.ErrNotExist) {
		return 1, fmt.Errorf("Swift component manifest: %w", componentErr)
	}
	seen := map[string]bool{}
	for _, entry := range manifest.Files {
		rel := filepath.FromSlash(entry.Path)
		clean := filepath.Clean(rel)
		if filepath.IsAbs(rel) || filepath.VolumeName(rel) != "" || clean == ".." || strings.HasPrefix(clean, ".."+string(filepath.Separator)) {
			return 1, fmt.Errorf("unsafe manifest path %q", entry.Path)
		}
		key := strings.ToLower(clean)
		if seen[key] {
			return 1, fmt.Errorf("duplicate manifest path %s", entry.Path)
		}
		seen[key] = true
	}
	issues := verifyManifestFiles(root, manifest.Files, runtime.NumCPU())
	if len(args) > 0 && args[0] == "--json" {
		err = printJSON(map[string]any{"checkedFiles": len(manifest.Files), "failures": issues})
	} else {
		fmt.Printf("Verified %d files; %d mismatches\n", len(manifest.Files), len(issues))
		for _, issue := range issues {
			fmt.Println(issue)
		}
	}
	if err != nil {
		return 1, err
	}
	if len(issues) > 0 {
		return 1, nil
	}
	return 0, nil
}
