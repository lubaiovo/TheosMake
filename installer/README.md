# 原生安装器

Go + Win32 窗口，支持启动环境检测、一键安装、进度、日志、设置和终端入口。使用 Windows 自带 PowerShell 完成事务安装；不需要另装 .NET Desktop Runtime。

```powershell
go test ./...
go vet ./...
```

完整 EXE 的载荷准备与构建命令见根目录 [BUILDING.md](../BUILDING.md)。`Build.ps1` 接收 ZIP 载荷和 Go、Python、windres 路径，生成资源、构建原生程序并打包。

`payload-tools/Install.ps1` 是安装事务后端，负责暂存、自检、提交、环境变量和回滚。`package_windows.go` 读取 EXE 附加 ZIP，验证 SHA-256，检查路径并解压。`detect_windows.go` 检测已有环境及其登记状态。

```bat
TheosMake-Setup-0.1.4.exe --detect --result detection.json
TheosMake-Setup-0.1.4.exe --verify-package --result package.json
```

默认不创建桌面程序图标。安装完成后可直接打开编译设置或终端。
