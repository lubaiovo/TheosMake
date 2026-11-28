package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"time"
	"unicode"
	"unsafe"
)

type installOptions struct {
	Destination       string
	NoEnvironment     bool
	NoDesktopShortcut bool
	KeepPayload       bool
	DesktopDirectory  string
}
type installProgress struct {
	Percent int
	Phase   string
	Detail  string
	LogPath string
}

var kernel = syscall.NewLazyDLL("kernel32.dll")

func defaultDestination() string {
	base := os.Getenv("LOCALAPPDATA")
	if base == "" {
		base, _ = os.UserCacheDir()
	}
	if strings.IndexFunc(base, unicode.IsSpace) >= 0 {
		p, _ := syscall.UTF16PtrFromString(base)
		b := make([]uint16, 32768)
		n, _, _ := kernel.NewProc("GetShortPathNameW").Call(uintptr(unsafe.Pointer(p)), uintptr(unsafe.Pointer(&b[0])), uintptr(len(b)))
		if n > 0 && n < uintptr(len(b)) {
			base = syscall.UTF16ToString(b[:n])
		}
	}
	return filepath.Join(base, "TheosMake-0.1.4")
}

func validateDestination(name string) (string, error) {
	if !filepath.IsAbs(name) || filepath.VolumeName(name) == "" || strings.HasPrefix(name, `\\`) {
		return "", fmt.Errorf("请选择本地磁盘上的完整安装路径")
	}
	name = filepath.Clean(name)
	if strings.IndexFunc(name, unicode.IsSpace) >= 0 {
		return "", fmt.Errorf("Theos 安装目录暂不支持空格，请选择不含空格的目录")
	}
	vol := filepath.VolumeName(name)
	if len(vol) != 2 || vol[1] != ':' || name == vol+`\` {
		return "", fmt.Errorf("不能安装到磁盘根目录")
	}
	if _, err := safeEntryName(filepath.ToSlash(strings.TrimPrefix(name, vol+`\`))); err != nil {
		return "", err
	}
	for check := name; check != vol+`\`; check = filepath.Dir(check) {
		st, err := os.Lstat(check)
		if os.IsNotExist(err) {
			continue
		}
		if err != nil {
			return "", err
		}
		if st.Mode()&os.ModeSymlink != 0 {
			return "", fmt.Errorf("安装目录及其上级不能是链接或联接：%s", check)
		}
		p, _ := syscall.UTF16PtrFromString(check)
		attrs, err := syscall.GetFileAttributes(p)
		if err != nil {
			return "", err
		}
		if attrs&syscall.FILE_ATTRIBUTE_REPARSE_POINT != 0 {
			return "", fmt.Errorf("安装目录及其上级不能是重解析点：%s", check)
		}
		if !st.IsDir() {
			return "", fmt.Errorf("安装路径包含同名文件：%s", check)
		}
	}
	return name, nil
}

func checkSpace(path string, need uint64) error {
	p, _ := syscall.UTF16PtrFromString(filepath.VolumeName(path) + `\`)
	var available, total, free uint64
	ok, _, e := kernel.NewProc("GetDiskFreeSpaceExW").Call(uintptr(unsafe.Pointer(p)), uintptr(unsafe.Pointer(&available)), uintptr(unsafe.Pointer(&total)), uintptr(unsafe.Pointer(&free)))
	if ok == 0 {
		return fmt.Errorf("无法读取磁盘剩余空间：%v", e)
	}
	if available < need {
		return fmt.Errorf("磁盘空间不足：至少需要 %.1f GB，当前可用 %.1f GB", float64(need)/(1<<30), float64(available)/(1<<30))
	}
	return nil
}

func systemDirectory() string {
	var b [32768]uint16
	n, _, _ := kernel.NewProc("GetSystemDirectoryW").Call(uintptr(unsafe.Pointer(&b[0])), uintptr(len(b)))
	if n == 0 || n >= uintptr(len(b)) {
		return ""
	}
	return syscall.UTF16ToString(b[:n])
}

func powershell() string {
	return filepath.Join(systemDirectory(), `WindowsPowerShell\v1.0\powershell.exe`)
}

func nativeCommand(path string, args ...string) *exec.Cmd {
	c := exec.Command(path, args...)
	c.SysProcAttr = &syscall.SysProcAttr{HideWindow: true}
	c.Env = cleanChildEnvironment(os.Environ())
	return c
}

// Windows PowerShell 5.1 must not inherit PowerShell 7's module search path.
func cleanChildEnvironment(env []string) []string {
	result := make([]string, 0, len(env)+1)
	for _, value := range env {
		key, _, _ := strings.Cut(value, "=")
		if !strings.EqualFold(key, "PSModulePath") {
			result = append(result, value)
		}
	}
	return append(result, "PSModulePath="+filepath.Join(systemDirectory(), `WindowsPowerShell\v1.0\Modules`))
}

func setupEnvironment(destination string) []string {
	var env []string
	for _, v := range os.Environ() {
		key, _, _ := strings.Cut(v, "=")
		switch strings.ToUpper(key) {
		case "THEOSMAKE_HOME", "THEOS", "PATH":
			continue
		}
		env = append(env, v)
	}
	return append(env, "THEOSMAKE_HOME="+destination, "THEOS="+filepath.ToSlash(filepath.Join(destination, "theos")), "PATH="+filepath.Join(destination, "shims")+";"+os.Getenv("PATH"))
}

func runLogged(log io.Writer, path string, args []string, env []string) error {
	fmt.Fprintf(log, "\n[%s] %s %q\n", time.Now().Format(time.RFC3339), path, args)
	c := nativeCommand(path, args...)
	if env != nil {
		c.Env = cleanChildEnvironment(env)
	}
	c.Stdout = log
	c.Stderr = log
	if err := c.Run(); err != nil {
		return fmt.Errorf("%s 执行失败：%w", filepath.Base(path), err)
	}
	return nil
}

func missingVCRuntime() bool {
	for _, name := range []string{"msvcp140.dll", "vcruntime140.dll", "vcruntime140_1.dll"} {
		p, _ := syscall.UTF16PtrFromString(filepath.Join(systemDirectory(), name))
		h, _, _ := kernel.NewProc("LoadLibraryExW").Call(uintptr(unsafe.Pointer(p)), 0, 0x800)
		if h == 0 {
			return true
		}
		kernel.NewProc("FreeLibrary").Call(h)
	}
	return false
}

// ShellExecuteEx requests elevation only for the signed Microsoft dependency.
// The Theos environment itself is installed into the user's directory.
type shellExecuteInfo struct {
	Size, Mask                        uint32
	Window                            uintptr
	Verb, File, Parameters, Directory *uint16
	Show                              int32
	Instance, IDList                  uintptr
	Class                             *uint16
	ClassKey                          uintptr
	HotKey                            uint32
	Icon, Process                     uintptr
}

func installVCRuntime(exe string, log io.Writer) error {
	// The signature check is separate from the package hash: only Microsoft code
	// is ever handed to the elevated dependency-install step.
	const script = `$ErrorActionPreference='Stop'; $s=Get-AuthenticodeSignature -LiteralPath $env:THEOSMAKE_VC_INSTALLER; if($s.Status -ne 'Valid' -or $s.SignerCertificate.Subject -notmatch '(^|,\s*)CN=Microsoft Corporation(,|$)'){throw 'Invalid Microsoft redistributable signature'}; Write-Output $s.SignerCertificate.Subject`
	c := nativeCommand(powershell(), "-NoLogo", "-NoProfile", "-NonInteractive", "-Command", script)
	c.Env = cleanChildEnvironment(append(os.Environ(), "THEOSMAKE_VC_INSTALLER="+exe))
	c.Stdout = log
	c.Stderr = log
	if err := c.Run(); err != nil {
		return fmt.Errorf("微软运行库签名验证失败：%w", err)
	}
	verb, _ := syscall.UTF16PtrFromString("runas")
	file, _ := syscall.UTF16PtrFromString(exe)
	parameters, _ := syscall.UTF16PtrFromString("/install /quiet /norestart")
	info := shellExecuteInfo{Mask: 0x40 | 0x100, Verb: verb, File: file, Parameters: parameters, Show: 0}
	info.Size = uint32(unsafe.Sizeof(info))
	ok, _, e := syscall.NewLazyDLL("shell32.dll").NewProc("ShellExecuteExW").Call(uintptr(unsafe.Pointer(&info)))
	if ok == 0 {
		return fmt.Errorf("无法安装 Visual C++ 运行库（可能取消了系统权限请求）：%v", e)
	}
	if info.Process == 0 {
		return fmt.Errorf("未取得微软安装器的进程句柄")
	}
	defer syscall.CloseHandle(syscall.Handle(info.Process))
	for {
		r, _, e := kernel.NewProc("WaitForSingleObject").Call(info.Process, 1000)
		if r == 0 {
			break
		}
		if r != 258 {
			return fmt.Errorf("等待微软安装器失败：%v", e)
		}
	}
	var code uint32
	if err := syscall.GetExitCodeProcess(syscall.Handle(info.Process), &code); err != nil {
		return err
	}
	fmt.Fprintf(log, "VC redistributable exit code: %d\n", code)
	if code != 0 && code != 3010 && code != 1638 {
		return fmt.Errorf("微软运行库安装失败，错误码 %d", code)
	}
	if missingVCRuntime() {
		return fmt.Errorf("运行库仍不可用，请重启 Windows 后重试；微软安装器退出码 %d", code)
	}
	return nil
}

type payloadMetadata struct {
	Schema         int    `json:"schema"`
	RuntimeVersion string `json:"runtimeVersion"`
	ContainsSDK    bool   `json:"containsSDK"`
	SDKName        string `json:"sdkName"`
}

func install(ctx context.Context, opts installOptions, progress func(installProgress)) (err error) {
	lockName, _ := syscall.UTF16PtrFromString(`Local\TheosMake.OfflineSetup`)
	mutex, _, lockErr := kernel.NewProc("CreateMutexW").Call(0, 0, uintptr(unsafe.Pointer(lockName)))
	if mutex == 0 {
		return fmt.Errorf("创建安装锁失败：%v", lockErr)
	}
	defer syscall.CloseHandle(syscall.Handle(mutex))
	if lockErr == syscall.ERROR_ALREADY_EXISTS {
		return fmt.Errorf("另一个安装器正在工作，请等待其完成")
	}
	logDir := filepath.Join(os.Getenv("LOCALAPPDATA"), "TheosMakeSetup", "logs")
	if e := os.MkdirAll(logDir, 0700); e != nil {
		return e
	}
	log, err := os.CreateTemp(logDir, "install-"+time.Now().Format("20060102-150405")+"-*.log")
	if err != nil {
		return err
	}
	defer log.Close()
	percent := 0
	report := func(p int, phase, detail string) {
		percent = p
		if detail != "" {
			fmt.Fprintf(log, "[%d%%] %s: %s\n", p, phase, detail)
		}
		progress(installProgress{p, phase, detail, log.Name()})
	}
	defer func() {
		if err != nil {
			fmt.Fprintln(log, "ERROR:", err)
			report(percent, "安装未完成", err.Error())
		}
	}()
	dest, err := validateDestination(opts.Destination)
	if err != nil {
		return err
	}
	if st, e := os.Stat(dest); e == nil && st.IsDir() {
		// Refuse unrelated destinations before unpacking or running any code.
		if _, e = os.Stat(filepath.Join(dest, ".theosmake-install.json")); e != nil {
			return fmt.Errorf("目录已存在且不属于 TheosMake 安装器，请选择新的空目录")
		}
	}
	report(0, "校验安装包", "正在检查离线环境完整性…")
	p, err := openPackage()
	if err != nil {
		return err
	}
	defer p.file.Close()
	if err = p.verify(ctx, func(n int) { report(n, "校验安装包", "") }); err != nil {
		return err
	}
	if err = checkSpace(dest, p.total*2+(256<<20)); err != nil {
		return err
	}
	parent := filepath.Dir(dest)
	if err = os.MkdirAll(parent, 0700); err != nil {
		return err
	}
	work, err := os.MkdirTemp(parent, ".theosmake-setup-")
	if err != nil {
		return err
	}
	fmt.Fprintln(log, "Payload workspace:", work)
	defer func() {
		if opts.KeepPayload {
			fmt.Fprintln(log, "Payload retained:", work)
			return
		}
		// Only delete this invocation's freshly created, direct child directory.
		if filepath.Dir(work) == parent && strings.HasPrefix(filepath.Base(work), ".theosmake-setup-") {
			if e := os.RemoveAll(work); e != nil {
				fmt.Fprintln(log, "Temporary cleanup warning:", e)
			}
		}
	}()
	if err = p.extract(ctx, work, func(n int, _ string) { report(n, "释放离线环境", "") }); err != nil {
		return err
	}
	data, err := os.ReadFile(filepath.Join(work, "metadata.json"))
	if err != nil {
		return err
	}
	var meta payloadMetadata
	if err = json.Unmarshal(data, &meta); err != nil {
		return err
	}
	if meta.Schema != 1 || meta.RuntimeVersion != "0.1.4-dev" || !meta.ContainsSDK {
		return fmt.Errorf("此安装包未包含预期的完整 0.1.4 开发环境及 SDK")
	}
	report(65, "检查系统", meta.SDKName+" · 检查原生工具依赖")
	if !opts.NoEnvironment {
		// Windows searches machine PATH before user PATH. Detect an existing
		// system-wide make before committing; a user-only install cannot safely
		// reorder somebody else's machine configuration.
		const pathCheck = `$ErrorActionPreference='Stop'; $env:PATH=[Environment]::ExpandEnvironmentVariables([Environment]::GetEnvironmentVariable('Path','Machine')); $c=Get-Command make -CommandType Application -ErrorAction SilentlyContinue; if($c -and $c.Source -ine (Join-Path $env:THEOSMAKE_EXPECTED_DEST 'shims/make.exe')){throw ('Another make is in system PATH: '+$c.Source+'. Remove the conflicting system PATH entry before installing.')}`
		if e := runLogged(log, powershell(), []string{"-NoLogo", "-NoProfile", "-NonInteractive", "-Command", pathCheck}, append(os.Environ(), "THEOSMAKE_EXPECTED_DEST="+dest)); e != nil {
			return fmt.Errorf("系统 PATH 中已有其他 make；请查看日志，移除冲突项后重试")
		}
	}
	if err = ctx.Err(); err != nil {
		return err
	}
	// No cancellation beyond this boundary: let Install.ps1 finish its commit
	// or rollback rather than killing it midway through environment updates.
	report(70, "准备安装", "即将部署环境；此阶段请等待安装或回滚完成。")
	if missingVCRuntime() {
		report(70, "安装微软运行库", "请允许可能出现的 Windows 权限请求。")
		if err = installVCRuntime(filepath.Join(work, "prerequisites", "vc_redist.x64.exe"), log); err != nil {
			return err
		}
	}
	// Use a wrapper because powershell -File's default error semantics can hide
	// failures in a nested script. An explicit exit 1 makes every error visible.
	wrapper := filepath.Join(work, "Run-Install.ps1")
	const ps = `param([string]$Destination,[switch]$NoEnvironment,[switch]$NoDesktopShortcut,[string]$DesktopDirectory)
$ErrorActionPreference='Stop'
$OutputEncoding=[Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)
try {
    $argsMap=@{RuntimeSource=(Join-Path $PSScriptRoot 'runtime');Destination=$Destination}
    if($NoEnvironment){$argsMap.NoEnvironment=$true}
    if($NoDesktopShortcut){$argsMap.NoDesktopShortcut=$true}
    if($DesktopDirectory){$argsMap.DesktopDirectory=$DesktopDirectory}
    & (Join-Path $PSScriptRoot 'Install.ps1') @argsMap
    if(-not $?){throw 'TheosMake installation failed'}
    exit 0
} catch { [Console]::Error.WriteLine($_.Exception.ToString()); exit 1 }
`
	if err = os.WriteFile(wrapper, []byte(ps), 0600); err != nil {
		return err
	}
	args := []string{"-NoLogo", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", wrapper, "-Destination", dest}
	if opts.NoEnvironment {
		args = append(args, "-NoEnvironment")
	}
	if opts.NoDesktopShortcut {
		args = append(args, "-NoDesktopShortcut")
	}
	if opts.DesktopDirectory != "" {
		args = append(args, "-DesktopDirectory", opts.DesktopDirectory)
	}
	report(76, "部署 TheosMake", "复制工具链、SDK，验证文件并配置命令行…")
	if err = runLogged(log, powershell(), args, nil); err != nil {
		return err
	}
	report(94, "安装后检查", "检查 Theos、编译器、arm64e 链接器与 SDK…")
	stateData, err := os.ReadFile(filepath.Join(dest, ".theosmake-install.json"))
	if err != nil {
		return err
	}
	var state struct {
		Schema             int    `json:"schema"`
		Destination        string `json:"destination"`
		EnvironmentManaged bool   `json:"environmentManaged"`
		DesktopShortcut    string `json:"desktopShortcut"`
	}
	if err = json.Unmarshal(stateData, &state); err != nil {
		return err
	}
	if state.Schema != 1 || !strings.EqualFold(filepath.Clean(state.Destination), dest) {
		return fmt.Errorf("安装记录与目标目录不匹配")
	}
	if err = runLogged(log, filepath.Join(dest, "shims", "theosmake.exe"), []string{"doctor"}, setupEnvironment(dest)); err != nil {
		return err
	}
	if !opts.NoEnvironment {
		// Detect an already-installed runtime whose registration was removed.
		check := `$ErrorActionPreference='Stop'; if([Environment]::GetEnvironmentVariable('THEOSMAKE_HOME','User') -ine $env:THEOSMAKE_EXPECTED_DEST){throw 'User THEOSMAKE_HOME does not point to this installation'}; if([Environment]::GetEnvironmentVariable('THEOS','User').Replace('\','/').TrimEnd('/') -ine ($env:THEOSMAKE_EXPECTED_DEST.Replace('\','/')+'/theos')){throw 'User THEOS is not configured'}; $shim=Join-Path $env:THEOSMAKE_EXPECTED_DEST 'shims'; if(-not (@([Environment]::GetEnvironmentVariable('Path','User') -split ';' | Where-Object {$_.TrimEnd('\') -ieq $shim}).Count)){throw 'User PATH is not configured'}`
		if err = runLogged(log, powershell(), []string{"-NoProfile", "-NonInteractive", "-Command", check}, append(os.Environ(), "THEOSMAKE_EXPECTED_DEST="+dest)); err != nil {
			return err
		}
	}
	if !opts.NoDesktopShortcut {
		if state.DesktopShortcut == "" {
			return fmt.Errorf("缺少桌面设置入口记录")
		}
		if _, err = os.Stat(state.DesktopShortcut); err != nil {
			return fmt.Errorf("桌面设置入口不可用：%w", err)
		}
	}
	report(100, "安装完成", "新开 CMD / PowerShell，进入项目后运行 make。")
	return nil
}

func installationErrorText(err error) string {
	if errors.Is(err, context.Canceled) {
		return "已取消，临时文件已清理。"
	}
	return err.Error()
}
