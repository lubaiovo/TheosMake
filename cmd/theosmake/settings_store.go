package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"runtime"
)

type userSettings struct {
	Schema  int `json:"schema"`
	MaxJobs int `json:"maxJobs"` // Zero selects the available logical CPU count.
}

func userSettingsPath() (string, error) {
	if path, ok := os.LookupEnv("THEOSMAKE_SETTINGS"); ok {
		if !filepath.IsAbs(path) {
			return "", errors.New("THEOSMAKE_SETTINGS must be an absolute file path")
		}
		return filepath.Clean(path), nil
	}
	root, err := os.UserConfigDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(root, "TheosMake", "settings.json"), nil
}

func validateUserSettings(settings userSettings) error {
	if settings.Schema != 1 {
		return fmt.Errorf("unsupported settings schema %d", settings.Schema)
	}
	if settings.MaxJobs < 0 || settings.MaxJobs > 65536 {
		return errors.New("maxJobs must be between 0 and 65536")
	}
	return nil
}

func readUserSettings() (userSettings, error) {
	defaults := userSettings{Schema: 1}
	path, err := userSettingsPath()
	if err != nil {
		return defaults, err
	}
	file, err := os.Open(path)
	if errors.Is(err, os.ErrNotExist) {
		return defaults, nil
	}
	if err != nil {
		return defaults, err
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil {
		return defaults, err
	}
	if info.Size() > 65536 {
		return defaults, errors.New("settings file exceeds 64 KiB")
	}
	decoder := json.NewDecoder(io.LimitReader(file, 65537))
	settings, err := decodeUserSettings(decoder)
	if err != nil {
		return defaults, fmt.Errorf("read settings: %w", err)
	}
	var extra any
	if err = decoder.Decode(&extra); err != io.EOF {
		return defaults, errors.New("settings must contain one JSON object")
	}
	if err = validateUserSettings(settings); err != nil {
		return defaults, err
	}
	return settings, nil
}

func decodeUserSettings(decoder *json.Decoder) (userSettings, error) {
	var settings userSettings
	start, err := decoder.Token()
	if err != nil || start != json.Delim('{') {
		return settings, errors.New("settings must be a JSON object")
	}
	seen := map[string]bool{}
	for decoder.More() {
		token, err := decoder.Token()
		if err != nil {
			return settings, err
		}
		key, ok := token.(string)
		if !ok || seen[key] {
			return settings, errors.New("settings contains duplicate or invalid keys")
		}
		seen[key] = true
		var value *int
		if err = decoder.Decode(&value); err != nil || value == nil {
			return settings, fmt.Errorf("settings field %q must be an integer", key)
		}
		switch key {
		case "schema":
			settings.Schema = *value
		case "maxJobs":
			settings.MaxJobs = *value
		default:
			return settings, fmt.Errorf("unknown settings field %q", key)
		}
	}
	if _, err = decoder.Token(); err != nil {
		return settings, err
	}
	if !seen["schema"] || !seen["maxJobs"] {
		return settings, errors.New("settings requires schema and maxJobs")
	}
	return settings, nil
}

func saveUserSettings(settings userSettings) error {
	if err := validateUserSettings(settings); err != nil {
		return err
	}
	path, err := userSettingsPath()
	if err != nil {
		return err
	}
	data, err := json.MarshalIndent(settings, "", "  ")
	if err != nil {
		return err
	}
	if err = os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		return err
	}
	file, err := os.CreateTemp(filepath.Dir(path), ".settings-*.tmp")
	if err != nil {
		return err
	}
	defer os.Remove(file.Name())
	if _, err = file.Write(append(data, '\n')); err == nil {
		err = file.Sync()
	}
	closeErr := file.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	return os.Rename(file.Name(), path)
}

func configuredJobs(settings userSettings, available int) int {
	if available < 1 {
		available = 1
	}
	if settings.MaxJobs > 0 && settings.MaxJobs < available {
		return settings.MaxJobs
	}
	return available
}

func printConfiguredJobs() {
	settings, err := readUserSettings()
	if err != nil {
		// Never print an empty count: make would interpret a bare -j as unlimited.
		fmt.Fprintln(os.Stderr, "theosmake: invalid parallel settings; using 1 job:", err)
		fmt.Println(1)
		return
	}
	fmt.Println(configuredJobs(settings, runtime.NumCPU()))
}
