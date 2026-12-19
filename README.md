<!-- SPDX-License-Identifier: GPL-2.0-or-later -->

# ZeroVM

ZeroVM 面向 iOS 16.0+ ARM64。当前仓库包含 Phase 0 单应用自检、GitHub Actions 构建，以及正在开发的 M1 Linux 启动实验。每种风味的 IPA 只包含一个 QEMU 二进制。项目文件由 XcodeGen 从 `project.yml` 生成。

M1 已加入固定参数生成、QEMU 专用线程、退出拦截和串口日志界面，但**尚未通过真机 Linux 引导验收**。详细约束和验收记录见 `Documentation/M1-bringup.md`。

## M1 启动实验准备

1. 在 macOS 上运行 `scripts/prepare-guest.sh`，下载并校验固定 Alpine 3.21.3 ARM64 ISO，提取 `Image` 与 `initramfs`。
2. 将这两个文件通过“文件”App 复制到 ZeroVM 的 `Guest/` 目录。
3. 使用 TCTI IPA，在 M1 区域启动实验并查看串口输出。JIT IPA 只保留自检，不开放 M1 启动。
4. 每个 App 进程最多启动一次 QEMU；运行结束后须重启 App。当前文件型串口后端只验证输出，尚不支持终端输入。QEMU 自身输出保存在 `Documents/Logs/zerovm-qemu-output.log`，界面可复制包含设备、状态、QEMU 输出、串口和 App 日志的完整测试报告。

## 云端构建

把本目录作为 ZeroVM GitHub 仓库的根目录。GitHub 只加载该仓库根目录的 `.github/workflows/`。在 Actions 手动运行 **Build ZeroVM Phase 0 IPA**，可填写侧载所用的 bundle ID。流水线先运行 Linux 许可证门禁，然后在 macOS Runner 上交叉编译并审计两个核心，再打包各自的 IPA。

- `zerovm-core-ios-arm64-jit` 和 `zerovm-core-ios-arm64-tcti` 提供 QEMU 动态库、审计报告和版权声明。JIT 风味是 QEMU 原生 TCG，TCTI 风味为线程化解释器。
- `zerovm-ipa-jit` 和 `zerovm-ipa-tcti` 提供 IPA 和 SHA-256 文件。两者默认使用同一个 bundle ID。
- `zerovm-corresponding-source` 包含对应的项目源码、构建配置、设备配置和经过 SHA-256 校验的上游归档。分发二进制时一并提供对应源码和随包许可证。
- 构建失败时可下载该风味的构建日志。**Build ZeroVM iOS core** 可独立运行。

QEMU 使用 `utmapp/qemu` 的固定发布包 `v10.0.12-utm`。五个核心依赖和实际使用的传递依赖见 `scripts/sources.lock`。GVDB 随 GLib 发布包提供。libucontext 使用原仓库的简短宽松许可证，随包提供原文。libffi 使用上游 Autotools，与 Meson 依赖共用 iOS 目标编译器和 SDK。QEMU 核心构建要求检测到 Darwin 的 `pthread_fchdir_np`，并检查导出、架构、部署版本和载入依赖。

iOS IPA 将唯一的 QEMU dylib 封装为内嵌框架，由 App 显式加载。框架具备 bundle 元数据，签名配置只由主应用使用。占位签名内嵌 `get-task-allow` 与 `com.apple.developer.kernel.increased-memory-limit`，实际安装使用侧载工具重签。最终有效签名和内存额度取决于侧载工具、设备和配置。

## 真机自检

1. 侧载其中一个 IPA 后启动 ZeroVM。确认风味与下载的 IPA 一致，到「设备与签名」核对签名中的权限。独立安装时，自检页从主二进制读取嵌入的 XML 权限。容器内运行时，自检页标记权限由宿主签名决定。设备日志会记录 QEMU 风味和运行环境。
2. 检查实时可用内存和物理占用是否有读数，前台每两秒刷新一次。检查 QEMU 载入与 M1 所需入口点是否通过。
3. 「打开 StikDebug」使用当前 App 的 bundle ID 和 PID 发起调试器附加。可以在设备上观察附加状态，并把接入结果记录到日志。
4. 检查签名代码对照结果为 `42`，可查看调用耗时。在「文件」App 的 ZeroVM 目录验证 `Logs/zerovm-latest.log`，并验证 App 内复制按钮。

256 MiB TXM JIT 执行门禁仍为未满足。签名代码对照只验证常规原生 C 调用。Phase 0 自检只加载 QEMU 并解析入口点；M1 启动实验另行调用 QEMU，但尚未完成真机引导验收。启动 TCTI 风味时使用 `-smp 1`。原生 TCG 的 Split-W^X 启动参数为 `-accel tcg,thread=multi,tb-size=256,split-wx=on`，留待后续 JIT 阶段验证。

自研源码使用 GPL-2.0-or-later。上游库保留各自许可，见 `LICENSE` 和 IPA 内的 `Notices/`。
