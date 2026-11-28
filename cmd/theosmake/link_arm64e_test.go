package main

import "testing"

func TestArm64eDeploymentBoundary(t *testing.T) {
	for _, tc := range []struct {
		name   string
		args   []string
		output string
		fail   bool
	}{
		{"old-ios", []string{"-arch", "arm64e", "-iphoneos_version_min", "13.7", "-o", "bad"}, "", true},
		{"ios14", []string{"-arch", "arm64e", "-iphoneos_version_min", "14.0", "-o", "good"}, "good", false},
		{"ios15-platform", []string{"-platform_version", "ios", "15.0", "16.4", "-arch", "arm64e", "-o", "fat-slice"}, "fat-slice", false},
		{"ordinary-arm64", []string{"-arch", "arm64", "-iphoneos_version_min", "12.0"}, "", false},
		{"macos", []string{"-arch", "arm64e", "-platform_version", "macos", "13.0", "13.0"}, "", false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			got, err := validateArm64eLink(tc.args)
			if (err != nil) != tc.fail || got != tc.output {
				t.Fatalf("got %q / %v", got, err)
			}
		})
	}
}
