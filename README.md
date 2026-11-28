# TheosMake

Windows 原生 Theos 开发环境。安装一次，在 CMD / PowerShell 中进入项目，直接 `make`。

- 一键安装完整环境，启动自动检测已有安装。
- 支持 arm64、iOS 14+ arm64e 和双架构构建。
- 支持 Logos、DEB / IPA 打包、签名与原生 SSH。
- 多核并行编译，可通过 `theosmake-settings` 调整默认任务数。
- 支持中文和带空格的项目路径，保留 Theos 构建输出。
- 原生 Win32，安装器无需额外 .NET，不使用 WSL、虚拟机、MSYS 或 Cygwin。

## 安装

**Windows 10 / 11 x64**

下载 [最新 EXE 安装包](https://github.com/lubaiovo/TheosMake/releases/latest)，双击后点击“安装环境”。安装后不创建桌面图标。

或在 CMD 中一行安装：

```cmd
git clone https://github.com/lubaiovo/TheosMake.git && cd TheosMake && install.cmd
```

脚本下载发行包、校验 SHA-256，检测现有环境后完成安装。

## 使用

安装完成后新开 CMD 或 PowerShell：

```cmd
cd /d C:\dev\MyTweak
make
make -j8
make package FINALPACKAGE=1
```

Makefile 双架构配置：

```make
ARCHS = arm64 arm64e
TARGET = iphone:clang:latest:14.0
```

```cmd
nic
theosmake-settings
theosmake doctor
```

SSH：配置 `THEOS_DEVICE_IP` 后运行 `theosmake ssh`。

## 源码

`cmd/` 为原生构建入口，`native/` 为工具链补丁，`installer/` 为 Win32 安装器，`examples/` 为示例项目。

[构建说明](BUILDING.md) · [第三方组件](THIRD_PARTY.md) · [MIT License](LICENSE)
