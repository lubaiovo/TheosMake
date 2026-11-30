# 0.3.0

管理器 0.3.0，运行环境 0.2.0。

- 管理器约 7.6 MB，运行环境与编译器扩展按需从 GitHub 下载。
- 环境、编译器、构建设置分为三个页面。
- 支持管理器自身更新、环境更新与云端界面刷新。
- 首次启动取得有效云端界面后进入主页，后续启动使用缓存并检查更新。
- Hikari / OLLVM 支持 arm64 和 iOS 14+ arm64e。

## 验证

- 完整环境包：19,955 个条目，安装与环境自检通过。
- Hikari / OLLVM：连续安装、切换及两种架构的实际代码生成通过。
- 管理器：首次加载、界面更新、并行任务数设置、自更新替换及重启通过。
- 原生构建入口测试、管理器测试和 go vet 通过。

[下载管理器](https://github.com/lubaiovo/TheosMake/releases/download/v0.3.0/TheosMake-Manager-0.3.0.exe) · [运行环境](https://github.com/lubaiovo/TheosMake/releases/tag/v0.2.0)