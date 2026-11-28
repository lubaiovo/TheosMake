# 构建

项目由 Windows 原生构建入口、Theos 适配脚本、LLVM 补丁和安装器组成。

## 构建入口与安装器

准备 Windows x64、Git、Go、Python 3 和 MinGW `windres`。

```powershell
go test ./cmd/theosmake
go build -trimpath -ldflags '-s -w' -o build/theosmake.exe ./cmd/theosmake
go build -trimpath -ldflags '-s -w -H windowsgui' -o build/theosmake-settings.exe ./cmd/theosmake

cd installer
go test ./...
go vet ./...
go build -trimpath -ldflags '-s -w -H windowsgui' -o ../build/setup-ui.exe .
cd ..
```

`setup-ui.exe` 是安装器界面壳。完整 EXE 由后面的离线打包步骤生成。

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

## 生成完整 EXE

取得微软 VC x64 Redistributable 后，用已验证的 runtime 制作 ZIP 载荷：

```powershell
python installer/payload-tools/Build-Payload.py --runtime C:\Build\TheosMakeRuntime --source . --vc-redist C:\Build\vc_redist.x64.exe --stage C:\Build\Payload --output C:\Build\payload.zip
.\installer\Build.ps1 -Payload C:\Build\payload.zip -GoExecutable C:\Go\bin\go.exe -PythonExecutable C:\Python\python.exe -WindresExecutable C:\Tools\bin\windres.exe
```

输出目录为 `dist/installer-v0.1.0/release`。安装器含启动检测、文件校验、解压、事务安装、环境登记和编译设置。默认不创建桌面图标。

## 验证

```powershell
.\tools\Test-Integration.ps1 -RuntimeDirectory C:\Build\TheosMakeRuntime -GoExecutable C:\Go\bin\go.exe
.\tools\Test-IpaPackage.ps1 -RuntimeDirectory C:\Build\TheosMakeRuntime
.\installer\payload-tools\Test-Registration.ps1 -FixtureDirectory C:\Build\RegistrationTest
```

各集成脚本支持独立输出目录，参数以脚本开头的 `param` 为准。
