package main

import (
	"debug/macho"
	"fmt"
	"strconv"
	"strings"
)

// Only iOS device arm64e links are constrained here. LLD remains responsible
// for full flag parsing and input ABI compatibility. The caller expands Darwin
// response files before this policy check.
func validateArm64eLink(args []string) (string, error) {
	arch, platform, minimum, output := "", "", "", "a.out"
	for i := 0; i < len(args); i++ {
		switch args[i] {
		case "-arch", "-o":
			if i+1 < len(args) {
				if args[i] == "-arch" {
					arch = args[i+1]
				} else {
					output = args[i+1]
				}
				i++
			}
		case "-iphoneos_version_min":
			if i+1 < len(args) {
				platform, minimum = "ios", args[i+1]
				i++
			}
		case "-platform_version":
			if i+3 < len(args) {
				platform, minimum = args[i+1], args[i+2]
				i += 3
			}
		}
	}
	if arch != "arm64e" {
		return "", nil
	}
	if platform == "ios" {
		major, err := strconv.Atoi(strings.Split(minimum, ".")[0])
		if err != nil || major < 14 {
			return "", fmt.Errorf("arm64e requires iOS 14.0 or later in this toolchain; set TARGET = iphone:clang:latest:14.0 (requested %q)", minimum)
		}
		return output, nil
	}
	return "", nil
}

func verifyArm64eLinkOutput(path string) error {
	f, err := macho.Open(path)
	if err != nil {
		return fmt.Errorf("inspect arm64e linker output: %w", err)
	}
	defer f.Close()
	if f.Cpu != macho.CpuArm64 || f.SubCpu != 0x80000002 {
		return fmt.Errorf("arm64e linker produced CPU %s subtype 0x%08x; expected versioned iOS arm64e ABI0 (0x80000002)", f.Cpu, f.SubCpu)
	}
	return nil
}
