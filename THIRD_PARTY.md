# 第三方组件

仓库中的原创 Go 和适配代码采用根目录 LICENSE。上游源码、补丁中的上游部分和运行时组件保留各自许可。

| 组件 | 版本 / 来源 | 许可与源码 |
| --- | --- | --- |
| Theos、Logos、NIC 及子模块 | Theos `8167f59de02fd32cf45b16bfcb1330dfa5c9974c`，子模块由父仓库固定 | [Theos](https://github.com/theos/theos/tree/8167f59de02fd32cf45b16bfcb1330dfa5c9974c)，GPL-3.0；各子模块许可证收录在 `third_party/component-licenses/theos` |
| GNU Make | 4.4.1 | GPL-3.0；归档 URL 与 SHA-256 在 `dependencies.lock.json`，Windows 适配源码在 `native/make`、构建脚本在 `tools/Build-NativeMake.ps1` |
| BusyBox-w32 | w64devkit 2.11.0 固定的版本 | GPL-2.0；配置、补丁及准确下载版本见 `third_party/component-licenses/w64devkit-build` |
| CPU Clang / LLVM | L1ghtmann LLVM fork `d2c98bfaf312d5301b91854992ccf64e9fbb3a0d` | Apache-2.0 WITH LLVM-exception；归档固定在 `native/llvm-cpu/source.lock.json`，本地变更在 `native/llvm-cpu` 与 `native/llvm-arm64e-vptr` |
| Hikari 编译器组件 | Core `077f07964aa5cbdaf4efaa48ed5d7939596d9a0c`，TheosMake LLVM19 移植 | 上游 AGPLv3 及其输出例外，许可原文与源码见 `native/obfuscation/hikari`；包含该组件的扩展编译器保留这些条款 |
| OLLVM 编译器组件 | obfuscator-llvm `42f732c274e7cf9d7ddf2097bfc181de7587147e`，TheosMake LLVM19 移植 | HEIG-VD / LLVM NCSA 许可；来源和原文见 `native/obfuscation/ollvm` |
| arm64e LLD | LLVM `964c17a1ac3e06c843470dcaf1a14becc2e4d735` | Apache-2.0 WITH LLVM-exception；固定版本及归档校验见 `native/arm64e-linker/source.lock.json` |
| ldid / OpenSSL / 原始 LLVM 工具 | Leeksov theos-windows v1.0.0 原生工具包 | ldid AGPL-3.0；OpenSSL Apache-2.0；LLVM Apache-2.0 WITH LLVM-exception。包来源与校验在 `dependencies.lock.json`；[工具包项目](https://github.com/Leeksov/theos-windows) |
| Strawberry Perl | 5.42.3.1 x64 portable | Perl Artistic / GPL 双许可；随包组件许可证保留在 `third_party/component-licenses/strawberry-perl` |
| tugz zip | 1.3.0 | Public domain / Unlicense；准确源归档、SHA-256 和构建来源在 `third_party/native-zip/provenance.json` |
| Go runtime | Go 构建工具链 | BSD-3-Clause；`third_party/component-licenses/Go.txt` |
| howett.net/plist | v1.0.1 | MIT；`third_party/component-licenses/howett.net-plist.txt` |
| MinGW-w64 runtime | w64devkit x64 运行时 | 许可见 `third_party/component-licenses/COPYING.MinGW-w64-runtime.txt` |
| Microsoft VC x64 Redistributable | 微软官方原版依赖安装包 | [微软下载页](https://learn.microsoft.com/en-us/cpp/windows/latest-supported-vc-redist)，原始签名随包保留 |
| iPhoneOS SDK | 安装包所选 SDK | Apple SDK，独立于本项目源码许可 |
| Swift Windows 工具链及 Dispatch API notes | Swift 6.1.2；API notes 固定提交和哈希见 `native/swift-support/toolchain.lock.json` | Swift Apache-2.0 / Runtime Library Exception，原文与集成说明位于 `native/swift-support`；仅用于隔离 Swift 候选版 |

上游许可原文位于 `third_party/licenses` 和 `third_party/component-licenses`。依赖下载地址及校验值由源码锁文件和 `dependencies.lock.json` 记录。运行时构建会把对应许可复制到安装目录的 `licenses`。
