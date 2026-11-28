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
	"strings"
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

func verifyRuntime(args []string) (int, error) {
	root, err := homeDir()
	if err != nil {
		return 1, err
	}
	body, err := os.ReadFile(filepath.Join(root, "runtime-manifest.json"))
	if err != nil {
		return 1, fmt.Errorf("runtime manifest: %w", err)
	}
	var manifest runtimeManifest
	if err = json.Unmarshal(body, &manifest); err != nil {
		return 1, err
	}
	if manifest.Schema != 1 || len(manifest.Files) == 0 {
		return 1, errors.New("invalid runtime manifest")
	}
	issues := []string{}
	seen := map[string]bool{}
	for _, entry := range manifest.Files {
		rel := filepath.FromSlash(entry.Path)
		if filepath.IsAbs(rel) || filepath.VolumeName(rel) != "" || rel == ".." || strings.HasPrefix(filepath.Clean(rel), ".."+string(filepath.Separator)) {
			return 1, fmt.Errorf("unsafe manifest path %q", entry.Path)
		}
		key := strings.ToLower(filepath.Clean(rel))
		if seen[key] {
			return 1, fmt.Errorf("duplicate manifest path %s", entry.Path)
		}
		seen[key] = true
		path := filepath.Join(root, rel)
		info, err := os.Lstat(path)
		if err != nil {
			issues = append(issues, entry.Path+": missing")
			continue
		}
		if !info.Mode().IsRegular() || info.Size() != entry.Size {
			issues = append(issues, entry.Path+": type/size mismatch")
			continue
		}
		f, err := os.Open(path)
		if err != nil {
			issues = append(issues, entry.Path+": "+err.Error())
			continue
		}
		h := sha256.New()
		_, err = io.Copy(h, f)
		f.Close()
		if err != nil || !strings.EqualFold(hex.EncodeToString(h.Sum(nil)), entry.SHA256) {
			issues = append(issues, entry.Path+": checksum mismatch")
		}
	}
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
