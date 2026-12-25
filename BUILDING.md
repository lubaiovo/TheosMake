# 构建

项目包含 Windows 原生构建入口、Theos 适配脚本和 LLVM 编译器补丁。

## 构建入口

准备 Windows x64、Git、Go、Python 3 和 MinGW `windres`。

```powershell
go test ./cmd/theosmake
go vet ./cmd/theosmake
.\tools\Build-Helpers.ps1 -RuntimeDirectory C:\Build\TheosMakeBase
```

管理器 EXE 和完整环境包在 [Releases](https://github.com/lubaiovo/TheosMake/releases) 下载。

## 准备基础环境

使用 Windows-ready iPhoneOS SDK 路径，拉取 `dependencies.lock.json` 固定的依赖及 Theos 子模块：

```powershell
.\tools\Bootstrap.ps1 -SdkPath C:\SDKs\iPhoneOS16.5.sdk -RuntimeDirectory C:\Build\TheosMakeBase
.\tools\Build-Helpers.ps1 -RuntimeDirectory C:\Build\TheosMakeBase
.\tools\New-CpuRuntime.ps1 -BaseRuntimeDirectory C:\Build\TheosMakeBase -RuntimeDirectory C:\Build\TheosMakeRuntime
```

Bootstrap 下载构建工具到 `.work`、依赖包到 `.cache`，并收集原始组件许可证。安装后运行的 make、BusyBox、Perl 和 LLVM 都是 Windows 程序。

## 构建 CPU Clang 和 arm64e LLD

源版本与 SHA-256 分别记录在 `native/llvm-cpu/source.lock.json`、`native/llvm-arm64e-vptr/source.lock.json` 和 `native/arm64e-linker/source.lock.json`。下载锁定的归档后：

```powershell
python tools/Prepare-CpuSource.py C:\Build\clang-source.tar.gz C:\Build\clang\src
python tools/Supplement-CpuSource.py C:\Build\clang-source.tar.gz C:\Build\clang\src
pwsh -File native/llvm-cpu/Apply-CpuPatch.ps1 -SourceDirectory C:\Build\clang\src
pwsh -File native/llvm-arm64e-vptr/Apply-VptrPatch.ps1 -SourceDirectory C:\Build\clang\src
python tools/Prepare-Arm64eSource.py C:\Build\lld-source.tar.gz C:\Build\lld\src
```

`Build-CpuCompiler.ps1` 和 `Build-Arm64eLinker.ps1` 接收原生 CMake/Ninja、Python、MSVC 与 Windows SDK 包目录，使用 Release 配置构建。Windows SDK 包布局是 `microsoft.windows.sdk.cpp/c` 和 `microsoft.windows.sdk.cpp.x64/c`，当前脚本中的 SDK 版本为 `10.0.26100.0`。

```powershell
.\tools\Build-CpuCompiler.ps1 -WorkDirectory C:\Build\clang -NativeToolsDirectory C:\Tools\bin -WindowsSdkPackages C:\Build\sdk-packages -PythonExecutable C:\Python\python.exe -MsvcDirectory C:\Tools\MSVC -Jobs 8
.\tools\Build-Arm64eLinker.ps1 -WorkDirectory C:\Build\lld -NativeToolsDirectory C:\Tools\bin -WindowsSdkPackages C:\Build\sdk-packages -PythonExecutable C:\Python\python.exe -MsvcDirectory C:\Tools\MSVC -Jobs 8

$clangHash=(Get-FileHash C:\Build\clang\build\bin\clang.exe).Hash
$lldHash=(Get-FileHash C:\Build\lld\build-native\bin\lld.exe).Hash
.\tools\Set-CpuCompiler.ps1 -RuntimeDirectory C:\Build\TheosMakeRuntime -Compiler C:\Build\clang\build\bin\clang.exe -ExpectedSHA256 $clangHash
.\tools\Set-Arm64eLinker.ps1 -RuntimeDirectory C:\Build\TheosMakeRuntime -Linker C:\Build\lld\build-native\bin\lld.exe -ExpectedSHA256 $lldHash
```

CPU 优化源码包含在 `native/llvm-cpu`。常量 C++ vptr 认证变更包含在 `native/llvm-arm64e-vptr`。arm64e LLD 使用固定上游快照，未添加本地源码修改。

## 构建混淆编译器

Release 的 `TheosMake-Obfuscation-0.2.0-source.zip` 包含当前编译器所用的 LLVM/Clang 构建源、CPU/PAC 修复、两套混淆 pass、许可证、SHA-256 清单及构建脚本。解压后在配置好 MSVC 和 Windows SDK 的环境中运行 `Build-Compiler.ps1`，可使用普通 CMake/Ninja 构建；不需要预先存在的 LLVM 静态库。

已有固定 CPU/PAC LLVM19 构建时，也可使用 `native/obfuscation/Build-Obfuscation.ps1` 进行隔离链接。该脚本复用固定 LLVM 库，只编译新的 BackendUtil 和两套 pass。可选扩展包独立于标准离线载荷发布，使用方式见 `native/obfuscation/README.md`。

## 准备 Swift 工具链

Swift 版本、官方 Windows 下载地址与校验值记录在 `native/swift-support/toolchain.lock.json`。下载对应的 Swift 6.1.2 EXE 后，使用 7-Zip 提取编译器和主机运行库：

```powershell
.\tools\Expand-SwiftBundle.ps1 -Bundle C:\Downloads\swift-6.1.2-RELEASE-windows10.exe -Destination C:\Build\Swift -SevenZip 'C:\Program Files\7-Zip\7z.exe'
.\tools\Set-SwiftToolchain.ps1 -RuntimeDirectory C:\Build\TheosMakeRuntime -SwiftSdkDirectory C:\Build\Swift\sdk
```

提取脚本校验完整下载文件和内部 CAB，读取 MSI 文件表恢复目录结构。安装脚本复制工具链、嵌入 UTF-8 清单，添加原生 Swift 辅助程序和 Theos 规则，并更新运行环境文件清单。请先运行 `Build-Helpers.ps1`，确保环境中使用当前源码编译的辅助程序。

Swift 使用随环境携带的 iPhoneOS SDK；默认目标是 iOS 14.0，支持 arm64 和 arm64e。架构由工程的 `ARCHS` 指定。

## 打包

先提交源码并运行 `Build-Helpers.ps1`，再以上一个版本解压后的环境 ZIP 为基础打包：

```powershell
python tools/Package-Release.py --base C:\Build\TheosMake-Runtime-0.2.2 --version 0.2.3 --output C:\Build\release-0.2.3
```

脚本先按清单核对基础包，只读不改；随后换入当前的辅助程序、安装脚本和 Theos 规则，生成运行环境 ZIP、独立的 Swift 组件 ZIP，以及记录大小、SHA-256 和源码提交的 `release.json`。源码未提交、辅助程序版本不符或早于源码时会拒绝打包。

## 验证

```powershell
.\tools\Test-Integration.ps1 -RuntimeDirectory C:\Build\TheosMakeRuntime -GoExecutable C:\Go\bin\go.exe
.\tools\Test-MakeSpeed.ps1 -RuntimeDirectory C:\Build\TheosMakeRuntime
.\tools\Test-IpaPackage.ps1 -RuntimeDirectory C:\Build\TheosMakeRuntime
python tools/Test-Swift.py --runtime C:\Build\TheosMakeRuntime --output C:\Build\SwiftTests
```

各集成脚本支持独立输出目录，参数以脚本开头的 `param` 为准。

Swift 矩阵覆盖动态库、工具、应用、Logos 混编、两种架构、中文路径、增量编译、错误恢复、DEB 和 IPA。已安装混淆扩展时可添加 `--with-obfuscation`，验证 Swift 与 Hikari / OLLVM 编译的 C / Objective-C 文件共同链接。测试用库写入独立输出目录。
