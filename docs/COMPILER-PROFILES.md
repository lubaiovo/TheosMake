# 编译器切换

标准 Clang 保留在 `toolchain/windows/iphone/bin`。Hikari 和 OLLVM 的真实 pass
静态链接在扩展 Clang 中，放在 `toolchains/obfuscation/bin/clang.exe`；两种模式
共用这个文件，各自启用对应的 pass。SDK、Clang 19 资源头文件和 arm64e 链接器
继续使用标准环境中的文件。

在 CMD 中为一次构建选择模式：

```cmd
make THEOSMAKE_COMPILER=hikari
make THEOSMAKE_COMPILER=ollvm
make THEOSMAKE_COMPILER=standard
```

也可在项目 Makefile 的 `include $(THEOS)/makefiles/common.mk` **之前**写：

```make
THEOSMAKE_COMPILER = hikari
ARCHS = arm64 arm64e
TARGET = iphone:clang:latest:14.0
include $(THEOS)/makefiles/common.mk
```

保存默认模式或查看当前模式：

```cmd
theosmake compiler hikari
theosmake compiler
theosmake compiler standard
```

优先级遵循 GNU Make：命令行变量高于项目 Makefile，项目 Makefile 高于环境变量，
环境变量高于保存的默认值。`make -e` 按 GNU Make 自身规则让环境变量优先。
临时环境选择可使用 `set THEOSMAKE_COMPILER=ollvm`；用 `set THEOSMAKE_COMPILER=`
清除。无配置时使用 `standard`。

默认 OLLVM 参数为 `-mllvm -fla -mllvm -bcf -mllvm -sub`，Hikari 为
`-mllvm -hikari`。它们只注入需要 IR 代码生成的命令，查询、预处理和纯链接
使用对应的驱动但不添加混淆 pass 参数。显式指定的同名 LLVM 参数会保留，
例如 `-mllvm -bcf=false` 可以关闭 OLLVM 默认的该项。

新环境按模式隔离对象目录，例如 `.theos/obj/theosmake-hikari/arm64e`，切换
模式会重新生成该模式的对象，不复用另一模式的旧对象。用户自定义的
`THEOS_OBJ_DIR_NAME` 前缀仍保留。修改混淆参数或更新扩展编译器后请执行
`make clean` 再编译，因为同一模式内任意 CFLAGS 变动不由这个目录机制追踪。

默认值单独保存在用户 TheosMake 配置目录的 `compiler.json`，不会改写
CPU 并行任务数使用的 `settings.json`。`THEOSMAKE_SETTINGS` 自定义路径时，
`compiler.json` 放在同一个目录，便于隔离测试。

环境打包时在 CPU 运行时补丁之后运行：

```powershell
.\tools\Patch-ObfuscationRuntime.ps1 -RuntimeDirectory C:\path\to\candidate
```

该脚本用于支持扩展编译器的运行环境。
