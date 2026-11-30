# TheosMake 0.2.0：可选混淆编译器

Windows x64 原生 Clang 19，支持 arm64、iOS 14+ arm64e。标准 Clang 保留；Hikari 和 OLLVM 共用一个扩展包，通过不同选项启用各自的真实 LLVM pass。

## 使用

在 TheosMake 管理器的「编译器」页面选择 Hikari 或 OLLVM，点击「安装 / 启用」。扩展从 GitHub Release 下载，管理器负责版本检查和切换。

项目内选择：

```cmd
make THEOSMAKE_COMPILER=hikari
make THEOSMAKE_COMPILER=ollvm
make THEOSMAKE_COMPILER=standard
```

也可在 Makefile 的 `include common.mk` 之前设置 `THEOSMAKE_COMPILER = ollvm`。

设置默认：

```cmd
theosmake compiler hikari
theosmake compiler ollvm
theosmake compiler standard
```

各编译器使用独立对象目录，切换后不需要删除其他编译器的缓存。相同编译器的参数变更仍按 Theos 常规规则处理；修改混淆选项后可执行 `make clean`。

## 功能

| 编译器 | 默认功能 | 其他已实现选项 |
| --- | --- | --- |
| Hikari 移植版 | 普通 C 字符串加密、符合条件的直接调用包装 | 基本块拆分、间接分支；`-mllvm -enable-allobf` 启用四项 |
| OLLVM 移植版 | 控制流平坦化 `fla`、虚假控制流 `bcf`、整数指令替换 `sub` | 概率、轮数、随机种子及函数注解 |

例如在 Makefile 中添加：

```make
ADDITIONAL_CFLAGS += -mllvm -ollvm-report
# Hikari 全开：ADDITIONAL_CFLAGS += -mllvm -enable-allobf
```

Hikari 的 ObjC/CFString 元数据不做字符串加密；涉及异常展开的函数保留原控制流。OLLVM 对无法安全变换的 CFG 跳过 fla/bcf，仍可处理符合条件的整数指令。具体选项、函数注解及来源见 [Hikari](hikari/SOURCE.md) 和 [OLLVM](ollvm/README.md)。

## 构建和验证

`Build-Obfuscation.ps1` 在现有固定 LLVM 19 CPU/PAC 构建的静态库上链接独立编译器，不修改标准工具链。完整源码包另附普通 CMake 构建脚本；包含当前构建使用的 LLVM/Clang 源、CPU 优化、arm64e 常量 vptr 修复及两套 pass。

`Validate-Theos.py` 验证两套混淆、双架构、iOS 14/15、rootful/rootless 的链接、签名、DEB 及缓存切换；`Validate-Packages.py` 验证 Logos、工具、应用及 IPA。Hikari 与 OLLVM 各自还包含原生 Windows 语义、异常、多线程、LLVM verifier 和 PAC 元数据测试。当前验证范围包含本机编译、链接、签名与打包，尚无 iPhone 实机执行结果。

Hikari 编译器组件保留上游 AGPLv3 及其例外条款，普通用户编译输出适用其输出例外。LLVM、OLLVM 和 TheosMake 原有代码分别保留各自许可；详见各组件目录。
