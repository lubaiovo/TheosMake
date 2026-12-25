package main

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"

	"howett.net/plist"
)

func packageVersion(args []string) error {
	name, version := "", ""
	for i := 0; i < len(args); i++ {
		if i+1 == len(args) {
			return errors.New("package-version expects -N NAME -V VERSION")
		}
		switch args[i] {
		case "-N":
			name = args[i+1]
		case "-V":
			version = args[i+1]
		default:
			return fmt.Errorf("unknown package-version option %s", args[i])
		}
		i++
	}
	valid := regexp.MustCompile(`^[A-Za-z0-9+:.~\-]+$`)
	if !valid.MatchString(name) || !valid.MatchString(version) {
		return errors.New("invalid package name/version for build number")
	}
	dir := os.Getenv("_THEOS_LOCAL_DATA_DIR")
	if dir == "" {
		return errors.New("_THEOS_LOCAL_DATA_DIR is not set")
	}
	dir = filepath.Join(dir, "packages")
	if err := os.MkdirAll(dir, 0755); err != nil {
		return err
	}
	path := filepath.Join(dir, name+"-"+version)
	absolute, err := filepath.Abs(path)
	if err != nil {
		return err
	}
	// Windows releases a mutex when its owner dies, so an interrupted build
	// cannot block later ones as a leftover lock file did.
	locked, release, err := namedPathMutex("PackageVersion", absolute)
	if err != nil {
		return err
	}
	defer release()
	var n int
	var updateErr error
	if err = locked(func() {
		os.Remove(path + ".lock") // Left behind by versions before 0.2.3.
		n, updateErr = nextBuildNumber(path)
	}); err != nil {
		return err
	}
	if updateErr != nil {
		return updateErr
	}
	fmt.Println(n)
	return nil
}

func nextBuildNumber(path string) (int, error) {
	n := 0
	if body, err := os.ReadFile(path); err == nil {
		value := strings.TrimSpace(string(body))
		if at := strings.LastIndex(value, "-"); at >= 0 {
			value = value[at+1:]
		}
		value = strings.Split(strings.Split(value, "+")[0], "~")[0]
		n, err = strconv.Atoi(value)
		if err != nil {
			return 0, fmt.Errorf("invalid build number in %s", path)
		}
	} else if !os.IsNotExist(err) {
		return 0, err
	}
	if err := os.WriteFile(path, []byte(strconv.Itoa(n+1)), 0644); err != nil {
		return 0, err
	}
	return n + 1, nil
}

func optimizePlists(args []string) error {
	if len(args) != 2 || args[0] != "-D" {
		return errors.New("optimize-plists expects -D STAGING")
	}
	return filepath.WalkDir(args[1], func(path string, d os.DirEntry, walkErr error) error {
		if walkErr != nil {
			return walkErr
		}
		if d.IsDir() || d.Type()&os.ModeSymlink != 0 {
			return nil
		}
		ext := strings.ToLower(filepath.Ext(path))
		if ext != ".plist" && ext != ".strings" {
			return nil
		}
		body, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		if strings.HasPrefix(string(body), "bplist00") {
			return nil
		}
		var value any
		if _, err = plist.Unmarshal(body, &value); err != nil {
			return fmt.Errorf("convert plist %s: %w", path, err)
		}
		binary, err := plist.Marshal(value, plist.BinaryFormat)
		if err != nil {
			return err
		}
		tmp, err := os.CreateTemp(filepath.Dir(path), ".plist-*.tmp")
		if err != nil {
			return err
		}
		defer os.Remove(tmp.Name())
		if _, err = tmp.Write(binary); err != nil {
			tmp.Close()
			return err
		}
		if err = tmp.Close(); err != nil {
			return err
		}
		return os.Rename(tmp.Name(), path)
	})
}

func stagingSize(args []string) error {
	if len(args) != 1 {
		return errors.New("staging-size expects a directory")
	}
	var total int64
	err := filepath.WalkDir(args[0], func(path string, d os.DirEntry, err error) error {
		if err != nil {
			return err
		}
		rel, err := filepath.Rel(args[0], path)
		if err != nil {
			return err
		}
		if rel == "DEBIAN" && d.IsDir() {
			return filepath.SkipDir
		}
		info, err := d.Info()
		if err != nil {
			return err
		}
		if info.Mode().IsRegular() {
			total += (info.Size() + 1023) / 1024
		}
		return nil
	})
	if err == nil {
		fmt.Println(total)
	}
	return err
}
