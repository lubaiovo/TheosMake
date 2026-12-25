# TheosMake

在 Windows 上构建 iOS 项目。安装环境后，进入项目目录，直接 `make`。

面向通用 Theos 工程，支持 tweak、动态库、命令行工具和应用。兼容性通过独立示例和真实工程验证。

[下载管理器](https://github.com/lubaiovo/TheosMake/releases/download/v0.3.1/TheosMake-Manager-0.3.1.exe) · [发行版本](https://github.com/lubaiovo/TheosMake/releases) · [编译器说明](native/obfuscation/README.md)

## 安装

Windows 10 / 11 x64，支持 Intel 和 AMD 处理器。

1. 下载并打开 **TheosMake 管理器**。
2. 点击 **安装环境**。
3. 新开 CMD 或 PowerShell，进入项目运行 `make`。

管理器约 **7.7 MB**。环境与扩展从 GitHub 下载，安装后可在管理器中调整并行任务数、切换编译器、更新环境和管理器。

也可以在 CMD 中一键安装：

```cmd
git clone https://github.com/lubaiovo/TheosMake.git && cd TheosMake && install.cmd
```

## 使用

```cmd
cd /d C:\dev\MyTweak
make
make -j8
make package FINALPACKAGE=1
```

双架构 Makefile：

```make
ARCHS = arm64 arm64e
TARGET = iphone:clang:latest:14.0
```

- Windows 原生运行，支持多核并行编译。
- 支持 arm64、iOS 14+ arm64e、Logos、DEB / IPA 打包和签名。
- 支持 Swift 6.1.2，可与 C / Objective-C 混合编译，支持 Foundation 和 UIKit。
- 支持中文及带空格的项目路径，保留 Theos 构建输出。
- 内置原生 SSH：设置 `THEOS_DEVICE_IP` 后运行 `theosmake ssh`。
- `theosmake doctor` 检查环境，`nic` 创建项目。

## Swift

运行环境 0.2.1 和 0.2.2 内置 Swift；**0.2.3** 起它是可选组件，在管理器的 **编译器** 页面点击 **安装 Swift**。从旧版本更新时会自动保留。

安装后可直接在 Theos Makefile 中添加 `.swift` 文件：

```make
TARGET := iphone:clang:16.5:14.0
ARCHS = arm64 arm64e
include $(THEOS)/makefiles/common.mk

TWEAK_NAME = SwiftTweak
SwiftTweak_FILES = Tweak.x Greeter.swift
SwiftTweak_FRAMEWORKS = Foundation
SwiftTweak_CFLAGS = -fobjc-arc

include $(THEOS)/makefiles/tweak.mk
```

支持双架构编译、中文路径、增量构建和 rootful / rootless 打包。[完整示例](examples/swift-tweak) · [Swift 使用说明](docs/SWIFT.md)

## 编译器

在管理器的 **编译器** 页面选择标准 Clang、Hikari 或 OLLVM，点击 **安装 / 启用**。

也可以为单次构建选择：

```cmd
make THEOSMAKE_COMPILER=hikari
make THEOSMAKE_COMPILER=ollvm
make THEOSMAKE_COMPILER=standard
```

保存默认选择：

```cmd
theosmake compiler hikari
```

Hikari 提供 C 字符串加密、调用包装、基本块拆分和间接分支；OLLVM 提供控制流平坦化、虚假控制流和整数指令替换。两者支持 arm64 和 iOS 14+ arm64e。详见 [编译器说明](native/obfuscation/README.md)。

## 更新

管理器分别检查自身版本和运行环境版本。有新版时点击 **更新管理器** 或 **更新环境**。

首次启动先加载云端界面，加载完成后进入主页。界面配色、文字和页面顺序可独立更新；已加载的界面会缓存到本机。**构建设置 → 刷新界面** 可主动获取最新配置。

## 项目内容

- `cmd/`：Windows 构建入口与编译设置。
- `native/`：工具链补丁及混淆编译器。
- `tools/`：构建、安装与验证脚本。
- `distribution/`：管理器更新清单与云端 UI 配置。
- `examples/`：示例项目。

[构建说明](BUILDING.md) · [第三方组件](THIRD_PARTY.md) · [许可证](LICENSE)
