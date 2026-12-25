package main

import (
	"crypto/sha256"
	"debug/pe"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"
)

func doctor(args []string) (int, error) {
	root, err := homeDir()
	if err != nil {
		return 1, err
	}
	checks := []map[string]any{}
	failures := 0
	required := []string{"libexec/gnumake.exe", "bin/sh.exe", "bin/dpkg-deb.exe", "bin/rsync.exe", "bin/fakeroot.exe", "bin/ldid.exe", "bin/zip.exe", "perl/perl/bin/perl.exe", "toolchain/windows/iphone/bin/clang.exe", "toolchain/windows/iphone/bin/ld64.lld.real.exe"}
	for _, relative := range required {
		path := filepath.Join(root, filepath.FromSlash(relative))
		item := map[string]any{"component": relative, "ok": true}
		data, err := os.ReadFile(path)
		if err != nil {
			item["ok"] = false
			item["error"] = err.Error()
			failures++
		} else {
			hash := sha256.Sum256(data)
			item["sha256"] = hex.EncodeToString(hash[:])
			file, err := pe.Open(path)
			if err != nil {
				item["ok"] = false
				item["error"] = err.Error()
				failures++
			} else {
				libraries, err := importedPELibraries(file)
				file.Close()
				if err != nil {
					item["ok"] = false
					item["error"] = err.Error()
					failures++
				}
				item["imports"] = libraries
				for _, library := range libraries {
					lower := strings.ToLower(library)
					if strings.HasPrefix(lower, "msys-") || strings.HasPrefix(lower, "cygwin") {
						item["ok"] = false
						item["error"] = "forbidden compatibility runtime: " + library
						failures++
					}
				}
			}
		}
		checks = append(checks, item)
	}
	componentChecks, componentFailures := checkTheosComponents(root)
	checks = append(checks, componentChecks...)
	failures += componentFailures
	for _, probe := range []struct {
		component string
		path      string
		args      []string
	}{
		{"GNU Make", "libexec/gnumake.exe", []string{"--version"}},
		{"Win32 recipe shell", "bin/sh.exe", []string{"-c", "set -o pipefail; [ x = x ] && printf ready"}},
		{"Logos Perl modules", "perl/perl/bin/perl.exe", []string{"-e", "use Digest::MD5; use Module::Load; use Module::Load::Conditional; print qq(ready\\n);"}},
		{"Windows Clang", "toolchain/windows/iphone/bin/clang.exe", []string{"--version"}},
		{"Native ZIP", "bin/zip.exe", []string{"-v"}},
		{"Logos script syntax", "perl/perl/bin/perl.exe", []string{"-c", filepath.Join(root, "theos", "vendor", "logos", "bin", "logos.pl")}},
		{"NIC template discovery", "shims/nic.exe", []string{"--list"}},
	} {
		cmd := exec.Command(filepath.Join(root, filepath.FromSlash(probe.path)), probe.args...)
		cmd.Env = buildEnv(root)
		out, err := cmd.CombinedOutput()
		item := map[string]any{"component": probe.component, "ok": err == nil, "output": strings.TrimSpace(string(out))}
		if err != nil {
			item["error"] = err.Error()
			failures++
		}
		checks = append(checks, item)
	}
	checks = append(checks, map[string]any{"component": "NIC scheduling compatibility", "ok": true, "policy": "Only nic.exe / theosmake nic and their descendants use one allowed logical processor; compiler parallelism is unchanged"})
	_, _, swiftErr := swiftPaths(root)
	checks = append(checks, map[string]any{"component": "Swift toolchain (optional)", "ok": true, "installed": swiftErr == nil})
	sdks, _ := filepath.Glob(filepath.Join(root, "theos", "sdks", "iPhoneOS*.sdk", "SDKSettings.plist"))
	checks = append(checks, map[string]any{"component": "iOS SDK", "ok": len(sdks) > 0, "paths": sdks})
	if len(sdks) == 0 {
		failures++
	}
	if len(args) > 0 && args[0] == "--json" {
		if err = printJSON(map[string]any{"version": version, "home": root, "effectiveTheos": forward(filepath.Join(root, "theos")), "inheritedTheos": os.Getenv("THEOS"), "checks": checks, "failures": failures}); err != nil {
			return 1, err
		}
	} else {
		fmt.Printf("Runtime: %s\nTHEOS: %s\n", root, filepath.Join(root, "theos"))
		for _, check := range checks {
			status := "OK"
			if check["ok"] == false {
				status = "FAIL"
			}
			fmt.Printf("[%s] %s\n", status, check["component"])
			if check["error"] != nil {
				fmt.Println("      ", check["error"])
			}
		}
	}
	if failures > 0 {
		return 1, nil
	}
	return 0, nil
}

func checkTheosComponents(root string) ([]map[string]any, int) {
	required := []string{
		"makefiles/common.mk", "makefiles/platform/Windows.mk", "makefiles/instance/tweak.mk", "Prefix.pch", "package.json",
		"bin/logos.pl", "bin/nic.pl", "vendor/logos/bin/logos.pl", "vendor/nic/bin/nic.pl", "vendor/nic/bin/lib/NIC/Formats/NICTar.pm",
		"vendor/include/substrate.h", "vendor/lib/CydiaSubstrate.framework/CydiaSubstrate.tbd", "vendor/lib/libsubstrate.tbd",
		"vendor/lib/iphone/rootless/CydiaSubstrate.framework/CydiaSubstrate.tbd", "vendor/lib/iphone/rootless/libsubstrate.tbd",
		"vendor/dm.pl/dm.pl", "vendor/orion/Package.swift", "vendor/orion/fishhook/fishhook.c", "vendor/swift-support/Package.swift",
	}
	checks := make([]map[string]any, 0, len(required)+1)
	failures := 0
	for _, relative := range required {
		path := filepath.Join(root, "theos", filepath.FromSlash(relative))
		info, err := os.Stat(path)
		ok := err == nil && info.Mode().IsRegular() && info.Size() > 0
		item := map[string]any{"component": "Theos: " + relative, "ok": ok}
		if !ok {
			item["error"] = "required Theos component missing or empty"
			failures++
		}
		checks = append(checks, item)
	}
	templates, _ := filepath.Glob(filepath.Join(root, "theos", "vendor", "templates", "*.nic.tar"))
	valid := 0
	for _, path := range templates {
		if info, err := os.Stat(path); err == nil && info.Mode().IsRegular() && info.Size() > 0 {
			valid++
		}
	}
	checks = append(checks, map[string]any{"component": "NIC template archives", "ok": valid > 0, "count": valid})
	if valid == 0 {
		failures++
	}
	return checks, failures
}

func importedPELibraries(file *pe.File) ([]string, error) {
	var table pe.DataDirectory
	switch h := file.OptionalHeader.(type) {
	case *pe.OptionalHeader32:
		table = h.DataDirectory[pe.IMAGE_DIRECTORY_ENTRY_IMPORT]
	case *pe.OptionalHeader64:
		table = h.DataDirectory[pe.IMAGE_DIRECTORY_ENTRY_IMPORT]
	default:
		return nil, errors.New("PE image has no optional header")
	}
	if table.VirtualAddress == 0 {
		return []string{}, nil
	}
	rvaData := func(address uint32) ([]byte, error) {
		for _, section := range file.Sections {
			if address >= section.VirtualAddress && uint64(address) < uint64(section.VirtualAddress)+uint64(section.Size) {
				data, err := section.Data()
				if err != nil {
					return nil, err
				}
				offset := address - section.VirtualAddress
				if uint64(offset) >= uint64(len(data)) {
					return nil, errors.New("invalid PE RVA")
				}
				return data[offset:], nil
			}
		}
		return nil, fmt.Errorf("unmapped PE RVA 0x%x", address)
	}
	data, err := rvaData(table.VirtualAddress)
	if err != nil {
		return nil, err
	}
	seen := map[string]bool{}
	for offset := 0; offset+20 <= len(data); offset += 20 {
		entry := data[offset : offset+20]
		nameRVA := binary.LittleEndian.Uint32(entry[12:16])
		if nameRVA == 0 {
			break
		}
		name, err := rvaData(nameRVA)
		if err != nil {
			return nil, err
		}
		end := 0
		for end < len(name) && name[end] != 0 {
			end++
		}
		if end == len(name) {
			return nil, errors.New("unterminated import library")
		}
		seen[strings.ToLower(string(name[:end]))] = true
	}
	libraries := make([]string, 0, len(seen))
	for library := range seen {
		libraries = append(libraries, library)
	}
	sort.Strings(libraries)
	return libraries, nil
}

func auditNative(args []string) (int, error) {
	root, err := homeDir()
	if err != nil {
		return 1, err
	}
	var images []map[string]any
	failures := []string{}
	err = filepath.WalkDir(root, func(path string, d os.DirEntry, walkErr error) error {
		if walkErr != nil {
			return walkErr
		}
		if d.IsDir() {
			return nil
		}
		ext := strings.ToLower(filepath.Ext(path))
		if ext != ".exe" && ext != ".dll" {
			return nil
		}
		rel, _ := filepath.Rel(root, path)
		rel = forward(rel)
		file, err := pe.Open(path)
		if err != nil {
			failures = append(failures, rel+": "+err.Error())
			return nil
		}
		imports, err := importedPELibraries(file)
		machine := file.Machine
		file.Close()
		if err != nil {
			failures = append(failures, rel+": "+err.Error())
		}
		for _, library := range imports {
			if strings.HasPrefix(library, "msys-") || strings.HasPrefix(library, "cygwin") {
				failures = append(failures, rel+" imports "+library)
			}
		}
		if strings.Contains(strings.ToLower(d.Name()), "msys-") || strings.Contains(strings.ToLower(d.Name()), "cygwin1") {
			failures = append(failures, "forbidden runtime "+rel)
		}
		images = append(images, map[string]any{"path": rel, "machine": fmt.Sprintf("0x%x", machine), "imports": imports})
		return nil
	})
	if err != nil {
		return 1, err
	}
	if len(args) > 0 && args[0] == "--json" {
		err = printJSON(map[string]any{"home": root, "imageCount": len(images), "images": images, "failures": failures, "scope": "PE normal imports of all bundled EXE/DLL files; not a dynamic execution trace"})
	} else {
		fmt.Printf("Audited %d native images; %d failures\n", len(images), len(failures))
		for _, failure := range failures {
			fmt.Println(failure)
		}
	}
	if err != nil {
		return 1, err
	}
	if len(failures) > 0 {
		return 1, nil
	}
	return 0, nil
}
