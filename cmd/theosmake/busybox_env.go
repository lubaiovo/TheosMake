package main

import "strings"

// normalizeBusyboxEnvironment preserves GNU Make's environment escaping when
// the bundled BusyBox ash starts. In the pinned FRP-6354-g5f09fb446 build,
// windows_env() treats mixed-case PATH, COMSPEC, or PROGRAMDATA as a signal to
// uppercase all imported names and turn their backslashes into slashes. That
// also corrupts MAKEFLAGS escapes such as ARCHS=arm64\ arm64e.
//
// Canonicalizing just those three names matches ash's own child environment,
// without changing user values, shell flags, or starting another process.
// Windows environment names are case insensitive; like os/exec on Windows, the
// last entry wins when duplicate names occur. Unknown surviving names keep
// their original spelling.
func normalizeBusyboxEnvironment(env []string) []string {
	if env == nil {
		return nil
	}
	result := make([]string, 0, len(env))
	seen := make(map[string]bool, len(env))
	for i := len(env) - 1; i >= 0; i-- {
		entry := env[i]
		separator := strings.IndexByte(entry, '=')
		// Windows can include per-drive current directories as =C:=value.
		// Their leading '=' belongs to the name, not the separator.
		if separator == 0 {
			if next := strings.IndexByte(entry[1:], '='); next >= 0 {
				separator = next + 1
			}
		}
		if separator <= 0 {
			// Leave malformed entries for os/exec to validate; do not invent
			// a value or merge them with unrelated environment entries.
			result = append(result, entry)
			continue
		}
		key := strings.ToUpper(entry[:separator])
		if seen[key] {
			continue
		}
		seen[key] = true
		switch key {
		case "PATH", "COMSPEC", "PROGRAMDATA":
			entry = key + entry[separator:]
		}
		result = append(result, entry)
	}
	for left, right := 0, len(result)-1; left < right; left, right = left+1, right-1 {
		result[left], result[right] = result[right], result[left]
	}
	return result
}
