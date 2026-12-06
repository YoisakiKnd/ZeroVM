<!-- SPDX-License-Identifier: GPL-2.0-or-later -->

# ZeroVM Phase 0

ZeroVM 的第一阶段提供 iOS 16.0+ ARM64 单应用自检页和 GitHub Actions 构建。每种风味的 IPA 只包含一个 QEMU 二进制。项目文件由 XcodeGen 从 `project.yml` 生成。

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
2. 检查实时可用内存和物理占用是否有读数，前台每两秒刷新一次。检查 QEMU 载入与三个入口点是否通过。
3. 「打开 StikDebug」使用当前 App 的 bundle ID 和 PID 发起调试器附加。可以在设备上观察附加状态，并把接入结果记录到日志。
4. 检查签名代码对照结果为 `42`，可查看调用耗时。在「文件」App 的 ZeroVM 目录验证 `Logs/zerovm-latest.log`，并验证 App 内复制按钮。

256 MiB TXM JIT 执行门禁仍为未满足。签名代码对照只验证常规原生 C 调用。自检阶段只加载 QEMU 并解析入口点，尚未启动客户机。未来启动 TCTI 风味时需要锁定 `-smp 1`。原生 TCG 的 Split-W^X 启动参数为 `-accel tcg,thread=multi,tb-size=256,split-wx=on`。

## Alpine TCTI 启动试验

运行 `scripts/prepare-alpine-smoke.sh` 可用 Alpine 3.23.8 官方 ARM64 源文件生成 `dist/AlpineSmoke`。脚本校验内核和最小根文件系统的 SHA-256。将生成的文件夹放到 iPhone 的「文件」里。

用 `tcti` 风味打开 ZeroVM，进入「Alpine 串口启动测试」并点击「启动临时 Alpine」。ZeroVM 会读取自身文稿或 LiveContainer 文稿中的 `AlpineSmoke`，也可以点「手动选择启动文件夹」。QEMU 以单核和 256 MiB RAM 启动，内核与临时根文件系统从内存运行。看到 PL011 shell 后可输入 `uname -m`，预期返回 `aarch64`。执行 `exit` 后客户机关机。

本试验的文件变更只存在于客机内存中。再次启动客户机需要重新启动 ZeroVM。

## Alpine 持久磁盘试验

在 Mac 或 Linux 上准备 `mke2fs`、`qemu-img` 和 `unsquashfs`，运行 `scripts/prepare-alpine-smoke.sh --persistent` 生成 `dist/AlpinePersistent`。三个工具只在准备启动文件时使用。脚本保留已有的 `alpine-data.qcow2`。

将文件夹复制到 ZeroVM 或 LiveContainer 的文稿目录，然后在 TCTI 的启动测试页点击「启动持久 Alpine」。客户机把 256 MiB ext4 数据盘挂载到 `/mnt/data`，并将该目录设为 shell 的起始目录。将文件写到该目录，执行 `exit` 正常关机，重新打开 ZeroVM 启动持久 Alpine 后读取原文件。系统其余部分仍从临时根文件系统启动。

## Alpine 持久系统盘试验

使用相同的准备工具运行 `scripts/prepare-alpine-smoke.sh --system`，将生成的 `dist/AlpineSystem` 放到 ZeroVM 或 LiveContainer 的文稿目录，从 TCTI 启动测试页点击「启动 Alpine 系统盘」。首次启动时，客户机把 Alpine 根文件系统写入 512 MiB ext4 磁盘 `alpine-system.qcow2`。此后启动会复用同一根文件系统。重新生成引导文件时，脚本保留已有的系统盘。

在串口中运行 `echo zerovm-system > /etc/zerovm-test.conf`，再运行 `exit` 并等待客户机关机。重新打开 ZeroVM 并启动同一系统盘，运行 `cat /etc/zerovm-test.conf`，应返回 `zerovm-system`。

## Alpine 客户机联网试验

运行 `scripts/prepare-alpine-smoke.sh --system-network`，把生成的 `initramfs-network.cpio.gz` 加到 iPhone 上的 `AlpineSystem`。首次准备该文件夹时同时复制 `Image` 和 `alpine-system.qcow2`。两个系统盘启动入口共用同一 qcow2 磁盘。

在 TCTI 启动测试页点「启动 Alpine 系统盘并联网」。QEMU 为 VirtIO 网卡提供 IPv4 用户态 NAT，Alpine 使用 DHCP 配置地址、默认路由和 DNS。看到串口显示 `IPv4 DHCP lease configured.` 后，运行 `wget -q -O /dev/null https://example.com/ && echo HTTPS-OK` 验证 DNS 和出站 HTTPS。

## 从应用内关闭 Alpine

使用当前脚本生成系统盘引导文件后，系统盘启动页会在串口就绪时显示「关闭 Alpine」。点击后，客户机结束运行中的命令，刷新系统盘，以只读方式重新挂载根文件系统，然后关机。等状态显示「Alpine 已退出」再关闭应用。串口命令 `exit` 也可正常关机。

自研源码使用 GPL-2.0-or-later。上游库保留各自许可，见 `LICENSE` 和 IPA 内的 `Notices/`。
