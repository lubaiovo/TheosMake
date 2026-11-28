//go:build windows

package main

import (
	"fmt"
	"runtime"
	"strconv"
	"strings"
	"syscall"
	"unsafe"
)

// The settings application uses the Win32 controls directly. In particular, it
// has no browser, shell, or managed-runtime dependency.
var settingsWinUser = syscall.NewLazyDLL("user32.dll")
var settingsWinGDI = syscall.NewLazyDLL("gdi32.dll")
var settingsWinKernel = syscall.NewLazyDLL("kernel32.dll")

var settingsWinCreateWindow = settingsWinUser.NewProc("CreateWindowExW")
var settingsWinDefWindowProc = settingsWinUser.NewProc("DefWindowProcW")
var settingsWinSendMessage = settingsWinUser.NewProc("SendMessageW")
var settingsWinSetText = settingsWinUser.NewProc("SetWindowTextW")
var settingsWinDestroyWindow = settingsWinUser.NewProc("DestroyWindow")
var settingsWinMoveWindow = settingsWinUser.NewProc("MoveWindow")
var settingsWinSetWindowPos = settingsWinUser.NewProc("SetWindowPos")
var settingsWinEnableWindow = settingsWinUser.NewProc("EnableWindow")
var settingsWinSetFocus = settingsWinUser.NewProc("SetFocus")
var settingsWinGetDPI = settingsWinUser.NewProc("GetDpiForWindow")
var settingsWinDeleteObject = settingsWinGDI.NewProc("DeleteObject")

const (
	settingsWinSaveID        = 1
	settingsWinCloseID       = 2
	settingsWinAutoID        = 1001
	settingsWinCountID       = 1002
	settingsWinRestoreID     = 1003
	settingsWinClientWidth   = 560
	settingsWinClientHeight  = 352
	settingsWinWindowStyle   = 0x00ca0000 // WS_CAPTION | WS_SYSMENU | WS_MINIMIZEBOX
	settingsWinWindowExStyle = 0x00050000 // WS_EX_APPWINDOW | WS_EX_CONTROLPARENT
)

type settingsWinPoint struct{ X, Y int32 }
type settingsWinRect struct{ Left, Top, Right, Bottom int32 }

// Keep native pointer-sized members as uintptr: Go supplies the required
// padding before WndProc and WParam, including on Windows amd64.
type settingsWinClass struct {
	Size, Style                        uint32
	WndProc                            uintptr
	ClassExtra, WindowExtra            int32
	Instance, Icon, Cursor, Background uintptr
	MenuName, ClassName                *uint16
	SmallIcon                          uintptr
}

type settingsWinMessage struct {
	Window         uintptr
	Message        uint32
	WParam, LParam uintptr
	Time           uint32
	Point          settingsWinPoint
	Private        uint32
}

type settingsWinMonitor struct {
	Size          uint32
	Monitor, Work settingsWinRect
	Flags         uint32
}

type settingsWinControl struct {
	Window              uintptr
	X, Y, Width, Height int32 // Device-independent pixels, at 96 DPI.
	Heading             bool
}

type settingsWinState struct {
	window, instance                                  uintptr
	dpi, available                                    int
	controls                                          []settingsWinControl
	automatic, count, countLabel, countSuffix, status uintptr
	bodyFont, headingFont                             uintptr
	background                                        uintptr
	statusColor                                       uintptr
	running, destroyed                                bool
}

func settingsWinUTF16(value string) []uint16 {
	// Error messages can contain external text. Replace embedded NUL rather
	// than allowing it to truncate a message or fail a GUI string conversion.
	text, _ := syscall.UTF16FromString(strings.ReplaceAll(value, "\x00", "\ufffd"))
	return text
}

func settingsWinError(operation string, err error) error {
	if err == nil || err == syscall.Errno(0) {
		return fmt.Errorf("%s失败", operation)
	}
	return fmt.Errorf("%s失败：%w", operation, err)
}

func settingsWinMessageBox(parent uintptr, title, message string, flags uintptr) {
	titleText, messageText := settingsWinUTF16(title), settingsWinUTF16(message)
	settingsWinUser.NewProc("MessageBoxW").Call(parent,
		uintptr(unsafe.Pointer(&messageText[0])), uintptr(unsafe.Pointer(&titleText[0])), flags)
	runtime.KeepAlive(titleText)
	runtime.KeepAlive(messageText)
}

func settingsWinSetWindowText(window uintptr, value string) {
	text := settingsWinUTF16(value)
	settingsWinSetText.Call(window, uintptr(unsafe.Pointer(&text[0])))
	runtime.KeepAlive(text)
}

func settingsWinScale(value int32, dpi int) int32 {
	return int32((int64(value)*int64(dpi) + 48) / 96)
}

func settingsWinDPI(window uintptr) int {
	if settingsWinGetDPI.Find() == nil && window != 0 {
		if dpi, _, _ := settingsWinGetDPI.Call(window); dpi != 0 {
			return int(dpi)
		}
	}
	getSystemDPI := settingsWinUser.NewProc("GetDpiForSystem")
	if getSystemDPI.Find() == nil {
		if dpi, _, _ := getSystemDPI.Call(); dpi != 0 {
			return int(dpi)
		}
	}
	return 96
}

func settingsWinDPIContext() func() {
	// DPI awareness belongs to this locked UI thread. Restore its previous
	// context afterwards, so a settings invocation cannot change other work.
	setThreadDPI := settingsWinUser.NewProc("SetThreadDpiAwarenessContext")
	if setThreadDPI.Find() == nil {
		previous, _, _ := setThreadDPI.Call(^uintptr(3)) // DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2
		if previous != 0 {
			return func() { setThreadDPI.Call(previous) }
		}
	}
	settingsWinUser.NewProc("SetProcessDPIAware").Call()
	return func() {}
}

func settingsWinWorkArea() settingsWinRect {
	foreground, _, _ := settingsWinUser.NewProc("GetForegroundWindow").Call()
	monitor, _, _ := settingsWinUser.NewProc("MonitorFromWindow").Call(foreground, 2)
	info := settingsWinMonitor{}
	info.Size = uint32(unsafe.Sizeof(info))
	if monitor != 0 {
		ok, _, _ := settingsWinUser.NewProc("GetMonitorInfoW").Call(monitor, uintptr(unsafe.Pointer(&info)))
		if ok != 0 {
			return info.Work
		}
	}
	var area settingsWinRect
	ok, _, _ := settingsWinUser.NewProc("SystemParametersInfoW").Call(0x0030, 0, uintptr(unsafe.Pointer(&area)), 0)
	if ok != 0 {
		return area
	}
	width, _, _ := settingsWinUser.NewProc("GetSystemMetrics").Call(0)
	height, _, _ := settingsWinUser.NewProc("GetSystemMetrics").Call(1)
	return settingsWinRect{Right: int32(width), Bottom: int32(height)}
}

func settingsWinBounds(dpi int, work settingsWinRect) (int32, int32, int32, int32) {
	frame := settingsWinRect{Right: settingsWinScale(settingsWinClientWidth, dpi), Bottom: settingsWinScale(settingsWinClientHeight, dpi)}
	adjustDPI := settingsWinUser.NewProc("AdjustWindowRectExForDpi")
	var ok uintptr
	if adjustDPI.Find() == nil {
		ok, _, _ = adjustDPI.Call(uintptr(unsafe.Pointer(&frame)), settingsWinWindowStyle, 0, settingsWinWindowExStyle, uintptr(dpi))
	}
	if ok == 0 {
		settingsWinUser.NewProc("AdjustWindowRectEx").Call(uintptr(unsafe.Pointer(&frame)), settingsWinWindowStyle, 0, settingsWinWindowExStyle)
	}
	width, height := frame.Right-frame.Left, frame.Bottom-frame.Top
	x, y := work.Left+(work.Right-work.Left-width)/2, work.Top+(work.Bottom-work.Top-height)/2
	if x < work.Left {
		x = work.Left
	}
	if y < work.Top {
		y = work.Top
	}
	return x, y, width, height
}

func (state *settingsWinState) add(class, title string, style, exStyle uintptr, id int, x, y, width, height int32, heading bool) (uintptr, error) {
	classText, titleText := settingsWinUTF16(class), settingsWinUTF16(title)
	window, _, callErr := settingsWinCreateWindow.Call(exStyle, uintptr(unsafe.Pointer(&classText[0])),
		uintptr(unsafe.Pointer(&titleText[0])), style|0x50000000, // WS_CHILD | WS_VISIBLE
		uintptr(settingsWinScale(x, state.dpi)), uintptr(settingsWinScale(y, state.dpi)),
		uintptr(settingsWinScale(width, state.dpi)), uintptr(settingsWinScale(height, state.dpi)),
		state.window, uintptr(id), state.instance, 0)
	runtime.KeepAlive(classText)
	runtime.KeepAlive(titleText)
	if window == 0 {
		return 0, settingsWinError("创建控件 "+title, callErr)
	}
	state.controls = append(state.controls, settingsWinControl{window, x, y, width, height, heading})
	return window, nil
}

func settingsWinFont(size int32, weight uintptr, dpi int) (uintptr, error) {
	face := settingsWinUTF16("Microsoft YaHei UI")
	height := -settingsWinScale(size, dpi)
	font, _, callErr := settingsWinGDI.NewProc("CreateFontW").Call(uintptr(height), 0, 0, 0, weight,
		0, 0, 0, 1, 0, 0, 5, 0, uintptr(unsafe.Pointer(&face[0]))) // DEFAULT_CHARSET, CLEARTYPE_QUALITY
	runtime.KeepAlive(face)
	if font == 0 {
		return 0, settingsWinError("创建界面字体", callErr)
	}
	return font, nil
}

func (state *settingsWinState) setFonts() error {
	body, err := settingsWinFont(15, 400, state.dpi)
	if err != nil {
		return err
	}
	heading, err := settingsWinFont(22, 600, state.dpi)
	if err != nil {
		settingsWinDeleteObject.Call(body)
		return err
	}
	oldBody, oldHeading := state.bodyFont, state.headingFont
	state.bodyFont, state.headingFont = body, heading
	for _, control := range state.controls {
		font := body
		if control.Heading {
			font = heading
		}
		settingsWinSendMessage.Call(control.Window, 0x0030, font, 1) // WM_SETFONT
	}
	// Controls must stop using an HFONT before it is deleted.
	if oldBody != 0 {
		settingsWinDeleteObject.Call(oldBody)
	}
	if oldHeading != 0 {
		settingsWinDeleteObject.Call(oldHeading)
	}
	return nil
}

func (state *settingsWinState) layout() {
	for _, control := range state.controls {
		settingsWinMoveWindow.Call(control.Window,
			uintptr(settingsWinScale(control.X, state.dpi)), uintptr(settingsWinScale(control.Y, state.dpi)),
			uintptr(settingsWinScale(control.Width, state.dpi)), uintptr(settingsWinScale(control.Height, state.dpi)), 1)
	}
}

func (state *settingsWinState) setStatus(message string, color uintptr) {
	state.statusColor = color
	settingsWinSetWindowText(state.status, message)
	settingsWinUser.NewProc("InvalidateRect").Call(state.status, 0, 1)
}

func (state *settingsWinState) showError(message string) {
	state.setStatus(message, 0x001c1cb9)
	settingsWinMessageBox(state.window, "TheosMake 设置", message, 0x00000010) // MB_ICONERROR
}

func (state *settingsWinState) isAutomatic() bool {
	checked, _, _ := settingsWinSendMessage.Call(state.automatic, 0x00f0, 0, 0) // BM_GETCHECK
	return checked == 1
}

func (state *settingsWinState) enableCount() {
	enabled := uintptr(1)
	if state.isAutomatic() {
		enabled = 0
	}
	settingsWinEnableWindow.Call(state.count, enabled)
	settingsWinEnableWindow.Call(state.countLabel, enabled)
	settingsWinEnableWindow.Call(state.countSuffix, enabled)
}

func (state *settingsWinState) setAutomatic(automatic bool) {
	checked := uintptr(0)
	if automatic {
		checked = 1
	}
	settingsWinSendMessage.Call(state.automatic, 0x00f1, checked, 0) // BM_SETCHECK
	state.enableCount()
}

func (state *settingsWinState) save(restore bool) {
	jobs := 0
	if !restore && !state.isAutomatic() {
		var text [64]uint16
		settingsWinUser.NewProc("GetWindowTextW").Call(state.count, uintptr(unsafe.Pointer(&text[0])), uintptr(len(text)))
		var err error
		jobs, err = strconv.Atoi(strings.TrimSpace(syscall.UTF16ToString(text[:])))
		if err != nil || jobs < 1 || jobs > state.available {
			state.showError(fmt.Sprintf("请输入 1 到 %d 之间的整数。", state.available))
			settingsWinSetFocus.Call(state.count)
			settingsWinSendMessage.Call(state.count, 0x00b1, 0, ^uintptr(0)) // EM_SETSEL: select all
			return
		}
	}
	if err := saveUserSettings(userSettings{Schema: 1, MaxJobs: jobs}); err != nil {
		state.showError("保存失败：" + err.Error())
		return
	}
	if restore {
		state.setAutomatic(true)
		settingsWinSetWindowText(state.count, strconv.Itoa(state.available))
	}
	message := fmt.Sprintf("已保存：默认使用 %d 个并行任务。", jobs)
	if jobs == 0 {
		message = fmt.Sprintf("已保存：自动使用全部可用逻辑处理器（当前 %d 个）。", state.available)
	}
	state.setStatus(message, 0x003c7014)
}

func (state *settingsWinState) windowProc(window, message, wParam, lParam uintptr) uintptr {
	switch message {
	case 0x0010: // WM_CLOSE
		settingsWinDestroyWindow.Call(window)
		return 0
	case 0x0002: // WM_DESTROY
		state.destroyed = true
		if state.running {
			settingsWinUser.NewProc("PostQuitMessage").Call(0)
		}
		return 0
	case 0x0111: // WM_COMMAND
		if wParam>>16 == 0 { // BN_CLICKED, or a dialog keyboard command.
			switch int(wParam & 0xffff) {
			case settingsWinSaveID:
				state.save(false)
			case settingsWinCloseID:
				settingsWinDestroyWindow.Call(window)
			case settingsWinRestoreID:
				state.save(true)
			case settingsWinAutoID:
				state.enableCount()
			}
		}
		return 0
	case 0x0400: // DM_GETDEFID, used by IsDialogMessageW for Enter.
		return (0x534b << 16) | settingsWinSaveID // DC_HASDEFID
	case 0x02e0: // WM_DPICHANGED; the suggested RECT is only valid in this callback.
		state.dpi = int(wParam & 0xffff)
		if state.dpi == 0 {
			state.dpi = 96
		}
		if state.window != 0 && lParam != 0 {
			var suggested settingsWinRect
			// lParam is a borrowed native RECT pointer, never a Go allocation.
			// Copy through Win32 rather than constructing a Go pointer from an
			// integer; the pointer is consumed before this callback returns.
			settingsWinKernel.NewProc("RtlMoveMemory").Call(uintptr(unsafe.Pointer(&suggested)), lParam, unsafe.Sizeof(suggested))
			settingsWinSetWindowPos.Call(window, 0, uintptr(suggested.Left), uintptr(suggested.Top),
				uintptr(suggested.Right-suggested.Left), uintptr(suggested.Bottom-suggested.Top), 0x0014)
			state.layout()
			if err := state.setFonts(); err != nil {
				state.setStatus(err.Error(), 0x001c1cb9)
			}
		}
		return 0
	case 0x0135, 0x0138: // WM_CTLCOLORBTN, WM_CTLCOLORSTATIC (including read-only EDIT).
		color := uintptr(0x003a3a3a)
		if lParam == state.status {
			color = state.statusColor
		}
		settingsWinGDI.NewProc("SetTextColor").Call(wParam, color)
		settingsWinGDI.NewProc("SetBkMode").Call(wParam, 1) // TRANSPARENT
		return state.background
	}
	result, _, _ := settingsWinDefWindowProc.Call(window, message, wParam, lParam)
	return result
}

func (state *settingsWinState) createControls(settings userSettings, path string) error {
	const staticStyle = 0x0080 // SS_NOPREFIX
	const tabStop = 0x00010000
	var err error
	add := func(class, title string, style, exStyle uintptr, id int, x, y, width, height int32, heading bool) uintptr {
		if err != nil {
			return 0
		}
		var handle uintptr
		handle, err = state.add(class, title, style, exStyle, id, x, y, width, height, heading)
		return handle
	}
	add("STATIC", "编译并行设置", staticStyle, 0, 0, 24, 16, 512, 30, true)
	add("STATIC", fmt.Sprintf("当前可用：%d 个逻辑处理器", state.available), staticStyle, 0, 0, 24, 51, 512, 22, false)
	state.automatic = add("BUTTON", fmt.Sprintf("自动使用全部可用逻辑处理器（%d 个）", state.available),
		tabStop|0x00020003, 0, settingsWinAutoID, 24, 81, 512, 26, false) // WS_GROUP | BS_AUTOCHECKBOX
	state.countLabel = add("STATIC", "自定义并行数", staticStyle, 0, 0, 44, 120, 104, 24, false)
	state.count = add("EDIT", "", tabStop|0x2082, 0x0200, settingsWinCountID, 154, 116, 72, 28, false) // ES_NUMBER | ES_AUTOHSCROLL | ES_RIGHT; WS_EX_CLIENTEDGE
	state.countSuffix = add("STATIC", fmt.Sprintf("个任务（范围：1–%d）", state.available), staticStyle, 0, 0, 240, 120, 296, 24, false)
	add("STATIC", "默认同时编译的任务数；命令行 make -j N 优先。\r\n保存后，对新启动的 make 生效，当前编译不受影响。", staticStyle, 0, 0, 24, 158, 512, 42, false)
	add("STATIC", "配置文件（可选中并复制）", staticStyle, 0, 0, 24, 205, 512, 20, false)
	add("EDIT", path, tabStop|0x0880, 0x0200, 0, 24, 227, 512, 27, false) // ES_READONLY | ES_AUTOHSCROLL
	state.status = add("STATIC", "选择自动或自定义并行数，然后保存。", staticStyle, 0, 0, 24, 264, 512, 36, false)
	add("BUTTON", "保存", tabStop|0x00020001, 0, settingsWinSaveID, 236, 310, 92, 30, false) // WS_GROUP | BS_DEFPUSHBUTTON
	add("BUTTON", "恢复自动", tabStop, 0, settingsWinRestoreID, 340, 310, 92, 30, false)
	add("BUTTON", "关闭", tabStop, 0, settingsWinCloseID, 444, 310, 92, 30, false)
	if err != nil {
		return err
	}
	settingsWinSendMessage.Call(state.count, 0x00c5, 6, 0) // EM_SETLIMITTEXT; paste is still validated on Save.
	count := settings.MaxJobs
	if count == 0 {
		count = state.available
	}
	settingsWinSetWindowText(state.count, strconv.Itoa(count))
	state.setAutomatic(settings.MaxJobs == 0)
	return state.setFonts()
}

func settingsGUI() (exitCode int, err error) {
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()
	restoreDPI := settingsWinDPIContext()
	defer restoreDPI()
	defer func() {
		if err != nil {
			settingsWinMessageBox(0, "TheosMake 设置", err.Error(), 0x00000010)
		}
	}()

	// Explicit layout checks catch an accidental field-width change before
	// RegisterClassExW or GetMessageW can overwrite Go memory.
	if unsafe.Sizeof(uintptr(0)) == 8 && (unsafe.Sizeof(settingsWinClass{}) != 80 || unsafe.Sizeof(settingsWinMessage{}) != 48) {
		return 1, fmt.Errorf("Win32 设置窗口的结构布局无效")
	}
	settings, loadErr := readUserSettings()
	path, pathErr := userSettingsPath()
	if pathErr != nil {
		path = "配置路径不可用：" + pathErr.Error()
	}
	instance, _, callErr := settingsWinKernel.NewProc("GetModuleHandleW").Call(0)
	if instance == 0 {
		return 1, settingsWinError("获取应用程序实例", callErr)
	}
	background, _, _ := settingsWinUser.NewProc("GetSysColorBrush").Call(5) // COLOR_WINDOW; shared brush.
	state := &settingsWinState{instance: instance, dpi: settingsWinDPI(0), available: runtime.NumCPU(), background: background, statusColor: 0x005a5a5a}
	if state.available < 1 {
		state.available = 1
	}
	// The callback roots state in Go. No Go pointer is stored in HWND user data
	// or retained by native lpCreateParams; strings below are copied by Win32.
	callback := syscall.NewCallback(state.windowProc)
	classText := settingsWinUTF16(fmt.Sprintf("TheosMake.Settings.%x", callback))
	cursor, _, _ := settingsWinUser.NewProc("LoadCursorW").Call(0, 32512) // IDC_ARROW, shared.
	icon, _, _ := settingsWinUser.NewProc("LoadIconW").Call(0, 32512)     // IDI_APPLICATION, shared.
	class := settingsWinClass{WndProc: callback, Instance: instance, Icon: icon, SmallIcon: icon, Cursor: cursor,
		Background: background, ClassName: &classText[0]}
	class.Size = uint32(unsafe.Sizeof(class))
	atom, _, callErr := settingsWinUser.NewProc("RegisterClassExW").Call(uintptr(unsafe.Pointer(&class)))
	if atom == 0 {
		return 1, settingsWinError("注册设置窗口", callErr)
	}
	defer func() {
		settingsWinUser.NewProc("UnregisterClassW").Call(uintptr(unsafe.Pointer(&classText[0])), instance)
		runtime.KeepAlive(classText)
		runtime.KeepAlive(state)
	}()

	work := settingsWinWorkArea()
	x, y, width, height := settingsWinBounds(state.dpi, work)
	title := settingsWinUTF16("TheosMake 编译设置")
	window, _, callErr := settingsWinCreateWindow.Call(settingsWinWindowExStyle, uintptr(unsafe.Pointer(&classText[0])),
		uintptr(unsafe.Pointer(&title[0])), settingsWinWindowStyle,
		uintptr(x), uintptr(y), uintptr(width), uintptr(height), 0, 0, instance, 0)
	runtime.KeepAlive(title)
	if window == 0 {
		return 1, settingsWinError("创建设置窗口", callErr)
	}
	state.window = window
	defer func() {
		if !state.destroyed {
			settingsWinDestroyWindow.Call(window)
		}
		if state.bodyFont != 0 {
			settingsWinDeleteObject.Call(state.bodyFont)
		}
		if state.headingFont != 0 {
			settingsWinDeleteObject.Call(state.headingFont)
		}
	}()
	// A secondary monitor can have a different DPI from the system's primary
	// monitor. Resolve it after HWND creation, before making the window visible.
	state.dpi = settingsWinDPI(window)
	x, y, width, height = settingsWinBounds(state.dpi, work)
	settingsWinSetWindowPos.Call(window, 0, uintptr(x), uintptr(y), uintptr(width), uintptr(height), 0x0014)
	if err = state.createControls(settings, path); err != nil {
		return 1, err
	}
	state.running = true
	settingsWinUser.NewProc("ShowWindow").Call(window, 1) // SW_SHOWNORMAL
	settingsWinUser.NewProc("UpdateWindow").Call(window)
	settingsWinSetFocus.Call(state.automatic)
	if loadErr != nil {
		state.showError("读取配置失败；请修正后重新保存：" + loadErr.Error())
	} else if settings.MaxJobs > state.available {
		state.showError(fmt.Sprintf("已保存的并行数 %d 超过当前可用数量，请选择 1 到 %d 或恢复自动。", settings.MaxJobs, state.available))
	}

	var message settingsWinMessage
	getMessage := settingsWinUser.NewProc("GetMessageW")
	isDialogMessage := settingsWinUser.NewProc("IsDialogMessageW")
	translateMessage := settingsWinUser.NewProc("TranslateMessage")
	dispatchMessage := settingsWinUser.NewProc("DispatchMessageW")
	for {
		result, _, callErr := getMessage.Call(uintptr(unsafe.Pointer(&message)), 0, 0, 0)
		if int32(result) == -1 {
			return 1, settingsWinError("读取窗口消息", callErr)
		}
		if result == 0 {
			return int(message.WParam), nil
		}
		handled, _, _ := isDialogMessage.Call(window, uintptr(unsafe.Pointer(&message)))
		if handled == 0 {
			translateMessage.Call(uintptr(unsafe.Pointer(&message)))
			dispatchMessage.Call(uintptr(unsafe.Pointer(&message)))
		}
	}
}
