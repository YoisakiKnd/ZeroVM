<!-- SPDX-License-Identifier: GPL-2.0-or-later -->

# M1：首次 ARM64 Linux 启动

## 当前状态

- 已选择固定验收系统：Alpine Standard 3.21.3，aarch64。
- 已提供下载、ISO 校验和启动文件提取脚本：`scripts/prepare-guest.sh`。
- 已在 macOS 上成功校验 ISO 并提取 `Image` 与 `initramfs`，提取文件的 SHA-256 记录在 `dist/guest/SHA256SUMS`。
- 已实现固定参数生成、单实例状态机、QEMU pthread 运行桥接、异常 `exit()` 拦截和有界串口日志。
- VMCore 离线测试与假 QEMU 动态库主机测试已接入 GitHub Actions。
- 参考设备型号、iOS 版本和侧载工具仍待填写。
- 首次 TCTI 真机启动尚未执行，不得将静态检查或单元测试记为真机通过。

## 准备验收系统

在 macOS 上运行：

```sh
scripts/prepare-guest.sh
```

脚本从 `scripts/guest.lock` 读取固定 URL 和 ISO SHA-256，将以下文件写入 `dist/guest/`：

- `Image`：ISO 内的 `boot/vmlinuz-lts`。
- `initramfs`：ISO 内的 `boot/initramfs-lts`。
- `SHA256SUMS`：提取后文件的校验值。
- `SOURCE.txt`：来源、版本和 ISO 校验值。

将 `Image` 和 `initramfs` 通过“文件”App 复制到 ZeroVM 的 `Guest/` 目录。M1 使用固定路径，不提供镜像管理界面。

## 固定 QEMU 配置

首个实验仅使用 TCTI IPA，采用以下等价配置：

```text
-machine virt,accel=tcg
-cpu cortex-a57
-smp 1
-m 512M
-kernel <Documents/Guest/Image>
-initrd <Documents/Guest/initramfs>
-append console=ttyAMA0 earlycon=pl011,0x09000000 rdinit=/init panic=1
-chardev file,id=zerovm_serial,path=<Documents/Logs/zerovm-serial.log>,append=off
-serial chardev:zerovm_serial
-display none
-monitor none
-no-user-config
-nodefaults
-no-reboot
```

参数由代码生成，首版不开放任意 QEMU 命令行。JIT 不在 M1 首次启动实验中启用。

## QEMU 嵌入约束

锁定版本的 `qemu_init` 会持有 BQL（Big QEMU Lock）。初始化和 `qemu_main_loop` 必须在同一条专用 pthread 上连续执行；主循环会在等待事件时自行释放锁。`qemu_cleanup` 返回前仍需持有该锁，之后再释放。

QEMU 的错误路径可能调用 `exit()`。运行桥接层需要在 QEMU pthread 中拦截该路径、通知 Swift 并退出线程，不能直接终止整个 App。QEMU 全局状态不保证可在同进程中重新初始化，因此每次 App 进程最多启动一次虚拟机；一次运行结束后必须重启 App 才能再次实验。

## 首次真机验收

参考环境：

| 项目 | 记录 |
|---|---|
| 设备与芯片 | 待填写 |
| 物理内存 | 待填写 |
| iOS 版本 | 待填写 |
| 侧载工具与版本 | 待填写 |
| IPA SHA-256 | 待填写 |
| QEMU 风味 | TCTI |
| 串口日志 SHA-256 | 待填写 |

验收步骤：

1. 安装 TCTI IPA，先通过现有 Phase 0 自检。
2. 放入固定 `Image` 和 `initramfs`，核对 `dist/guest/SHA256SUMS`。
3. 启动实验，观察状态和 `zerovm-serial.log`。
4. 预期串口出现 Linux 内核启动日志，并最终出现 Alpine 控制台提示。
5. 保存完整串口日志、App 日志、设备系统日志和 IPA 校验值。
6. 若失败，记录最后串口输出、QEMU 是否异常退出以及应用是否被系统终止。
7. 退出实验后重新启动 App，再进行下一次冷启动测试。

通过标准：串口到达 Alpine 登录或 shell 提示，UI 保持响应，App 未崩溃，日志能够解释退出原因。连续 10 次冷启动测试属于 M1 完成门禁，首次成功不等于门禁通过。

## 结果记录

| 日期 | 结果 | 证据与问题 |
|---|---|---|
| 待测试 | 尚未执行 | 本机缺少完整 Xcode/iOS SDK，且未连接参考真机；仅完成离线测试和假动态库主机测试 |
