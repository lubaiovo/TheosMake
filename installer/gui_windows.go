//go:build windows

package main

import (
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"syscall"
	"unsafe"
)

// A deliberately small Win32 front end: the operating system supplies the
// windowing, text rendering, keyboard navigation and edit controls. No browser
// engine or managed GUI runtime is loaded by this application.
var uiUser = syscall.NewLazyDLL("user32.dll")
var uiGDI = syscall.NewLazyDLL("gdi32.dll")
var uiKernel = syscall.NewLazyDLL("kernel32.dll")
var uiSend = uiUser.NewProc("SendMessageW")

const (
	uiWidth      = 620
	uiHeight     = 390
	uiStyle      = 0x02ca0000 // caption, system menu, minimize, clip child controls
	uiExStyle    = 0x00050000 // application, dialog navigation
	uiInstallID  = 100
	uiCancelID   = 101
	uiSettingsID = 102
	uiTerminalID = 103
	uiLogID      = 104
	uiPathID     = 105
)

type uiPoint struct{ X, Y int32 }
type uiRect struct{ Left, Top, Right, Bottom int32 }
type uiClass struct {
	Size, Style                        uint32
	Procedure                          uintptr
	ClassExtra, WindowExtra            int32
	Instance, Icon, Cursor, Background uintptr
	MenuName, ClassName                *uint16
	SmallIcon                          uintptr
}
type uiMessage struct {
	Window         uintptr
	Message        uint32
	WParam, LParam uintptr
	Time           uint32
	Point          uiPoint
	Private        uint32
}
type uiPaint struct {
	DC          uintptr
	Erase       int32
	Rect        uiRect
	Restore     int32
	Incremental int32
	Reserved    [32]byte
}
type uiDrawItem struct {
	ControlType, ControlID, ItemID, Action, State uint32
	Window, DC                                    uintptr
	Rect                                          uiRect
	ItemData                                      uintptr
}
type uiMonitor struct {
	Size          uint32
	Monitor, Work uiRect
	Flags         uint32
}
type uiControl struct {
	Window                 uintptr
	X, Y, Width, Height    int32
	Font                   int
	Foreground, Background uint32
}
type uiResult struct{ Err error }
type uiState struct {
	window, instance                  uintptr
	path, phase, detail, main, cancel uintptr
	settings, terminal, openLog       uintptr
	controls                          []uiControl
	fonts                             [6]uintptr
	brushes                           map[uint32]uintptr
	dpi                               int
	highContrast                      bool
	busy, done, destroyed, cancelling bool
	percent                           int
	destination, logPath              string
	updates                           chan installProgress
	results                           chan uiResult
	cancelInstall                     context.CancelFunc
	failed                            bool
	checking                          bool
	detection                         environmentDetection
	detections                        chan environmentDetection
	cancelDetection                   context.CancelFunc
}

func uiUTF16(text string) []uint16 {
	value, _ := syscall.UTF16FromString(strings.ReplaceAll(text, "\x00", "\ufffd"))
	return value
}
func uiSetText(window uintptr, text string) {
	value := uiUTF16(text)
	uiUser.NewProc("SetWindowTextW").Call(window, uintptr(unsafe.Pointer(&value[0])))
	runtime.KeepAlive(value)
}
func uiGetText(window uintptr) string {
	n, _, _ := uiUser.NewProc("GetWindowTextLengthW").Call(window)
	if n > 32768 {
		n = 32768
	}
	value := make([]uint16, int(n)+1)
	uiUser.NewProc("GetWindowTextW").Call(window, uintptr(unsafe.Pointer(&value[0])), uintptr(len(value)))
	return syscall.UTF16ToString(value)
}
func uiBox(window uintptr, title, text string) {
	t, v := uiUTF16(title), uiUTF16(text)
	uiUser.NewProc("MessageBoxW").Call(window, uintptr(unsafe.Pointer(&v[0])), uintptr(unsafe.Pointer(&t[0])), 0x10)
	runtime.KeepAlive(t)
	runtime.KeepAlive(v)
}
func (s *uiState) scale(value int32) int32 { return int32((int64(value)*int64(s.dpi) + 48) / 96) }
func (s *uiState) rect(x, y, width, height int32) uiRect {
	return uiRect{s.scale(x), s.scale(y), s.scale(x + width), s.scale(y + height)}
}
func uiSystemColor(index uintptr) uint32 {
	value, _, _ := uiUser.NewProc("GetSysColor").Call(index)
	return uint32(value)
}
func (s *uiState) palette(value uint32) uint32 {
	if !s.highContrast {
		return value
	}
	switch value {
	case 0x00ffffff, 0x00faf9f8, 0x00eeeae6, 0x00f4f2f0:
		return uiSystemColor(5)
	case 0x00d65345, 0x00bb4135, 0x00271d17:
		return uiSystemColor(13)
	case 0x00ffffff - 1:
		return uiSystemColor(14)
	default:
		return uiSystemColor(8)
	}
}
func (s *uiState) foreground(value uint32) uint32 {
	if !s.highContrast {
		return value
	}
	if value == 0x00fffffe {
		return uiSystemColor(14)
	}
	return uiSystemColor(8)
}
func (s *uiState) brush(color uint32) uintptr {
	color = s.palette(color)
	if brush, ok := s.brushes[color]; ok {
		return brush
	}
	brush, _, _ := uiGDI.NewProc("CreateSolidBrush").Call(uintptr(color))
	s.brushes[color] = brush
	return brush
}
func (s *uiState) fill(dc uintptr, rect uiRect, color uint32) {
	uiUser.NewProc("FillRect").Call(dc, uintptr(unsafe.Pointer(&rect)), s.brush(color))
}
func (s *uiState) rounded(dc uintptr, rect uiRect, radius int32, color uint32) {
	oldBrush, _, _ := uiGDI.NewProc("SelectObject").Call(dc, s.brush(color))
	nullPen, _, _ := uiGDI.NewProc("GetStockObject").Call(8)
	oldPen, _, _ := uiGDI.NewProc("SelectObject").Call(dc, nullPen)
	uiGDI.NewProc("RoundRect").Call(dc, uintptr(rect.Left), uintptr(rect.Top), uintptr(rect.Right), uintptr(rect.Bottom), uintptr(s.scale(radius)), uintptr(s.scale(radius)))
	uiGDI.NewProc("SelectObject").Call(dc, oldPen)
	uiGDI.NewProc("SelectObject").Call(dc, oldBrush)
}
func (s *uiState) drawText(dc uintptr, text string, rect uiRect, font int, color uint32, flags uintptr) {
	v := uiUTF16(text)
	oldFont, _, _ := uiGDI.NewProc("SelectObject").Call(dc, s.fonts[font])
	uiGDI.NewProc("SetBkMode").Call(dc, 1)
	uiGDI.NewProc("SetTextColor").Call(dc, uintptr(s.foreground(color)))
	uiUser.NewProc("DrawTextW").Call(dc, uintptr(unsafe.Pointer(&v[0])), uintptr(len(v)-1), uintptr(unsafe.Pointer(&rect)), flags|0x800) // no mnemonic prefixes
	uiGDI.NewProc("SelectObject").Call(dc, oldFont)
	runtime.KeepAlive(v)
}

func (s *uiState) add(class, text string, style, exStyle uintptr, id int, x, y, width, height int32, font int, fg, bg uint32) (uintptr, error) {
	c, t := uiUTF16(class), uiUTF16(text)
	h, _, err := uiUser.NewProc("CreateWindowExW").Call(exStyle, uintptr(unsafe.Pointer(&c[0])), uintptr(unsafe.Pointer(&t[0])), style|0x50000000,
		uintptr(s.scale(x)), uintptr(s.scale(y)), uintptr(s.scale(width)), uintptr(s.scale(height)), s.window, uintptr(id), s.instance, 0)
	runtime.KeepAlive(c)
	runtime.KeepAlive(t)
	if h == 0 {
		return 0, fmt.Errorf("创建界面控件失败：%w", err)
	}
	s.controls = append(s.controls, uiControl{h, x, y, width, height, font, fg, bg})
	return h, nil
}
func (s *uiState) makeFonts() error {
	var next [6]uintptr
	sizes := [6]int32{13, 15, 18, 24, 28, 18}
	weights := [6]uintptr{400, 400, 600, 600, 600, 400}
	for i, size := range sizes {
		face := "Microsoft YaHei UI"
		if i == 5 {
			face = "Consolas"
		}
		name := uiUTF16(face)
		h, _, err := uiGDI.NewProc("CreateFontW").Call(uintptr(-s.scale(size)), 0, 0, 0, weights[i], 0, 0, 0, 1, 0, 0, 5, 0, uintptr(unsafe.Pointer(&name[0])))
		runtime.KeepAlive(name)
		if h == 0 {
			for _, font := range next {
				if font != 0 {
					uiGDI.NewProc("DeleteObject").Call(font)
				}
			}
			return fmt.Errorf("创建界面字体失败：%w", err)
		}
		next[i] = h
	}
	old := s.fonts
	s.fonts = next
	for _, c := range s.controls {
		uiSend.Call(c.Window, 0x30, s.fonts[c.Font], 1)
	}
	for _, font := range old {
		if font != 0 {
			uiGDI.NewProc("DeleteObject").Call(font)
		}
	}
	return nil
}

func (s *uiState) createControls() error {
	const ink = 0x00332a23
	const gray = 0x008b8178
	const white = 0x00ffffff
	var err error
	add := func(class, title string, style, ex uintptr, id int, x, y, width, height int32, font int, fg, bg uint32) uintptr {
		if err != nil {
			return 0
		}
		var h uintptr
		h, err = s.add(class, title, style, ex, id, x, y, width, height, font, fg, bg)
		return h
	}
	label := func(title string, x, y, width, height int32, font int, fg uint32) uintptr {
		return add("STATIC", title, 0x80, 0, 0, x, y, width, height, font, fg, white)
	}
	label("TheosMake", 96, 38, 370, 34, 3, ink)
	label("Windows 原生 iOS 开发环境", 96, 80, 430, 22, 0, gray)
	label("0.1.4", 534, 47, 60, 22, 0, gray)
	label("安装位置", 40, 146, 540, 23, 0, gray)
	// A borderless system EDIT preserves selection, clipboard, IME, screen
	// reader and keyboard behavior; the parent draws its quiet 1px outline.
	s.path = add("EDIT", defaultDestination(), 0x10000|0x80, 0, uiPathID, 53, 190, 514, 24, 1, ink, 0x00faf9f8)
	uiSend.Call(s.path, 0xc5, 240, 0)
	s.phase = label("准备安装", 40, 250, 440, 23, 0, gray)
	s.detail = label("", 40, 276, 540, 23, 0, 0x005048bd)
	s.openLog = add("BUTTON", "查看日志", 0x10000|0x0b, 0, uiLogID, 500, 243, 80, 32, 0, gray, white)
	s.settings = add("BUTTON", "编译设置", 0x10000|0x0b, 0, uiSettingsID, 40, 319, 106, 42, 1, ink, white)
	s.terminal = add("BUTTON", "打开终端", 0x10000|0x0b, 0, uiTerminalID, 164, 319, 106, 42, 1, ink, white)
	s.cancel = add("BUTTON", "取消", 0x10000|0x0b, 0, uiCancelID, 506, 319, 74, 42, 1, gray, white)
	s.main = add("BUTTON", "安装环境", 0x10000|0x20000|0x0b, 0, uiInstallID, 40, 318, 540, 44, 1, white, 0x00d65345)
	if err != nil {
		return err
	}
	s.syncActions()
	return s.makeFonts()
}

func (s *uiState) show(window uintptr, visible bool) {
	command := uintptr(0)
	if visible {
		command = 5
	}
	uiUser.NewProc("ShowWindow").Call(window, command)
}
func (s *uiState) position(window uintptr, x, y, width, height int32) {
	for i := range s.controls {
		if s.controls[i].Window == window {
			s.controls[i].X, s.controls[i].Y = x, y
			s.controls[i].Width, s.controls[i].Height = width, height
			break
		}
	}
	uiUser.NewProc("MoveWindow").Call(window, uintptr(s.scale(x)), uintptr(s.scale(y)), uintptr(s.scale(width)), uintptr(s.scale(height)), 1)
}
func (s *uiState) syncActions() {
	s.show(s.cancel, s.busy && !s.checking)
	s.show(s.settings, s.done)
	s.show(s.terminal, s.done)
	s.show(s.detail, s.failed && !s.busy)
	s.show(s.openLog, s.logPath != "" && !s.done)
	if s.done {
		s.position(s.main, 440, 318, 140, 44)
	} else if s.busy && !s.checking {
		s.position(s.main, 40, 318, 450, 44)
	} else {
		s.position(s.main, 40, 318, 540, 44)
	}
	enabled := uintptr(0)
	if s.busy && !s.cancelling && s.percent < 70 {
		enabled = 1
	}
	uiUser.NewProc("EnableWindow").Call(s.cancel, enabled)
}
func (s *uiState) paint() {
	var ps uiPaint
	dc, _, _ := uiUser.NewProc("BeginPaint").Call(s.window, uintptr(unsafe.Pointer(&ps)))
	defer uiUser.NewProc("EndPaint").Call(s.window, uintptr(unsafe.Pointer(&ps)))
	s.fill(dc, s.rect(0, 0, uiWidth, uiHeight), 0x00ffffff)
	s.rounded(dc, s.rect(40, 40, 42, 42), 12, 0x00271d17)
	s.drawText(dc, ">_", s.rect(43, 42, 37, 35), 5, 0x00fffffe, 0x1|0x4|0x20)
	s.rounded(dc, s.rect(40, 178, 540, 46), 12, 0x00eeeae6)
	s.rounded(dc, s.rect(41, 179, 538, 44), 10, 0x00faf9f8)
	if (s.busy || s.done) && !s.failed {
		s.rounded(dc, s.rect(40, 284, 540, 4), 4, 0x00eeeae6)
		if s.percent > 0 {
			width := int32(540 * s.percent / 100)
			if width < 4 {
				width = 4
			}
			s.rounded(dc, s.rect(40, 284, width, 4), 4, 0x00d65345)
		}
	}
}

func (s *uiState) drawButton(lParam uintptr) {
	var item uiDrawItem
	uiKernel.NewProc("RtlMoveMemory").Call(uintptr(unsafe.Pointer(&item)), lParam, unsafe.Sizeof(item))
	bg, fg := uint32(0x00ffffff), uint32(0x007e7065)
	if item.ControlID == uiInstallID {
		bg, fg = 0x00d65345, 0x00fffffe
	}
	if item.State&0x4 != 0 {
		if item.ControlID == uiInstallID {
			bg, fg = 0x00edcec9, 0x00fffffe
		} else {
			fg = 0x00b0a69e
		}
	}
	if item.State&0x1 != 0 && item.State&0x4 == 0 {
		if item.ControlID == uiInstallID {
			bg = 0x00bb4135
		} else {
			bg = 0x00f4f2f0
		}
	}
	s.fill(item.DC, item.Rect, 0x00ffffff)
	r := item.Rect
	r.Left++
	r.Top++
	r.Right--
	r.Bottom--
	if item.ControlID == uiInstallID || item.State&0x1 != 0 {
		s.rounded(item.DC, r, 12, bg)
	}
	font := 1
	if item.ControlID == uiLogID {
		font = 0
	}
	s.drawText(item.DC, uiGetText(item.Window), r, font, fg, 0x1|0x4|0x20)
	if item.State&0x10 != 0 && item.State&0x100 == 0 {
		focus := r
		focus.Left += s.scale(5)
		focus.Top += s.scale(5)
		focus.Right -= s.scale(5)
		focus.Bottom -= s.scale(5)
		uiUser.NewProc("DrawFocusRect").Call(item.DC, uintptr(unsafe.Pointer(&focus)))
	}
}
func (s *uiState) invalidate() { uiUser.NewProc("InvalidateRect").Call(s.window, 0, 0) }
func (s *uiState) update(p installProgress) {
	if p.Percent >= 0 && p.Percent <= 100 {
		s.percent = p.Percent
	}
	if p.Phase != "" && !s.cancelling {
		uiSetText(s.phase, p.Phase)
	}
	if p.LogPath != "" {
		s.logPath = p.LogPath
	}
	// Process output and diagnostic details belong in the log, never the main
	// installation surface. A single phase label is sufficient while working.
	s.syncActions()
	s.invalidate()
}
func uiShortError(err error) string {
	text := strings.Join(strings.Fields(err.Error()), " ")
	chars := []rune(text)
	if len(chars) > 40 {
		text = string(chars[:39]) + "…"
	}
	return text
}
func (s *uiState) finish(err error) {
	s.busy = false
	s.cancelInstall = nil
	uiUser.NewProc("EnableWindow").Call(s.main, 1)
	uiUser.NewProc("EnableWindow").Call(s.path, 1)
	if err != nil {
		s.failed = true
		uiSetText(s.phase, "安装失败")
		uiSetText(s.detail, uiShortError(err))
		if errors.Is(err, context.Canceled) {
			uiSetText(s.phase, "已取消")
			uiSetText(s.detail, "")
		}
		uiSetText(s.main, "重试")
	} else {
		s.done, s.percent = true, 100
		uiSetText(s.phase, "安装完成")
		uiSetText(s.detail, "")
		uiSetText(s.main, "完成")
		uiUser.NewProc("EnableWindow").Call(s.path, 0)
	}
	s.syncActions()
	uiUser.NewProc("SetFocus").Call(s.main)
	s.invalidate()
}
func (s *uiState) start() {
	if s.done {
		uiUser.NewProc("DestroyWindow").Call(s.window)
		return
	}
	if s.busy {
		return
	}
	if (s.detection.Status == "damaged" || s.detection.Status == "external") && strings.EqualFold(filepath.Clean(uiGetText(s.path)), filepath.Clean(s.detection.Destination)) {
		s.beginDetection()
		return
	}
	s.destination = strings.TrimSpace(uiGetText(s.path))
	s.busy, s.cancelling, s.failed, s.percent = true, false, false, 0
	uiUser.NewProc("EnableWindow").Call(s.path, 0)
	uiUser.NewProc("EnableWindow").Call(s.main, 0)
	uiSetText(s.phase, "准备安装")
	uiSetText(s.detail, "")
	uiSetText(s.main, "正在安装…")
	s.syncActions()
	s.invalidate()
	ctx, cancel := context.WithCancel(context.Background())
	s.cancelInstall = cancel
	options := installOptions{Destination: s.destination, NoDesktopShortcut: true}
	go func() {
		err := install(ctx, options, func(progress installProgress) { s.updates <- progress })
		s.results <- uiResult{err}
	}()
}

func (s *uiState) beginDetection() {
	s.checking, s.busy, s.failed = true, true, false
	s.done = false
	s.percent = 0
	uiSetText(s.phase, "正在检测环境…")
	uiSetText(s.detail, "")
	uiSetText(s.main, "正在检测…")
	uiUser.NewProc("EnableWindow").Call(s.main, 0)
	uiUser.NewProc("EnableWindow").Call(s.path, 0)
	s.syncActions()
	s.invalidate()
	ctx, cancel := context.WithCancel(context.Background())
	s.cancelDetection = cancel
	go func() { s.detections <- detectEnvironment(ctx) }()
}

func (s *uiState) finishDetection(result environmentDetection) {
	s.checking, s.busy = false, false
	if s.cancelDetection != nil {
		s.cancelDetection()
		s.cancelDetection = nil
	}
	s.detection = result
	uiUser.NewProc("EnableWindow").Call(s.main, 1)
	uiUser.NewProc("EnableWindow").Call(s.path, 1)
	if result.Destination != "" {
		s.destination = result.Destination
		uiSetText(s.path, result.Destination)
	}
	switch result.Status {
	case "ready":
		s.done = true
		uiSetText(s.phase, "已安装 · 环境正常")
		uiSetText(s.main, "关闭")
		uiUser.NewProc("EnableWindow").Call(s.path, 0)
	case "registration":
		uiSetText(s.phase, "已安装 · 需要配置命令行")
		uiSetText(s.main, "配置环境")
	case "damaged", "external":
		s.failed = true
		uiSetText(s.phase, "环境需要检查")
		uiSetText(s.detail, uiShortError(fmt.Errorf("%s", result.Detail)))
		uiSetText(s.main, "重新检测")
	default:
		uiSetText(s.path, defaultDestination())
		uiSetText(s.phase, "尚未安装")
		uiSetText(s.main, "安装环境")
	}
	s.syncActions()
	uiUser.NewProc("SetFocus").Call(s.main)
	s.invalidate()
}
func uiReplaceEnv(env []string, key, value string) []string {
	result := make([]string, 0, len(env)+1)
	for _, entry := range env {
		name, _, found := strings.Cut(entry, "=")
		if !found || !strings.EqualFold(name, key) {
			result = append(result, entry)
		}
	}
	return append(result, key+"="+value)
}
func (s *uiState) openTool(terminal bool) {
	var command *exec.Cmd
	if terminal {
		command = exec.Command(filepath.Join(os.Getenv("SystemRoot"), "System32", "cmd.exe"), "/d", "/k")
		command.SysProcAttr = &syscall.SysProcAttr{CreationFlags: 0x10}
	} else {
		command = exec.Command(filepath.Join(s.destination, "shims", "theosmake-settings.exe"))
		command.SysProcAttr = &syscall.SysProcAttr{HideWindow: true}
	}
	command.Dir = s.destination
	env := uiReplaceEnv(os.Environ(), "THEOSMAKE_HOME", s.destination)
	env = uiReplaceEnv(env, "THEOS", filepath.ToSlash(filepath.Join(s.destination, "theos")))
	env = uiReplaceEnv(env, "PATH", filepath.Join(s.destination, "shims")+";"+os.Getenv("PATH"))
	command.Env = env
	if err := command.Start(); err != nil {
		uiBox(s.window, "打开失败", err.Error())
		return
	}
	go command.Wait()
}
func (s *uiState) openFullLog() {
	if s.logPath == "" {
		return
	}
	command := exec.Command(filepath.Join(os.Getenv("SystemRoot"), "System32", "notepad.exe"), s.logPath)
	if err := command.Start(); err != nil {
		uiBox(s.window, "打开日志失败", err.Error())
		return
	}
	go command.Wait()
}
func (s *uiState) close() {
	if s.checking {
		if s.cancelDetection != nil {
			s.cancelDetection()
		}
		uiUser.NewProc("DestroyWindow").Call(s.window)
		return
	}
	if s.busy {
		if s.percent < 70 {
			uiSetText(s.phase, "请先取消安装")
		} else {
			uiSetText(s.phase, "正在安装，请稍候")
		}
		return
	}
	uiUser.NewProc("DestroyWindow").Call(s.window)
}
func (s *uiState) procedure(window, message, wParam, lParam uintptr) uintptr {
	switch message {
	case 0x10:
		s.close()
		return 0
	case 0x2:
		if s.cancelDetection != nil {
			s.cancelDetection()
		}
		s.destroyed = true
		uiUser.NewProc("PostQuitMessage").Call(0)
		return 0
	case 0x14: // WM_ERASEBKGND; paint every pixel in WM_PAINT.
		return 1
	case 0xf:
		s.paint()
		return 0
	case 0x2b:
		s.drawButton(lParam)
		return 1
	case 0x111:
		if wParam>>16 == 0 {
			switch int(wParam & 0xffff) {
			case 1, uiInstallID:
				s.start()
			case 2:
				s.close()
			case uiCancelID:
				if s.busy && s.percent < 70 && s.cancelInstall != nil {
					s.cancelling = true
					s.cancelInstall()
					uiUser.NewProc("EnableWindow").Call(s.cancel, 0)
					uiSetText(s.phase, "正在取消…")
				}
			case uiSettingsID:
				if s.done {
					s.openTool(false)
				}
			case uiTerminalID:
				if s.done {
					s.openTool(true)
				}
			case uiLogID:
				s.openFullLog()
			}
		}
		return 0
	case 0x400: // DM_GETDEFID
		return (0x534b << 16) | uiInstallID
	case 0x113: // WM_TIMER: only this thread updates controls.
		for {
			select {
			case progress := <-s.updates:
				s.update(progress)
			default:
				goto drained
			}
		}
	drained:
		select {
		case result := <-s.detections:
			s.finishDetection(result)
		default:
		}
		select {
		case result := <-s.results:
			s.finish(result.Err)
		default:
		}
		return 0
	case 0x133, 0x138: // edit and static colors (read-only edit uses STATIC).
		for _, c := range s.controls {
			if c.Window == lParam {
				uiGDI.NewProc("SetTextColor").Call(wParam, uintptr(s.foreground(c.Foreground)))
				uiGDI.NewProc("SetBkColor").Call(wParam, uintptr(s.palette(c.Background)))
				return s.brush(c.Background)
			}
		}
	case 0x2e0:
		s.dpi = int(wParam & 0xffff)
		if s.dpi < 48 {
			s.dpi = 96
		}
		var suggested uiRect
		uiKernel.NewProc("RtlMoveMemory").Call(uintptr(unsafe.Pointer(&suggested)), lParam, unsafe.Sizeof(suggested))
		work := uiWorkArea(window)
		s.fitDPI(work)
		x, y, width, height := s.bounds(work)
		uiUser.NewProc("SetWindowPos").Call(window, 0, uintptr(x), uintptr(y), uintptr(width), uintptr(height), 0x14)
		for _, c := range s.controls {
			uiUser.NewProc("MoveWindow").Call(c.Window, uintptr(s.scale(c.X)), uintptr(s.scale(c.Y)), uintptr(s.scale(c.Width)), uintptr(s.scale(c.Height)), 1)
		}
		if err := s.makeFonts(); err != nil {
			uiSetText(s.detail, err.Error())
		}
		s.invalidate()
		return 0
	}
	result, _, _ := uiUser.NewProc("DefWindowProcW").Call(window, message, wParam, lParam)
	return result
}

func uiWorkArea(window uintptr) uiRect {
	monitor, _, _ := uiUser.NewProc("MonitorFromWindow").Call(window, 2)
	info := uiMonitor{}
	info.Size = uint32(unsafe.Sizeof(info))
	ok, _, _ := uiUser.NewProc("GetMonitorInfoW").Call(monitor, uintptr(unsafe.Pointer(&info)))
	if ok != 0 {
		return info.Work
	}
	var rect uiRect
	uiUser.NewProc("SystemParametersInfoW").Call(0x30, 0, uintptr(unsafe.Pointer(&rect)), 0)
	if rect.Right == 0 {
		return uiRect{Right: 1024, Bottom: 768}
	}
	return rect
}
func (s *uiState) fitDPI(work uiRect) {
	maxWidth := int((int64(work.Right-work.Left) - 24) * 96 / (uiWidth + 20))
	maxHeight := int((int64(work.Bottom-work.Top) - 24) * 96 / (uiHeight + 42))
	if s.dpi > maxWidth {
		s.dpi = maxWidth
	}
	if s.dpi > maxHeight {
		s.dpi = maxHeight
	}
	if s.dpi < 48 {
		s.dpi = 48
	}
}
func (s *uiState) bounds(work uiRect) (int32, int32, int32, int32) {
	r := s.rect(0, 0, uiWidth, uiHeight)
	adjust := uiUser.NewProc("AdjustWindowRectExForDpi")
	var ok uintptr
	if adjust.Find() == nil {
		ok, _, _ = adjust.Call(uintptr(unsafe.Pointer(&r)), uiStyle, 0, uiExStyle, uintptr(s.dpi))
	}
	if ok == 0 {
		uiUser.NewProc("AdjustWindowRectEx").Call(uintptr(unsafe.Pointer(&r)), uiStyle, 0, uiExStyle)
	}
	w, h := r.Right-r.Left, r.Bottom-r.Top
	return work.Left + (work.Right-work.Left-w)/2, work.Top + (work.Bottom-work.Top-h)/2, w, h
}

func runGUI() error {
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()
	if unsafe.Sizeof(uiClass{}) != 80 || unsafe.Sizeof(uiMessage{}) != 48 || unsafe.Sizeof(uiPaint{}) != 72 || unsafe.Sizeof(uiDrawItem{}) != 64 {
		return fmt.Errorf("Win32 x64 窗口结构布局无效")
	}
	setDPI := uiUser.NewProc("SetThreadDpiAwarenessContext")
	if setDPI.Find() == nil {
		previous, _, _ := setDPI.Call(^uintptr(3))
		if previous != 0 {
			defer setDPI.Call(previous)
		}
	}
	instance, _, _ := uiKernel.NewProc("GetModuleHandleW").Call(0)
	s := &uiState{instance: instance, dpi: 96, brushes: make(map[uint32]uintptr), updates: make(chan installProgress, 256), results: make(chan uiResult, 1), detections: make(chan environmentDetection, 1)}
	// Respect the operating system's accessibility palette when it is active.
	hc := struct {
		Size, Flags uint32
		Scheme      uintptr
	}{}
	hc.Size = uint32(unsafe.Sizeof(hc))
	uiUser.NewProc("SystemParametersInfoW").Call(0x42, uintptr(hc.Size), uintptr(unsafe.Pointer(&hc)), 0)
	s.highContrast = hc.Flags&1 != 0
	getDPI := uiUser.NewProc("GetDpiForSystem")
	if getDPI.Find() == nil {
		if dpi, _, _ := getDPI.Call(); dpi != 0 {
			s.dpi = int(dpi)
		}
	}
	callback := syscall.NewCallback(s.procedure)
	name := uiUTF16(fmt.Sprintf("TheosMake.Installer.%x", callback))
	cursor, _, _ := uiUser.NewProc("LoadCursorW").Call(0, 32512)
	icon, _, _ := uiUser.NewProc("LoadIconW").Call(instance, 1)
	if icon == 0 {
		icon, _, _ = uiUser.NewProc("LoadIconW").Call(0, 32512)
	}
	class := uiClass{Procedure: callback, Instance: instance, Icon: icon, SmallIcon: icon, Cursor: cursor, ClassName: &name[0]}
	class.Size = uint32(unsafe.Sizeof(class))
	atom, _, err := uiUser.NewProc("RegisterClassExW").Call(uintptr(unsafe.Pointer(&class)))
	if atom == 0 {
		return fmt.Errorf("注册安装窗口失败：%w", err)
	}
	defer func() {
		uiUser.NewProc("UnregisterClassW").Call(uintptr(unsafe.Pointer(&name[0])), instance)
		runtime.KeepAlive(name)
		runtime.KeepAlive(s)
	}()
	work := uiWorkArea(0)
	s.fitDPI(work)
	x, y, width, height := s.bounds(work)
	title := uiUTF16("TheosMake · 环境安装")
	window, _, err := uiUser.NewProc("CreateWindowExW").Call(uiExStyle, uintptr(unsafe.Pointer(&name[0])), uintptr(unsafe.Pointer(&title[0])), uiStyle,
		uintptr(x), uintptr(y), uintptr(width), uintptr(height), 0, 0, instance, 0)
	runtime.KeepAlive(title)
	if window == 0 {
		return fmt.Errorf("创建安装窗口失败：%w", err)
	}
	s.window = window
	defer func() {
		if !s.destroyed {
			uiUser.NewProc("DestroyWindow").Call(window)
		}
		for _, font := range s.fonts {
			if font != 0 {
				uiGDI.NewProc("DeleteObject").Call(font)
			}
		}
		for _, brush := range s.brushes {
			uiGDI.NewProc("DeleteObject").Call(brush)
		}
	}()
	if err := s.createControls(); err != nil {
		return err
	}
	uiUser.NewProc("SetTimer").Call(window, 1, 80, 0)
	defer uiUser.NewProc("KillTimer").Call(window, 1)
	uiUser.NewProc("ShowWindow").Call(window, 1)
	uiUser.NewProc("UpdateWindow").Call(window)
	uiUser.NewProc("SetFocus").Call(s.main)
	s.beginDetection()
	var message uiMessage
	for {
		result, _, err := uiUser.NewProc("GetMessageW").Call(uintptr(unsafe.Pointer(&message)), 0, 0, 0)
		if int32(result) == -1 {
			return fmt.Errorf("读取窗口消息失败：%w", err)
		}
		if result == 0 {
			return nil
		}
		handled, _, _ := uiUser.NewProc("IsDialogMessageW").Call(window, uintptr(unsafe.Pointer(&message)))
		if handled == 0 {
			uiUser.NewProc("TranslateMessage").Call(uintptr(unsafe.Pointer(&message)))
			uiUser.NewProc("DispatchMessageW").Call(uintptr(unsafe.Pointer(&message)))
		}
	}
}
