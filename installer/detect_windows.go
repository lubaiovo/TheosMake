package main

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"time"
	"unsafe"
)

type environmentDetection struct {
	Status      string `json:"status"` // missing, ready, registration, damaged, external
	Destination string `json:"destination,omitempty"`
	Version     string `json:"version,omitempty"`
	Detail      string `json:"detail,omitempty"`
}

func userEnvironmentValue(name string) string {
	var key syscall.Handle
	subkey, _ := syscall.UTF16PtrFromString("Environment")
	if syscall.RegOpenKeyEx(syscall.HKEY_CURRENT_USER, subkey, 0, syscall.KEY_READ, &key) != nil {
		return ""
	}
	defer syscall.RegCloseKey(key)
	value, _ := syscall.UTF16PtrFromString(name)
	var typ, size uint32
	if syscall.RegQueryValueEx(key, value, nil, &typ, nil, &size) != nil || size > 65536 || size < 2 {
		return ""
	}
	if typ != syscall.REG_SZ && typ != syscall.REG_EXPAND_SZ {
		return ""
	}
	buf := make([]uint16, (size+1)/2)
	if syscall.RegQueryValueEx(key, value, nil, &typ, (*byte)(unsafe.Pointer(&buf[0])), &size) != nil {
		return ""
	}
	text := syscall.UTF16ToString(buf)
	if typ == syscall.REG_EXPAND_SZ {
		in, _ := syscall.UTF16PtrFromString(text)
		out := make([]uint16, 32768)
		n, _, _ := kernel.NewProc("ExpandEnvironmentStringsW").Call(uintptr(unsafe.Pointer(in)), uintptr(unsafe.Pointer(&out[0])), uintptr(len(out)))
		if n > 0 && n <= uintptr(len(out)) {
			text = syscall.UTF16ToString(out)
		}
	}
	return text
}

func detectionCandidates() ([]string, string) {
	// Read persisted user values first: an installer started from an old shell
	// can inherit variables pointing to a runtime which has since been removed.
	var candidates []string
	external := ""
	for _, home := range []string{userEnvironmentValue("THEOSMAKE_HOME"), os.Getenv("THEOSMAKE_HOME")} {
		if home != "" {
			candidates = append(candidates, home)
		}
	}
	for _, theos := range []string{userEnvironmentValue("THEOS"), os.Getenv("THEOS")} {
		if theos != "" {
			theos = filepath.Clean(theos)
			candidates = append(candidates, filepath.Dir(theos))
			if external == "" && regularFile(filepath.Join(theos, "makefiles", "common.mk")) {
				external = theos
			}
		}
	}
	candidates = append(candidates, defaultDestination())
	base := os.Getenv("LOCALAPPDATA")
	if base != "" {
		candidates = append(candidates, filepath.Join(base, "TheosMake"))
		others, _ := filepath.Glob(filepath.Join(base, "TheosMake-*"))
		for i := len(others) - 1; i >= 0; i-- {
			candidates = append(candidates, others[i])
		}
	}
	legacy := filepath.Join(os.Getenv("USERPROFILE"), ".theos", "theos")
	if external == "" && regularFile(filepath.Join(legacy, "makefiles", "common.mk")) {
		external = legacy
	}
	return candidates, external
}

func regularFile(path string) bool { st, e := os.Stat(path); return e == nil && st.Mode().IsRegular() }

func probeInstallation(ctx context.Context, root string) error {
	for _, name := range []string{"shims/make.exe", "shims/theosmake.exe", "shims/theosmake-settings.exe", "theos/makefiles/common.mk", "theos/vendor/logos/bin/logos.pl", "toolchain/windows/iphone/bin/clang.exe"} {
		if !regularFile(filepath.Join(root, filepath.FromSlash(name))) {
			return fmt.Errorf("缺少 %s", name)
		}
	}
	deadline, cancel := context.WithTimeout(ctx, 45*time.Second)
	defer cancel()
	c := exec.CommandContext(deadline, filepath.Join(root, "shims", "theosmake.exe"), "doctor")
	c.SysProcAttr = &syscall.SysProcAttr{HideWindow: true}
	c.Env = cleanChildEnvironment(setupEnvironment(root))
	if err := c.Run(); err != nil {
		return fmt.Errorf("环境自检未通过：%w", err)
	}
	return nil
}

func detectCandidates(ctx context.Context, candidates []string, external string, probe func(context.Context, string) error) environmentDetection {
	seen := map[string]bool{}
	var broken *environmentDetection
	for _, candidate := range candidates {
		if ctx.Err() != nil {
			return environmentDetection{Status: "damaged", Detail: "检测已取消"}
		}
		if !filepath.IsAbs(candidate) {
			continue
		}
		root := filepath.Clean(candidate)
		key := strings.ToLower(root)
		if seen[key] {
			continue
		}
		seen[key] = true
		if _, e := os.Stat(root); os.IsNotExist(e) {
			continue
		}
		markerPath := filepath.Join(root, ".theosmake-runtime.json")
		data, e := os.ReadFile(markerPath)
		if e != nil {
			continue
		} // Do not execute arbitrary tools in unrelated folders.
		result := environmentDetection{Status: "damaged", Destination: root}
		var marker struct {
			Backend string `json:"backend"`
			Version string `json:"version"`
		}
		if e = json.Unmarshal(data, &marker); e != nil || marker.Backend != "win32" || marker.Version == "" {
			result.Detail = "运行环境标记无效"
		} else if _, e = validateDestination(root); e != nil {
			result.Detail = e.Error()
		} else {
			result.Version = marker.Version
			ownerData, ownerErr := os.ReadFile(filepath.Join(root, ".theosmake-install.json"))
			var owner struct {
				Schema      int    `json:"schema"`
				Destination string `json:"destination"`
			}
			if ownerErr == nil {
				ownerErr = json.Unmarshal(ownerData, &owner)
			}
			if ownerErr != nil || owner.Schema != 1 || !strings.EqualFold(filepath.Clean(owner.Destination), root) {
				result.Detail = "缺少有效安装记录"
			} else if e = probe(ctx, root); e != nil {
				result.Detail = e.Error()
			} else {
				result.Status = "ready"
				return result
			}
		}
		if broken == nil {
			broken = &result
		}
	}
	if broken != nil {
		return *broken
	}
	if external != "" {
		return environmentDetection{Status: "external", Destination: external, Detail: "发现其他 Theos 环境，未验证 Windows 原生兼容性"}
	}
	return environmentDetection{Status: "missing"}
}

func detectEnvironment(ctx context.Context) environmentDetection {
	candidates, external := detectionCandidates()
	result := detectCandidates(ctx, candidates, external, probeInstallation)
	if result.Status == "ready" {
		root := result.Destination
		registered := strings.EqualFold(filepath.Clean(userEnvironmentValue("THEOSMAKE_HOME")), root) && strings.EqualFold(filepath.Clean(userEnvironmentValue("THEOS")), filepath.Join(root, "theos"))
		found := false
		for _, part := range strings.Split(userEnvironmentValue("Path"), ";") {
			if strings.EqualFold(strings.TrimRight(part, `\/`), filepath.Join(root, "shims")) {
				found = true
			}
		}
		if !registered || !found {
			result.Status = "registration"
			result.Detail = "环境已安装，需要配置命令行"
		}
	}
	return result
}
