package main

import (
	"bufio"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strconv"
	"strings"
)

func swiftPaths(root string) (string, string, error) {
	base := filepath.Join(root, "toolchains", "swift")
	if configured := os.Getenv("THEOSMAKE_SWIFT_ROOT"); configured != "" {
		if !filepath.IsAbs(configured) {
			return "", "", errors.New("THEOSMAKE_SWIFT_ROOT must be an absolute path")
		}
		base = configured
	}
	executable := filepath.Join(base, "toolchain", "bin", "swiftc.exe")
	if info, err := os.Stat(executable); err != nil || !info.Mode().IsRegular() {
		return "", "", fmt.Errorf("Swift is an optional component and is not installed (%s); add it from TheosMake Manager", executable)
	}
	return executable, filepath.Join(base, "runtime", "bin"), nil
}

func swiftSupportCheck() (int, error) {
	root, err := homeDir()
	if err != nil {
		return 1, err
	}
	_, _, err = swiftPaths(root)
	return 0, err
}

func swiftCompile(args []string) (int, error) {
	root, err := homeDir()
	if err != nil {
		return 1, err
	}
	if err = ensureBuildDirectories(root); err != nil {
		return 1, err
	}
	executable, runtimeBin, err := swiftPaths(root)
	if err != nil {
		return 1, err
	}
	env := append(os.Environ(), "PATH="+strings.Join([]string{filepath.Dir(executable), runtimeBin, os.Getenv("PATH")}, string(os.PathListSeparator)))
	compiling, cache := false, false
	for _, arg := range args {
		if arg == "-c" || arg == "-emit-object" {
			compiling = true
		}
		if arg == "-module-cache-path" || strings.HasPrefix(arg, "-module-cache-path=") {
			cache = true
		}
	}
	if compiling && !cache {
		args = append(args, "-module-cache-path", filepath.Join(root, "tmp", "swift-module-cache"))
	}
	code, err := run(executable, args, normalizeBusyboxEnvironment(env))
	if code != 0 || err != nil {
		return code, err
	}
	for i, arg := range args {
		if arg != "-output-file-map" || i+1 == len(args) {
			continue
		}
		body, err := os.ReadFile(args[i+1])
		if err != nil {
			return 1, err
		}
		var mapping map[string]map[string]string
		if err = json.Unmarshal(body, &mapping); err != nil {
			return 1, err
		}
		for _, outputs := range mapping {
			if path := outputs["dependencies"]; path != "" {
				data, err := os.ReadFile(path)
				if errors.Is(err, os.ErrNotExist) {
					continue
				}
				if err != nil {
					return 1, err
				}
				if normalized := normalizeDependencyPaths(string(data)); normalized != string(data) {
					if err = os.WriteFile(path, []byte(normalized), 0644); err != nil {
						return 1, err
					}
				}
				// The stamp schedules the module compilation. Imported headers
				// must invalidate it as well as the individual object targets.
				normalized := normalizeDependencyPaths(string(data))
				mapName := filepath.Base(args[i+1])
				tag := strings.TrimSuffix(strings.TrimPrefix(mapName, "output-file-map."), ".json")
				stamp := forward(filepath.Join(filepath.Dir(args[i+1]), ".swift-stamp."+tag))
				if split := strings.Index(normalized, " : "); split >= 0 {
					normalized = normalized[:split] + " " + stamp + normalized[split:]
					if err = os.WriteFile(path, []byte(normalized), 0644); err != nil {
						return 1, err
					}
				}
			}
		}
	}
	return 0, nil
}

// Keep Theos' output-map format, including its source spelling as the JSON key.
func swiftOutputMap(args []string, out io.Writer) error {
	if len(args) < 3 {
		return errors.New("generate-output-file-map expects directory, tag and Swift files")
	}
	m := map[string]map[string]string{}
	for _, file := range args[2:] {
		base := strings.TrimRight(forward(args[0]), "/") + "/" + forward(file) + "." + args[1]
		// Keep dependency cache basenames independent of source encoding while
		// retaining the real source keys and Theos object/dependency paths.
		digest := sha256.Sum256([]byte(forward(file)))
		deps := fmt.Sprintf("%s/swiftdeps-%x.%s.swiftdeps", strings.TrimRight(forward(args[0]), "/"), digest[:16], args[1])
		m[file] = map[string]string{"object": base + ".o", "dependencies": base + ".Td", "swift-dependencies": deps}
	}
	base := strings.TrimRight(forward(args[0]), "/") + "/master." + args[1]
	m[""] = map[string]string{"dependencies": base + ".Td", "swift-dependencies": base + ".swiftdeps"}
	return json.NewEncoder(out).Encode(m)
}

type swiftMessage struct {
	Kind       string   `json:"kind"`
	Name       string   `json:"name"`
	Inputs     []string `json:"inputs"`
	Output     string   `json:"output"`
	ExitStatus int      `json:"exit-status"`
	Outputs    []struct {
		Type string `json:"type"`
		Path string `json:"path"`
	} `json:"outputs"`
}

// Swift's Windows CRT translates newlines after calculating each frame length.
// Decode that text translation before consuming the UTF-8 byte length.
type swiftTextReader struct{ reader *bufio.Reader }

func (r *swiftTextReader) Read(p []byte) (int, error) {
	for i := range p {
		b, err := r.reader.ReadByte()
		if err != nil {
			if i > 0 {
				return i, nil
			}
			return 0, err
		}
		if b == '\r' {
			if next, err := r.reader.Peek(1); err == nil && next[0] == '\n' {
				r.reader.ReadByte()
				b = '\n'
			}
		}
		p[i] = b
		if r.reader.Buffered() == 0 {
			return i + 1, nil
		}
	}
	return len(p), nil
}

// swiftc frames JSON by its UTF-8 byte length. Read exactly that many bytes so
// Windows newlines and Chinese source paths do not desynchronize the stream.
func parseSwiftOutput(args []string, input io.Reader, out, diagnostic io.Writer) (int, error) {
	if len(args) < 3 {
		return 2, errors.New("parse-swiftc-output expects color, lock path and architecture")
	}
	reader := bufio.NewReader(&swiftTextReader{reader: bufio.NewReader(input)})
	withLock, closeLock, err := swiftOutputMutex(args[1])
	if err != nil {
		return 1, err
	}
	defer closeLock()
	failed := false
	for {
		line, err := reader.ReadString('\n')
		if err == io.EOF && len(line) == 0 {
			break
		}
		if err != nil && err != io.EOF {
			return 1, err
		}
		line = strings.TrimRight(line, "\r\n")
		if line == "" {
			continue
		}
		n, parseErr := strconv.Atoi(line)
		if parseErr != nil {
			fmt.Fprintln(diagnostic, line)
			if !strings.HasPrefix(line, "warning:") && !strings.HasPrefix(line, "remark:") {
				failed = true
			}
			continue
		}
		if n < 0 || n > 32<<20 {
			return 1, fmt.Errorf("invalid Swift diagnostic frame length: %d", n)
		}
		body := make([]byte, n)
		if _, err = io.ReadFull(reader, body); err != nil {
			return 1, fmt.Errorf("truncated Swift diagnostic frame: %w", err)
		}
		var msg swiftMessage
		if err = json.Unmarshal(body, &msg); err != nil {
			return 1, fmt.Errorf("invalid Swift diagnostic frame: %w", err)
		}
		if msg.Kind == "signalled" || (msg.Kind == "finished" && msg.ExitStatus != 0) {
			failed = true
		}
		if err := withLock(func() {
			if msg.Output != "" {
				fmt.Fprint(diagnostic, msg.Output)
			}
			if msg.Kind == "began" && msg.Name == "compile" {
				if len(msg.Inputs) == 0 {
					swiftStage(out, args[0] == "1", "Compiling Swift module ("+args[2]+")")
				}
				for _, file := range msg.Inputs {
					if strings.HasSuffix(file, ".swift") {
						swiftStage(out, args[0] == "1", "Compiling "+file+" ("+args[2]+")")
					}
				}
			}
		}); err != nil {
			return 1, err
		}
	}
	if failed {
		return 1, nil
	}
	return 0, nil
}

func swiftStage(out io.Writer, color bool, message string) {
	if color {
		fmt.Fprintf(out, "\x1b[0;32m==> \x1b[1;39m%s…\x1b[0m\n", message)
	} else {
		fmt.Fprintf(out, "==> %s…\n", message)
	}
}
