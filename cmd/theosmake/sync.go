package main

import (
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
)

// Local archive-mode rsync subset used by Theos. Unknown options fail explicitly.
func syncFiles(args []string) error {
	var excludes, paths []string
	for i := 0; i < len(args); i++ {
		a := args[i]
		if a == "--exclude" {
			i++
			if i == len(args) {
				return errors.New("--exclude needs a pattern")
			}
			excludes = append(excludes, args[i])
		} else if strings.HasPrefix(a, "--exclude=") {
			excludes = append(excludes, strings.TrimPrefix(a, "--exclude="))
		} else if a == "-a" || a == "-r" || a == "-ra" || a == "-ar" || a == "--archive" || a == "--recursive" {
		} else if strings.HasPrefix(a, "-") {
			return fmt.Errorf("native local rsync does not support %s", a)
		} else {
			paths = append(paths, a)
		}
	}
	if len(paths) < 2 {
		return errors.New("rsync needs source and destination")
	}
	destination := filepath.Clean(paths[len(paths)-1])
	sources := paths[:len(paths)-1]
	excluded := func(rel string) bool {
		rel = forward(rel)
		for _, pattern := range excludes {
			pattern = strings.TrimSuffix(pattern, "/")
			target := rel
			if !strings.Contains(pattern, "/") {
				target = filepath.Base(rel)
			}
			if match, _ := filepath.Match(pattern, target); match {
				return true
			}
		}
		return false
	}
	var copyItem func(string, string, string) error
	copyItem = func(source, dest, rel string) error {
		if excluded(rel) {
			return nil
		}
		info, err := os.Lstat(source)
		if err != nil {
			return err
		}
		if info.IsDir() {
			if err = os.MkdirAll(dest, 0755); err != nil {
				return err
			}
			children, err := os.ReadDir(source)
			if err != nil {
				return err
			}
			for _, child := range children {
				if err = copyItem(filepath.Join(source, child.Name()), filepath.Join(dest, child.Name()), filepath.Join(rel, child.Name())); err != nil {
					return err
				}
			}
			return os.Chtimes(dest, info.ModTime(), info.ModTime())
		}
		if err = os.MkdirAll(filepath.Dir(dest), 0755); err != nil {
			return err
		}
		if info.Mode()&os.ModeSymlink != 0 {
			target, err := os.Readlink(source)
			if err != nil {
				return err
			}
			if existing, err := os.Readlink(dest); err == nil && existing == target {
				return nil
			}
			if old, err := os.Lstat(dest); err == nil {
				if old.IsDir() {
					return fmt.Errorf("refusing to replace directory with symlink: %s", dest)
				}
				if err = os.Remove(dest); err != nil {
					return err
				}
			}
			if err = os.Symlink(target, dest); err != nil {
				return fmt.Errorf("preserving symlink %s: %w (enable Windows Developer Mode or supply a symlink-capable layout)", source, err)
			}
			return nil
		}
		if !info.Mode().IsRegular() {
			return fmt.Errorf("unsupported special file %s", source)
		}
		if old, err := os.Lstat(dest); err == nil && old.Mode()&os.ModeSymlink != 0 {
			if err = os.Remove(dest); err != nil {
				return err
			}
		}
		// Same rule as rsync's quick check: equal size and time means unchanged.
		if old, err := os.Lstat(dest); err == nil && old.Mode().IsRegular() && old.Size() == info.Size() && old.ModTime().Equal(info.ModTime()) {
			return nil
		}
		in, err := os.Open(source)
		if err != nil {
			return err
		}
		defer in.Close()
		out, err := os.OpenFile(dest, os.O_CREATE|os.O_TRUNC|os.O_WRONLY, info.Mode().Perm())
		if err != nil {
			return err
		}
		_, copyErr := io.Copy(out, in)
		closeErr := out.Close()
		if copyErr != nil {
			return copyErr
		}
		if closeErr != nil {
			return closeErr
		}
		return os.Chtimes(dest, info.ModTime(), info.ModTime())
	}
	for _, source := range sources {
		info, err := os.Lstat(source)
		if err != nil {
			return err
		}
		target := destination
		if info.IsDir() {
			if !strings.HasSuffix(source, "/") && !strings.HasSuffix(source, "\\") {
				target = filepath.Join(destination, filepath.Base(filepath.Clean(source)))
			}
		} else {
			if destInfo, err := os.Stat(destination); err == nil && destInfo.IsDir() {
				target = filepath.Join(destination, filepath.Base(source))
			} else if len(sources) > 1 || strings.HasSuffix(paths[len(paths)-1], "/") {
				if err = os.MkdirAll(destination, 0755); err != nil {
					return err
				}
				target = filepath.Join(destination, filepath.Base(source))
			}
		}
		if err = copyItem(source, target, filepath.Base(filepath.Clean(source))); err != nil {
			return err
		}
	}
	return nil
}
