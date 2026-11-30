# TheosMake 的 OLLVM 移植

此目录是独立混淆编译器的 OLLVM 部分，目标是原生 Windows x64 主机编译 iOS arm64 / arm64e。它提供真正的 LLVM IR 变换，不仅注册命令行选项；不修改 CPU 稳定版，不依赖 WSL、Linux、MSYS 或 Cygwin。

## 来源与接口

原始算法来源于 [Obfuscator-LLVM 的 llvm-4.0 分支](https://github.com/obfuscator-llvm/obfuscator/tree/42f732c274e7cf9d7ddf2097bfc181de7587147e)，固定提交 `42f732c274e7cf9d7ddf2097bfc181de7587147e`。保留 `LICENSE-OBFUSCATOR.TXT`、`LLVM-LICENSE.TXT` 及原始源文件供审阅，`sources.lock.json` 记录来源与哈希。

同时审查了 [DreamSoule/ollvm17](https://github.com/DreamSoule/ollvm17/tree/b58debfd7f62c55f0a83ce975527f378b145ad6a) 的新 PM 接入方式，固定提交 `b58debfd7f62c55f0a83ce975527f378b145ad6a`。此目录采用原版 OLLVM 算法的独立 LLVM 19 适配实现，不宣称逐行复现该移植版或完整支持它的所有功能。

`TheosOLLVM.cpp` 只依赖匹配的 LLVM 19 头文件和库。接口是：

```cpp
#include "TheosOLLVM.h"
llvm::registerTheosOLLVM(PB); // PB 是 llvm::PassBuilder
```

O0 使用 pipeline-start 扩展点；O1/O2/O3/Os/Oz 使用 optimizer-last 扩展点，减少后续优化消除混淆的情况。Pass 声明为 required，在 O0 的 optnone 函数中也执行。可用独立 IR driver 的 `theos-ollvm` 管线做变换验证。当前验证不覆盖 LTO/ThinLTO。

## 使用方式

在集成此模块的独立 Clang 中：

```make
MyTweak_CFLAGS += -mllvm -fla -mllvm -bcf -mllvm -sub
# 可选：实际变换计数和跳过原因
MyTweak_CFLAGS += -mllvm -ollvm-report
```

| 选项 | 行为 |
| --- | --- |
| `-fla` | 控制流平坦化：唯一随机 case、栈上状态和分发循环，包含 switch 支持 |
| `-bcf` | 虚假控制流：克隆块、恒真不透明谓词和永不执行的 junk store |
| `-bcf_prob=30` | 每轮候选基本块选择概率，允许 1 至 100，默认 30 |
| `-bcf_loop=1` | 虚假控制流轮数，允许 1 至 8 |
| `-sub` | 标量整数 add/sub/and/or/xor 的等价指令替换 |
| `-sub_loop=1` | 替换轮数，允许 1 至 8 |
| `-ollvm-seed=1952998767` | 可复现的函数级随机种子，默认 0x7468656f；不是密码学随机 |
| `-ollvm-report` | 打印真实 fla 函数数、bcf 块数、sub 指令数、CFG 跳过原因 |
| `-ollvm-verify` | 每次变换后验证 LLVM IR，默认开启；失败立即退出 |

每个函数可使用空格分隔、完整词匹配的注解。禁止选项优先，支持多个 annotate 属性：

```cpp
__attribute__((annotate("fla bcf sub"))) int protected_function(int x);
__attribute__((annotate("nofla nobcf nosub"))) int keep_function(int x);
```

注解可在全局开关关闭时单独启用对应函数。变换顺序是 bcf → fla → sub。无命令行开关、无正向注解时不会改变函数 IR。

## 正确性处理与范围

修改控制流前，使用 LLVM 官方 `DemotePHIToStack` / `DemoteRegToStack` 处理 PHI 和跨块 SSA，不访问 LLVM 的私有基本块列表。平坦化为 switch 生成无碰撞的 32 位 case；条件跳转和原 switch 转换为状态选择，return/unreachable 保留。

BCF 使用一次 volatile 读取 x 以及模 2^32 的 `x*(x-1)&1 == 0`，运算不带 nsw/nuw。谓词对所有 32 位输入恒真。假分支含 private volatile junk store，防止优化后端把完全相同的真假块合并；该写入在有效执行中不会运行。指令替换不复制 nowrap/exact 属性，仅使用模整数运算，保留原始程序有定义的行为。

发生 BCF 后，保守清除模块内已定义函数和相应调用点的 Memory / NoSync / Speculatable 推断摘要，避免插入全局 volatile 访问后仍错误地宣称 memory(none)。不清除 ABI、调用约定、PAC 或目标属性；明确禁用混淆的函数保留指令/CFG，但摘要属性可能因此变弱。

fla/bcf 对以下情况跳过并可报告原因：异常处理 / invoke、间接控制流、address-taken 基本块、非静态或非入口 alloca、token 值、musttail、returns_twice、convergent、noduplicate、naked。跳过的函数仍可执行适用的标量整数 sub。浮点及向量替换、字符串加密、间接调用等功能不在当前移植范围内。

混淆会增加编译耗时、代码体积和运行开销，特别是多轮 CFG 变换；此功能面向独立选择使用，不属于 CPU 编译提速。没有抗逆向强度认证。

## 已完成验证

`reports/validation.json` 是本次完整记录，固定输入哈希并记录每条命令、退出码、产物哈希和结果：

- 32 次 Windows x64 原生可执行程序运行：前端 O0/O1 × 8 种开关/种子/轮数组合 × 后端 O0/O2。
- 每次比较 65,538 组输入，总计 **2,097,216** 次比较，均与显式禁用混淆的 reference 一致；包含循环、switch、PHI 和多出口。
- 验证单独 fla/bcf/sub 和组合均有实际计数；关闭全部开关时函数指令/CFG不变。
- 检查优化后端的汇编仍含 BCF 假分支中的 volatile store。
- arm64 / arm64e × iOS 14/15/16 × 后端 O0/O2，共 12 项 LLVM verifier + Mach-O 代码生成通过，包含 C++ 异常、变长数组跳过和函数注解。
- 正向函数注解在未启用全局开关时也实际生效；反向注解保留函数指令和 CFG。

这些 iOS 项目尚未在真机运行；LLVM 验证和原生 Windows 执行不能替代 iPhone 验证。矩阵中记录的架构兼容结论止于代码生成。

## 重建验证工具

`Build-IRDriver.ps1` 仅编译此目录的两个 C++ 文件，并链接已有 LLVM 19 静态库，不触发 LLVM 全量构建。默认输出到 `.work/obfuscation/ollvm/rebuilt-driver`。编译器整体接入由上级 `Build-Obfuscation.ps1` 完成。

```powershell
./development/obfuscation-v0.1.0/ollvm/Build-IRDriver.ps1
```

`Validate-OLLVM.py` 默认读取 `.work/obfuscation/ollvm/ollvm-ir.exe` 和 `.work/llvm-cpu-arm64e/build/bin/clang.exe`，在时间戳目录记录全部日志，不覆盖旧证据。运行耗时较短，但仍应通过项目的 `Invoke-CpuWindow.ps1` 串行占用研究测试窗口。独立driver用于 pass 验证，最终集成编译器的 Makefile/链接测试由总体验证另外执行。
