package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"regexp"
	"strings"
)

const version = "0.2.3-dev"

func main() {
	code, err := dispatch(strings.TrimSuffix(strings.ToLower(filepath.Base(os.Args[0])), ".exe"), os.Args[1:])
	if err != nil {
		fmt.Fprintln(os.Stderr, "theosmake:", err)
	}
	if err != nil && code == 0 {
		code = 1
	}
	os.Exit(code)
}

func dispatch(name string, args []string) (int, error) {
	switch name {
	case "theosmake-settings":
		return settingsGUI()
	case "make":
		return makeProject(args)
	case "nic":
		return runTheosScript("nic.pl", args)
	case "install.exec":
		return installRemoteExec(args)
	case "install.copyfile":
		return installRemoteCopy(args)
	case "rsync":
		return 0, syncFiles(args)
	case "dpkg-deb":
		return 0, buildDeb(args)
	case "ld":
		return linkDarwin(args)
	case "clang", "clang++":
		return clang(name, args)
	case "swiftc":
		return swiftCompile(args)
	case "generate-output-file-map":
		return 0, swiftOutputMap(args, os.Stdout)
	case "parse-swiftc-output":
		return parseSwiftOutput(args, os.Stdin, os.Stdout, os.Stderr)
	case "fakeroot":
		return fakeroot(args)
	}
	if len(args) == 0 {
		usage()
		return 0, nil
	}
	switch args[0] {
	case "--version", "version":
		fmt.Println("TheosMake", version)
		return 0, nil
	case "make":
		return makeProject(args[1:])
	case "doctor":
		return doctor(args[1:])
	case "nic":
		return runTheosScript("nic.pl", args[1:])
	case "logos":
		return runTheosScript("logos.pl", args[1:])
	case "exec":
		return runNativeTool(args[1:])
	case "ssh":
		return deviceSSH(args[1:])
	case "ssh-status":
		return sshStatus(args[1:])
	case "install-exec":
		return installRemoteExec(args[1:])
	case "install-copy":
		return installRemoteCopy(args[1:])
	case "audit-native":
		return auditNative(args[1:])
	case "verify-runtime":
		return verifyRuntime(args[1:])
	case "inspect-macho":
		return inspectMachO(args[1:])
	case "inspect-deb":
		return inspectDeb(args[1:])
	case "pack-deb":
		return 0, buildDeb(args[1:])
	case "sync":
		return 0, syncFiles(args[1:])
	case "target-args":
		return 0, targetArgs(args[1:])
	case "package-version":
		return 0, packageVersion(args[1:])
	case "optimize-plists":
		return 0, optimizePlists(args[1:])
	case "control-field":
		return 0, printControlField(args[1:])
	case "staging-size":
		return 0, stagingSize(args[1:])
	case "show-in-explorer":
		return showInExplorer(args[1:])
	case "jobs":
		printConfiguredJobs()
		return 0, nil
	case "compiler":
		return compilerCommand(args[1:])
	case "swift-support-check":
		return swiftSupportCheck()
	case "settings":
		return settingsGUI()
	case "help", "--help", "-h":
		usage()
		return 0, nil
	default:
		return 2, fmt.Errorf("unknown command %q; run theosmake help", args[0])
	}
}

func printJSON(value any) error {
	encoder := json.NewEncoder(os.Stdout)
	encoder.SetIndent("", "  ")
	return encoder.Encode(value)
}

func usage() {
	fmt.Println(`TheosMake ` + version + ` — Windows-hosted Theos

  make [GNU Make arguments]      build an ordinary Theos project
  theosmake doctor [--json]      check this installation
  theosmake ssh-status          check native SSH tools without connecting
  theosmake ssh [COMMAND ...]   connect using THEOS_DEVICE_IP/PORT/USER
  theosmake verify-runtime      verify the installed file manifest
  theosmake audit-native        inspect imports of bundled EXE/DLL files
  theosmake inspect-macho FILE   inspect Mach-O architecture, platform, signing
  theosmake inspect-deb FILE     validate and list a gzip-compressed Debian archive
  theosmake pack-deb -b DIR OUT  create a real Debian package
  theosmake jobs                print configured parallel job count
  theosmake show-in-explorer F  select a built package in Explorer (make show)
  theosmake compiler [NAME]     show or set standard, hikari or ollvm
  theosmake settings            open native Windows build settings
  theosmake nic [arguments]     create a project; --list lists templates
  theosmake logos [arguments]   run the bundled Logos preprocessor
  theosmake exec TOOL [args]    run a bundled native tool in the build environment

Builds run on Windows. No WSL, Linux kernel, MSYS or Cygwin runtime is used.
The included Win32 BusyBox shell interprets supported Theos shell recipes.`)
}

func homeDir() (string, error) {
	exe, err := os.Executable()
	if err != nil {
		return "", err
	}
	root := filepath.Dir(exe)
	if strings.EqualFold(filepath.Base(root), "bin") || strings.EqualFold(filepath.Base(root), "shims") {
		root = filepath.Dir(root)
	}
	if _, err = os.Stat(filepath.Join(root, "theos", "makefiles", "common.mk")); err == nil {
		return root, nil
	}
	if configured := os.Getenv("THEOSMAKE_HOME"); configured != "" {
		absolute, err := filepath.Abs(configured)
		if err != nil {
			return "", err
		}
		if _, err = os.Stat(filepath.Join(absolute, "theos", "makefiles", "common.mk")); err == nil {
			return absolute, nil
		}
	}
	return "", errors.New("runtime not found beside executable; install TheosMake or set THEOSMAKE_HOME")
}

func forward(path string) string { return filepath.ToSlash(path) }

func ensureBuildDirectories(root string) error {
	for _, name := range []string{"home", "tmp"} {
		if err := os.MkdirAll(filepath.Join(root, name), 0755); err != nil {
			return fmt.Errorf("prepare runtime %s directory: %w", name, err)
		}
	}
	return nil
}

func buildEnv(root string) []string {
	env := os.Environ()
	values := map[string]string{
		"THEOSMAKE_HOME": forward(root), "THEOS": forward(filepath.Join(root, "theos")),
		"SHELL":     forward(filepath.Join(root, "bin", "sh.exe")),
		"MAKESHELL": forward(filepath.Join(root, "bin", "sh.exe")),
		"HOME":      forward(filepath.Join(root, "home")),
		"TMPDIR":    forward(filepath.Join(root, "tmp")),
		"LC_ALL":    "C", "LC_CTYPE": "C", "LANG": "C",
		"PATH": strings.Join([]string{filepath.Join(root, "bin"), filepath.Join(root, "theos", "bin"), filepath.Join(root, "perl", "perl", "bin"), filepath.Join(root, "toolchain", "windows", "iphone", "bin"), filepath.Join(root, "openssh"), filepath.Join(os.Getenv("SystemRoot"), "System32", "OpenSSH"), filepath.Join(os.Getenv("SystemRoot"), "System32"), os.Getenv("SystemRoot"), os.Getenv("THEOSMAKE_EXTRA_PATH")}, string(os.PathListSeparator)),
	}
	var filtered []string
	for _, v := range env {
		key, _, _ := strings.Cut(v, "=")
		if _, replaced := values[strings.ToUpper(key)]; !replaced {
			filtered = append(filtered, v)
		}
	}
	for k, v := range values {
		filtered = append(filtered, k+"="+v)
	}
	return normalizeBusyboxEnvironment(filtered)
}

func run(executable string, args []string, env []string) (int, error) {
	return runWithNICAffinity(executable, args, env, false)
}

// managedJobVariable marks processes started inside a TheosMake build job.
// The outermost helper (make, nic, exec) owns a kill-on-close Windows job;
// every descendant inherits that job, so nested helpers such as the clang, ld
// and rsync shims need not create, suspend and resume their own.
const managedJobVariable = "THEOSMAKE_BUILD_JOB"

func withManagedJobMarker(env []string) []string {
	if env == nil {
		env = os.Environ()
	}
	result := make([]string, 0, len(env)+1)
	for _, entry := range env {
		if name, _, _ := strings.Cut(entry, "="); !strings.EqualFold(name, managedJobVariable) {
			result = append(result, entry)
		}
	}
	return append(result, managedJobVariable+"=1")
}

func exitStatus(err error) (int, error) {
	if err == nil {
		return 0, nil
	}
	var exit *exec.ExitError
	if errors.As(err, &exit) {
		return exit.ExitCode(), nil
	}
	return 1, err
}

func runWithNICAffinity(executable string, args []string, env []string, nicAffinity bool) (int, error) {
	cmd := exec.Command(executable, args...)
	cmd.Stdin, cmd.Stdout, cmd.Stderr = os.Stdin, os.Stdout, os.Stderr
	if env != nil {
		cmd.Env = env
	}
	// Console children receive Ctrl+C as well. Stay alive to reap them and return
	// their exit status rather than abandoning make and compiler processes.
	interrupt := make(chan os.Signal, 4)
	signal.Notify(interrupt, os.Interrupt)
	defer signal.Stop(interrupt)
	if !nicAffinity && insideManagedJob() {
		// Fast path for nested shims: the child joins the inherited job at
		// creation, and the job owner terminates the whole tree on Ctrl+C.
		if err := cmd.Start(); err != nil {
			return 1, err
		}
		done := make(chan error, 1)
		go func() { done <- cmd.Wait() }()
		select {
		case err := <-done:
			return exitStatus(err)
		case <-interrupt:
			cmd.Process.Kill()
			<-done
			return 130, nil
		}
	}
	cmd.Env = withManagedJobMarker(cmd.Env)
	job, err := newProcessJob()
	if err != nil {
		return 1, err
	}
	defer job.close()
	prepareJobProcess(cmd)
	if err = cmd.Start(); err != nil {
		return 1, err
	}
	if err = job.assign(cmd.Process.Pid); err != nil {
		cmd.Process.Kill()
		cmd.Wait()
		return 1, err
	}
	if nicAffinity {
		if err = constrainNICProcess(cmd.Process.Pid); err != nil {
			job.terminate(1)
			cmd.Wait()
			return 1, err
		}
	}
	if err = resumeJobProcess(cmd.Process.Pid); err != nil {
		job.terminate(1)
		cmd.Wait()
		return 1, err
	}
	done := make(chan error, 1)
	go func() { done <- cmd.Wait() }()
	select {
	case err = <-done:
	case <-interrupt:
		job.terminate(130)
		<-done
		return 130, nil
	}
	return exitStatus(err)
}

func makeProject(args []string) (int, error) {
	root, err := homeDir()
	if err != nil {
		return 1, err
	}
	if err = ensureBuildDirectories(root); err != nil {
		return 1, err
	}
	args, err = prepareMakePaths(args)
	if err != nil {
		return 2, err
	}
	restore := enableTerminal()
	defer restore()
	environment, err := compilerBuildEnvironment(buildEnv(root))
	if err != nil {
		return 2, err
	}
	environment = withBuildJobs(environment)
	return run(filepath.Join(root, "libexec", "gnumake.exe"), args, environment)
}

func targetArgs(args []string) error {
	if len(args) != 1 {
		return errors.New("target-args expects one colon-separated TARGET")
	}
	valid := regexp.MustCompile(`^[A-Za-z0-9_.+\-]*$`)
	for i, arg := range strings.Split(args[0], ":") {
		if !valid.MatchString(arg) {
			return fmt.Errorf("invalid TARGET field %q", arg)
		}
		if arg != "" {
			fmt.Printf("export __THEOS_TARGET_ARG_%d := %s;", i, arg)
		}
	}
	return nil
}

func fakeroot(args []string) (int, error) {
	for len(args) > 0 {
		switch args[0] {
		case "-r":
			args = args[1:]
		case "-p", "-i", "-s":
			if len(args) < 2 {
				return 2, errors.New("fakeroot option requires a path")
			}
			args = args[2:]
		case "-c":
			return 0, nil // Metadata is synthesized by the native Debian writer.
		case "--":
			args = args[1:]
			goto execute
		default:
			goto execute
		}
	}
execute:
	if len(args) == 0 {
		return 2, errors.New("fakeroot requires a command or -c")
	}
	return run(args[0], args[1:], nil)
}

func linkDarwin(args []string) (int, error) {
	var err error
	args, err = expandDarwinResponseFiles(args)
	if err != nil {
		return 1, err
	}
	arm64eOutput, err := validateArm64eLink(args)
	if err != nil {
		return 1, err
	}
	root, err := homeDir()
	if err != nil {
		return 1, err
	}
	sdkVersion := ""
	for i, arg := range args {
		if (arg == "-syslibroot" || arg == "-isysroot") && i+1 < len(args) {
			base := filepath.Base(args[i+1])
			if strings.HasPrefix(base, "iPhoneOS") && strings.HasSuffix(base, ".sdk") {
				sdkVersion = strings.TrimSuffix(strings.TrimPrefix(base, "iPhoneOS"), ".sdk")
			}
		}
	}
	converted := []string{"-flavor", "darwin"}
	if arm64eOutput != "" {
		// Wrong ABI inputs must not be silently ignored by the linker.
		converted = append(converted, "-arch_errors_fatal")
	}
	for i := 0; i < len(args); i++ {
		if args[i] == "-multiply_defined" && i+1 < len(args) && args[i+1] == "suppress" {
			i++
			continue
		}
		if args[i] == "-iphoneos_version_min" && i+1 < len(args) {
			if sdkVersion == "" {
				sdkVersion = args[i+1]
			}
			converted = append(converted, "-platform_version", "ios", args[i+1], sdkVersion)
			i++
		} else {
			converted = append(converted, args[i])
		}
	}
	linkerArgs, cleanup, err := darwinLinkerCommandArgs(converted)
	if err != nil {
		return 1, err
	}
	defer cleanup()
	code, err := run(filepath.Join(root, "toolchain", "windows", "iphone", "bin", "ld64.lld.real.exe"), linkerArgs, nil)
	if code == 0 && err == nil && arm64eOutput != "" {
		if err := verifyArm64eLinkOutput(arm64eOutput); err != nil {
			return 1, err
		}
	}
	return code, err
}
