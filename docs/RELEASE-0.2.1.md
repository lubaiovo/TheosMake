# 运行环境 0.2.1

新增 Swift 6.1.2 Windows 原生工具链，支持 arm64 和 iOS 14+ arm64e。Theos 工程在 Makefile 中添加 `.swift` 文件后，可直接使用 `make` 编译。

- 支持 Swift 标准库、Foundation、UIKit，以及 Swift 与 C / Objective-C 互调。
- 支持 Swift 动态库、命令行工具、UIKit 应用和 Logos + Swift tweak。
- 支持中文源文件、带空格工程路径、增量编译、桥接头更新和编译错误恢复。
- 支持 rootful / rootless DEB、IPA 打包及签名。
- 保留 Hikari / OLLVM 扩展，用于混合工程中的 C / Objective-C 源文件。
- 安装和构建入口自动准备工作目录。

30 项发行包编译与产物检查通过，独立安装和文件完整性验证通过。iPhone 真机运行尚待验证。

已有管理器用户点击 **更新环境**。管理器版本保持 0.3.0。

[下载管理器](https://github.com/lubaiovo/TheosMake/releases/download/v0.3.0/TheosMake-Manager-0.3.0.exe) · [Swift 使用说明](SWIFT.md) · [Swift tweak 示例](../examples/swift-tweak)
