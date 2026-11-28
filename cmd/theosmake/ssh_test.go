package main

import (
	"bytes"
	"errors"
	"io"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
)

func testSSHEnvironment(values map[string]string) func(string) string {
	return func(key string) string { return values[key] }
}

func TestSSHEndpointDefaultsAndIPv6(t *testing.T) {
	for _, host := range []string{"192.168.1.2", "iphone.local", "iPhone-15.local.", "localhost", "2001:db8::1", "[2001:db8::1]", "fe80::1%12"} {
		endpoint, err := readSSHEndpoint(testSSHEnvironment(map[string]string{"THEOS_DEVICE_IP": host}))
		if err != nil {
			t.Fatalf("%q: %v", host, err)
		}
		if endpoint.User != "root" || endpoint.Port != "22" || endpoint.Host != strings.Trim(host, "[]") {
			t.Fatalf("defaults for %q: %#v", host, endpoint)
		}
	}
	endpoint, err := readSSHEndpoint(testSSHEnvironment(map[string]string{"THEOS_DEVICE_IP": "127.0.0.1", "THEOS_DEVICE_USER": "mobile", "THEOS_DEVICE_PORT": "02222"}))
	if err != nil || endpoint.User != "mobile" || endpoint.Port != "2222" {
		t.Fatalf("custom endpoint: %#v %v", endpoint, err)
	}
}

func TestSSHEndpointRefusesOptionsAndShellText(t *testing.T) {
	for key, values := range map[string][]string{
		"THEOS_DEVICE_IP":   {"", "-oProxyCommand=calc", "user@iphone", "iphone:2222", "host name", "host\nother", "host;whoami", "host$(id)", "host`id`", "host'", "[example.com]", "[::1]:22", "[::1", "a..b", ".", "-host", "host-", strings.Repeat("a", 64) + ".local", "fe80::1%12;id"},
		"THEOS_DEVICE_USER": {"-oProxyCommand=calc", "root@host", "root name", "root\n", "root;id", "root'", "root:22", strings.Repeat("a", 65)},
		"THEOS_DEVICE_PORT": {"-22", "+22", "0", "65536", "22 ", "22\n", "22 -oProxyCommand=calc", "999999999999999999999999999999"},
	} {
		for _, value := range values {
			settings := map[string]string{"THEOS_DEVICE_IP": "iphone.local"}
			settings[key] = value
			if endpoint, err := readSSHEndpoint(testSSHEnvironment(settings)); err == nil {
				t.Fatalf("accepted %s=%q: %#v", key, value, endpoint)
			}
		}
	}
}

func TestSSHCommandsPreserveUserCommandAndBinaryMode(t *testing.T) {
	endpoint := sshEndpoint{Host: "iphone.local", User: "mobile", Port: "2222"}
	command := []string{`cat > /tmp/_theos_install.deb; dpkg -i /tmp/_theos_install.deb && rm /tmp/_theos_install.deb`}
	invocation, err := remoteSSHInvocation(endpoint, command, true)
	if err != nil {
		t.Fatal(err)
	}
	want := []string{"-p", "2222", "-l", "mobile", "-T", "--", "iphone.local", command[0]}
	if invocation.Tool != "ssh" || !reflect.DeepEqual(invocation.Arguments, want) {
		t.Fatalf("install command: %#v", invocation)
	}
	interactive, err := remoteSSHInvocation(endpoint, nil, false)
	if err != nil || !reflect.DeepEqual(interactive.Arguments, []string{"-p", "2222", "-l", "mobile", "--", "iphone.local"}) {
		t.Fatalf("interactive command: %#v %v", interactive, err)
	}
	if _, err := remoteSSHInvocation(endpoint, nil, true); err == nil {
		t.Fatal("empty install command accepted")
	}
	command[0] = "changed caller backing array"
	if invocation.Arguments[len(invocation.Arguments)-1] == command[0] {
		t.Fatal("SSH invocation shares mutable argument backing storage")
	}
}

func TestSSHRemotePathQuoting(t *testing.T) {
	for _, test := range []struct{ path, want string }{
		{"/tmp/file.deb", "'/tmp/file.deb'"},
		{"/var/mobile/中文 dir/it's;$(id)`x`.deb", "'/var/mobile/中文 dir/it'\\''s;$(id)`x`.deb'"},
		{"-oProxyCommand=bad", "'./-oProxyCommand=bad'"},
		{"~/.cache/file", "'~/.cache/file'"},
		{"a\\b", "'a\\b'"},
	} {
		got, err := quoteSSHRemotePath(test.path)
		if err != nil || got != test.want {
			t.Fatalf("quote %q = %q / %v, want %q", test.path, got, err, test.want)
		}
	}
	for _, path := range []string{"", "/tmp/a\x00b", "/tmp/a\nb", "/tmp/a\rb", "/tmp/a\tb", "/tmp/a\x7fb"} {
		if _, err := quoteSSHRemotePath(path); err == nil {
			t.Fatalf("accepted remote control path %q", path)
		}
	}
}

func TestSSHCopyUsesLegacyProtocolAndSafeDestination(t *testing.T) {
	local := filepath.Join(t.TempDir(), "file ' quote; 中文.deb")
	if err := os.WriteFile(local, []byte{0, 1, 255, 13, 10}, 0600); err != nil {
		t.Fatal(err)
	}
	endpoint := sshEndpoint{Host: "fe80::1%12", User: "root", Port: "22"}
	invocation, err := remoteCopyInvocation(endpoint, []string{local, "/tmp/it's app.deb"})
	if err != nil {
		t.Fatal(err)
	}
	want := []string{"-O", "-P", "22", "--", local, "root@[fe80::1%12]:'/tmp/it'\\''s app.deb'"}
	if invocation.Tool != "scp" || !reflect.DeepEqual(invocation.Arguments, want) {
		t.Fatalf("copy invocation: %#v", invocation)
	}
	for _, args := range [][]string{nil, {local}, {local, "/tmp/x", "extra"}, {filepath.Dir(local), "/tmp/x"}, {local + ".missing", "/tmp/x"}} {
		if _, err := remoteCopyInvocation(endpoint, args); err == nil {
			t.Fatalf("accepted copy arguments %q", args)
		}
	}
}

func TestSSHInstalledTransportRequiresRemoteMode(t *testing.T) {
	for _, value := range []string{"", "0", "true", "1 "} {
		t.Setenv("TARGET_INSTALL_REMOTE", value)
		if code, err := installRemoteExec([]string{"true"}); code != 2 || err == nil {
			t.Fatalf("install exec mode %q: %d %v", value, code, err)
		}
		if code, err := installRemoteCopy([]string{"missing", "/tmp/file"}); code != 2 || err == nil {
			t.Fatalf("install copy mode %q: %d %v", value, code, err)
		}
	}
}

func TestSSHNativeResolverIgnoresPATH(t *testing.T) {
	root, systemRoot, external := t.TempDir(), t.TempDir(), t.TempDir()
	write := func(path string) {
		t.Helper()
		if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte("local test marker, never executed"), 0600); err != nil {
			t.Fatal(err)
		}
	}
	write(filepath.Join(external, "ssh.exe"))
	t.Setenv("PATH", external)
	if _, err := nativeSSHToolAt(root, systemRoot, "ssh"); err == nil {
		t.Fatal("resolver selected PATH ssh")
	}
	systemSSH := filepath.Join(systemRoot, "System32", "OpenSSH", "ssh.exe")
	write(systemSSH)
	if got, err := nativeSSHToolAt(root, systemRoot, "ssh"); err != nil || got != systemSSH {
		t.Fatalf("system lookup: %q %v", got, err)
	}
	bundledSSH := filepath.Join(root, "openssh", "ssh.exe")
	write(bundledSSH)
	if got, err := nativeSSHToolAt(root, systemRoot, "SSH.EXE"); err != nil || got != bundledSSH {
		t.Fatalf("bundled lookup: %q %v", got, err)
	}
	for _, name := range []string{"../ssh", "ssh.exe/other", "C:\\ssh.exe", "cmd", "-ssh", ""} {
		if _, err := nativeSSHToolAt(root, systemRoot, name); err == nil {
			t.Fatalf("accepted executable name %q", name)
		}
	}
	if _, err := nativeSSHToolAt("relative-runtime", systemRoot, "ssh"); err == nil {
		t.Fatal("relative runtime accepted")
	}
}

func TestSSHRunnerPinsNestedTransportAndPropagatesFailures(t *testing.T) {
	root := t.TempDir()
	for _, name := range []string{"ssh", "scp"} {
		path := filepath.Join(root, "openssh", name+".exe")
		if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte("mock transport, never executed"), 0600); err != nil {
			t.Fatal(err)
		}
	}
	original := []string{"-O", "-P", "22", "--", "local", "root@iphone:'/tmp/file'"}
	for _, test := range []struct {
		code int
		err  error
	}{{0, nil}, {37, nil}, {1, errors.New("local start failure")}} {
		calls := 0
		got, err := runSSHInvocation(root, sshInvocation{Tool: "scp", Arguments: original}, func(executable string, args, env []string) (int, error) {
			calls++
			if executable != filepath.Join(root, "openssh", "scp.exe") || !reflect.DeepEqual(args, append([]string{"-S", filepath.Join(root, "openssh", "ssh.exe")}, original...)) || env != nil {
				t.Fatalf("transport runner received %q %q %q", executable, args, env)
			}
			return test.code, test.err
		})
		if calls != 1 || got != test.code || err != test.err {
			t.Fatalf("runner result changed: %d %v, calls %d", got, err, calls)
		}
	}
}

const sshLocalChildMarker = "THEOSMAKE_SSH_LOCAL_TEST_CHILD"

func TestSSHLocalBinaryStdinChild(t *testing.T) {
	if os.Getenv(sshLocalChildMarker) != "1" {
		return
	}
	if _, err := io.Copy(os.Stdout, os.Stdin); err != nil {
		os.Exit(3)
	}
	os.Exit(37)
}

func TestSSHBinaryStdinAndExitAtLocalProcessBoundary(t *testing.T) {
	// This executes only our own Go test binary. It never runs ssh/scp and
	// cannot initiate a network connection or read user authentication keys.
	executable, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	root := t.TempDir()
	mock := filepath.Join(root, "openssh", "ssh.exe")
	if err := os.MkdirAll(filepath.Dir(mock), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(mock, []byte("unused mock marker"), 0600); err != nil {
		t.Fatal(err)
	}
	var input []byte
	for repeat := 0; repeat < 64; repeat++ {
		for value := 0; value < 256; value++ {
			input = append(input, byte(value))
		}
	}
	inputPath, outputPath := filepath.Join(root, "stdin.bin"), filepath.Join(root, "stdout.bin")
	if err := os.WriteFile(inputPath, input, 0600); err != nil {
		t.Fatal(err)
	}
	in, err := os.Open(inputPath)
	if err != nil {
		t.Fatal(err)
	}
	defer in.Close()
	out, err := os.Create(outputPath)
	if err != nil {
		t.Fatal(err)
	}
	defer out.Close()
	t.Setenv(sshLocalChildMarker, "1")
	oldIn, oldOut := os.Stdin, os.Stdout
	var code int
	func() {
		os.Stdin, os.Stdout = in, out
		defer func() { os.Stdin, os.Stdout = oldIn, oldOut }()
		code, err = runSSHInvocation(root, sshInvocation{Tool: "ssh", Arguments: []string{"unused local mock"}}, func(_ string, _ []string, env []string) (int, error) {
			return run(executable, []string{"-test.run=^TestSSHLocalBinaryStdinChild$"}, env)
		})
	}()
	if err != nil || code != 37 {
		t.Fatalf("local transport exit: %d %v", code, err)
	}
	if err := out.Close(); err != nil {
		t.Fatal(err)
	}
	actual, err := os.ReadFile(outputPath)
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(input, actual) {
		t.Fatalf("binary stdin changed: input %d bytes, output %d bytes", len(input), len(actual))
	}
}
