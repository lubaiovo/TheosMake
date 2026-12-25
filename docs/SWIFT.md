# Swift

TheosMake 使用 Swift 6.1.2 Windows 工具链。运行环境 0.2.1 和 0.2.2 内置它；0.2.3 起是可选组件，在管理器的 **编译器** 页面安装，或运行 `TheosMake-Manager-0.3.1.exe --install-swift`。使用原生 Windows 进程交叉编译 iOS，日常命令仍是 `make` 和 `make package`。

## 工程配置

将 `.swift` 文件加入原有的 `<项目名>_FILES`：

```make
TARGET := iphone:clang:16.5:14.0
ARCHS = arm64 arm64e
include $(THEOS)/makefiles/common.mk

LIBRARY_NAME = MyLibrary
MyLibrary_FILES = Entry.m Logic.swift
MyLibrary_FRAMEWORKS = Foundation UIKit
MyLibrary_CFLAGS = -fobjc-arc
MyLibrary_SWIFT_BRIDGING_HEADER = Bridge.h

include $(THEOS)/makefiles/library.mk
```

`MyLibrary_SWIFT_BRIDGING_HEADER` 用于向 Swift 导入 C / Objective-C 声明。Swift 向 Objective-C 暴露 `@objc` 类型时，在 Objective-C 源文件中导入生成的 `MyLibrary-Swift.h`。纯 Swift 工程可以省略桥接头和 C 编译参数。

工具使用 `tool.mk`，应用使用 `application.mk`，tweak 使用 `tweak.mk`。[Swift tweak 示例](../examples/swift-tweak) 展示 Logos 调用 Swift 类。

```cmd
make
make package FINALPACKAGE=1
make package FINALPACKAGE=1 THEOS_PACKAGE_SCHEME=rootless
```

应用工程可用 `make package FINALPACKAGE=1 PACKAGE_FORMAT=ipa` 生成 IPA。

## 编译器与目标

- 配置：Swift 6.1.2、iPhoneOS16.5.sdk、iOS 14.0 起。
- `ARCHS = arm64 arm64e` 生成双架构产物，arm64e 使用 iOS 14+ ABI。
- 支持 Swift 标准库、Foundation、UIKit、C / Objective-C 互调。
- Hikari / OLLVM 处理工程中的 Clang 源文件；Swift 文件由 Swift 编译器处理，两者共同链接。

Swift 主机工具和运行库位于 `toolchains/swift`。构建入口自动设置它们的搜索路径；无需另外安装全局 Swift。

## 验证范围

自动矩阵覆盖纯 Swift 动态库、混合语言动态库、命令行工具、UIKit 应用、Logos tweak、rootful / rootless DEB 和 IPA。检查 arm64 / arm64e 目标、最低系统版本、Swift 动态库依赖及签名页哈希，同时验证中文文件名、带空格路径、增量构建、桥接头更新、丢失对象重建和编译错误恢复。

当前验证在 Windows 上完成编译和产物检查，iPhone 真机运行尚待验证。Orion、SwiftPM 和 Swift 宏不在当前适配范围内。

本地验证命令见 [构建说明](../BUILDING.md)。工具链来源、许可证与固定校验值见 [Swift 组件说明](../native/swift-support/README.md)。
