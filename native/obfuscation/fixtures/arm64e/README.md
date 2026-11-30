# arm64e 构建验证样例

本目录使用普通 `tweak.mk`，不替换编译或链接规则。`Validate-Arm64e.ps1` 将它复制到全新的证据目录，分别以 arm64e 与 arm64＋arm64e、iOS 14 与 15、rootful 与 rootless 构建和打包，共 8 种组合。

三个源文件覆盖可变函数指针、C++ 虚函数、Objective-C 类与消息、捕获局部变量的 Block，以及实际 `libroot_dyn_get_root_prefix`、`libroot_dyn_get_jbroot_prefix`、`libroot_dyn_get_boot_uuid` 调用。后者必须从对应 ABI 的 libroot 静态库解析，不能只凭链接参数中出现 `-lroot` 判定通过。

验证器检查对象与最终产物的 subtype：arm64e 必须为 `0x80000002`，普通 arm64 必须为 `0`。arm64e 的 chained fixups 在 iOS 14 必须使用格式 1，在 iOS 15 必须使用格式 12。还会检查每个最终架构的签名页、双架构合并、实际 DEB 的路径和控制信息，以及再次 make 不重编译对象。

这是宿主机静态验证。它不执行 iOS 代码，不证明实体设备上的 dyld、PAC 或越狱环境兼容性。不要把 arm64 产物改头伪装成 arm64e。
