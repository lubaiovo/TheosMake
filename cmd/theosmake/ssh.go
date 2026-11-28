package main

import (
	"errors"
	"fmt"
	"net/netip"
	"os"
	"path/filepath"
	"strconv"
	"strings"
)

type sshEndpoint struct {
	Host string
	User string
	Port string
}

type sshInvocation struct {
	Tool      string
	Arguments []string
}

func asciiSSHName(value string, hostLabel bool) bool {
	if value == "" || value[0] == '-' || (hostLabel && value[len(value)-1] == '-') {
		return false
	}
	for _, c := range value {
		if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' {
			continue
		}
		if !hostLabel && (c == '_' || c == '.') {
			continue
		}
		return false
	}
	return true
}

func readSSHEndpoint(getenv func(string) string) (sshEndpoint, error) {
	endpoint := sshEndpoint{Host: getenv("THEOS_DEVICE_IP"), User: getenv("THEOS_DEVICE_USER"), Port: getenv("THEOS_DEVICE_PORT")}
	if endpoint.Host == "" {
		return endpoint, errors.New("set THEOS_DEVICE_IP to the iPhone IP address or hostname before using SSH")
	}
	if strings.HasPrefix(endpoint.Host, "[") && strings.HasSuffix(endpoint.Host, "]") {
		unbracketed := endpoint.Host[1 : len(endpoint.Host)-1]
		address, err := netip.ParseAddr(unbracketed)
		if err != nil || !address.Is6() {
			return endpoint, errors.New("invalid bracketed IPv6 THEOS_DEVICE_IP")
		}
		endpoint.Host = unbracketed
	}
	if address, err := netip.ParseAddr(endpoint.Host); err == nil {
		// A scoped IPv6 address is useful over USB/network adapters, but its
		// zone must be safe when scp constructs the remote shell invocation.
		if zone := address.Zone(); zone != "" && (len(zone) > 64 || !asciiSSHName(zone, false)) {
			return endpoint, errors.New("invalid IPv6 zone in THEOS_DEVICE_IP")
		}
	} else {
		hostname := strings.TrimSuffix(endpoint.Host, ".")
		if hostname == "" || len(hostname) > 253 {
			return endpoint, errors.New("invalid THEOS_DEVICE_IP hostname")
		}
		for _, label := range strings.Split(hostname, ".") {
			if len(label) > 63 || !asciiSSHName(label, true) {
				return endpoint, errors.New("THEOS_DEVICE_IP must be an IP address or DNS hostname, without SSH options, a user name, or a port")
			}
		}
	}
	if endpoint.User == "" {
		endpoint.User = "root"
	}
	if len(endpoint.User) > 64 || !asciiSSHName(endpoint.User, false) {
		return endpoint, errors.New("invalid THEOS_DEVICE_USER; use a plain remote account name such as root or mobile")
	}
	if endpoint.Port == "" {
		endpoint.Port = "22"
	}
	for _, c := range endpoint.Port {
		if c < '0' || c > '9' {
			return endpoint, errors.New("THEOS_DEVICE_PORT must be an integer from 1 through 65535")
		}
	}
	port, err := strconv.Atoi(endpoint.Port)
	if err != nil || port < 1 || port > 65535 {
		return endpoint, errors.New("THEOS_DEVICE_PORT must be an integer from 1 through 65535")
	}
	endpoint.Port = strconv.Itoa(port)
	return endpoint, nil
}

func remoteSSHInvocation(endpoint sshEndpoint, args []string, install bool) (sshInvocation, error) {
	if install && len(args) == 0 {
		return sshInvocation{}, errors.New("install-exec requires a remote shell command")
	}
	arguments := []string{"-p", endpoint.Port, "-l", endpoint.User}
	if install {
		// A PTY may translate or discard bytes in a redirected Debian archive.
		// Explicitly disable it for the install transport, including when the
		// user's ssh_config otherwise requests a terminal.
		arguments = append(arguments, "-T")
	}
	arguments = append(arguments, "--", endpoint.Host)
	// Match OpenSSH's ordinary command semantics: install.exec receives a
	// complete shell command as one argument. Do not re-quote that command or
	// parse package bytes from stdin inside this process.
	arguments = append(arguments, args...)
	return sshInvocation{Tool: "ssh", Arguments: arguments}, nil
}

func quoteSSHRemotePath(path string) (string, error) {
	if path == "" {
		return "", errors.New("install-copy requires a nonempty remote destination path")
	}
	for _, c := range path {
		if c < 0x20 || c == 0x7f {
			return "", errors.New("remote destination contains a control character")
		}
	}
	if strings.HasPrefix(path, "-") {
		path = "./" + path // A quoted leading '-' is still an option to remote scp.
	}
	return "'" + strings.ReplaceAll(path, "'", "'\\''") + "'", nil
}

func remoteCopyInvocation(endpoint sshEndpoint, args []string) (sshInvocation, error) {
	if len(args) != 2 {
		return sshInvocation{}, errors.New("install-copy expects one local file and one remote destination path")
	}
	local, err := filepath.Abs(args[0])
	if err != nil {
		return sshInvocation{}, fmt.Errorf("resolve local installation file: %w", err)
	}
	info, err := os.Stat(local)
	if err != nil {
		return sshInvocation{}, fmt.Errorf("read local installation file: %w", err)
	}
	if !info.Mode().IsRegular() {
		return sshInvocation{}, errors.New("install-copy source must be a regular file")
	}
	remote, err := quoteSSHRemotePath(args[1])
	if err != nil {
		return sshInvocation{}, err
	}
	host := endpoint.Host
	if strings.Contains(host, ":") {
		host = "[" + host + "]"
	}
	return sshInvocation{Tool: "scp", Arguments: []string{"-O", "-P", endpoint.Port, "--", local, endpoint.User + "@" + host + ":" + remote}}, nil
}

// nativeSSHTool deliberately does not use PATH: a stale Git/MSYS SSH or a
// project-local ssh.exe must not become the installation transport.
func nativeSSHTool(root, name string) (string, error) {
	return nativeSSHToolAt(root, os.Getenv("SystemRoot"), name)
}

func nativeSSHToolAt(root, systemRoot, name string) (string, error) {
	name = strings.TrimSuffix(strings.ToLower(name), ".exe")
	switch name {
	case "ssh", "scp", "sftp", "ssh-keygen":
	default:
		return "", errors.New("unsupported native OpenSSH tool name")
	}
	if !filepath.IsAbs(root) {
		return "", errors.New("native OpenSSH lookup requires an absolute runtime path")
	}
	paths := []string{filepath.Join(root, "openssh", name+".exe")}
	if filepath.IsAbs(systemRoot) {
		paths = append(paths, filepath.Join(systemRoot, "System32", "OpenSSH", name+".exe"))
	}
	for _, path := range paths {
		if info, err := os.Stat(path); err == nil && info.Mode().IsRegular() {
			return path, nil
		}
	}
	return "", fmt.Errorf("native %s.exe was not found in runtime/openssh or Windows System32/OpenSSH; enable the Windows OpenSSH Client optional feature", name)
}

type sshProcessRunner func(string, []string, []string) (int, error)

func runSSHInvocation(root string, invocation sshInvocation, runner sshProcessRunner) (int, error) {
	executable, err := nativeSSHTool(root, invocation.Tool)
	if err != nil {
		return 1, err
	}
	arguments := invocation.Arguments
	if invocation.Tool == "scp" {
		ssh, err := nativeSSHTool(root, "ssh")
		if err != nil {
			return 1, err
		}
		// Legacy scp launches ssh as a subprocess. Pin that second executable
		// too, so its own PATH lookup cannot choose a different runtime.
		arguments = append([]string{"-S", ssh}, arguments...)
	}
	// run preserves stdin/stdout/stderr handles and the native exit code. In
	// particular, redirected package stdin is neither decoded nor buffered as
	// text. Keep the normal user SSH config and host-key checking behavior.
	return runner(executable, arguments, nil)
}

func deviceSSH(args []string) (int, error) {
	endpoint, err := readSSHEndpoint(os.Getenv)
	if err != nil {
		return 2, err
	}
	invocation, err := remoteSSHInvocation(endpoint, args, false)
	if err != nil {
		return 2, err
	}
	root, err := homeDir()
	if err != nil {
		return 1, err
	}
	return runSSHInvocation(root, invocation, run)
}

func installRemoteExec(args []string) (int, error) {
	if os.Getenv("TARGET_INSTALL_REMOTE") != "1" {
		return 2, errors.New("install-exec requires TARGET_INSTALL_REMOTE=1; local installation is unavailable on Windows")
	}
	endpoint, err := readSSHEndpoint(os.Getenv)
	if err != nil {
		return 2, err
	}
	invocation, err := remoteSSHInvocation(endpoint, args, true)
	if err != nil {
		return 2, err
	}
	root, err := homeDir()
	if err != nil {
		return 1, err
	}
	return runSSHInvocation(root, invocation, run)
}

func installRemoteCopy(args []string) (int, error) {
	if os.Getenv("TARGET_INSTALL_REMOTE") != "1" {
		return 2, errors.New("install-copy requires TARGET_INSTALL_REMOTE=1; local installation is unavailable on Windows")
	}
	endpoint, err := readSSHEndpoint(os.Getenv)
	if err != nil {
		return 2, err
	}
	invocation, err := remoteCopyInvocation(endpoint, args)
	if err != nil {
		return 2, err
	}
	root, err := homeDir()
	if err != nil {
		return 1, err
	}
	return runSSHInvocation(root, invocation, run)
}

// sshStatus is entirely offline: no command is launched, keys are not read or
// created, and no connection or host-key acceptance is attempted.
func sshStatus(args []string) (int, error) {
	if len(args) > 1 || (len(args) == 1 && args[0] != "--json") {
		return 2, errors.New("ssh-status accepts only the optional --json argument")
	}
	root, err := homeDir()
	if err != nil {
		return 1, err
	}
	checks := make([]map[string]any, 0, 4)
	missing := false
	for _, name := range []string{"ssh", "scp", "sftp", "ssh-keygen"} {
		path, err := nativeSSHTool(root, name)
		item := map[string]any{"tool": name, "available": err == nil, "path": path}
		if err != nil {
			item["error"] = err.Error()
			missing = true
		}
		checks = append(checks, item)
	}
	endpoint, endpointErr := readSSHEndpoint(os.Getenv)
	result := map[string]any{"networkAttempted": false, "tools": checks, "deviceConfigured": endpointErr == nil,
		"hostKeyPolicy": "unchanged OpenSSH user configuration; no keys accepted by this check"}
	if endpointErr != nil {
		result["configurationError"] = endpointErr.Error()
	} else {
		result["device"] = map[string]any{"host": endpoint.Host, "user": endpoint.User, "port": endpoint.Port}
	}
	if err := printJSON(result); err != nil {
		return 1, err
	}
	if missing {
		return 1, nil
	}
	return 0, nil
}
