// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import SwiftUI

@MainActor
final class VirtualMachineController: ObservableObject {
    @Published private(set) var machine = VirtualMachineStateMachine()
    @Published private(set) var serialText = ""
    @Published private(set) var qemuOutputText = ""
    @Published private(set) var lastError: String?

    private let runtime: QEMUControlling
    private let log: PhaseZeroLog
    private let fileManager = FileManager.default
    private let serialURL = URL.documentsDirectory
        .appendingPathComponent("Logs", isDirectory: true)
        .appendingPathComponent("zerovm-serial.log")
    private let qemuOutputURL = URL.documentsDirectory
        .appendingPathComponent("Logs", isDirectory: true)
        .appendingPathComponent("zerovm-qemu-output.log")
    private var serialBuffer = BoundedTextBuffer()
    private var qemuOutputBuffer = BoundedTextBuffer()
    private var serialOffset: UInt64 = 0
    private var qemuOutputOffset: UInt64 = 0
    private var serialTask: Task<Void, Never>?
    private var previousLogErrors = [URL: String]()

    init(runtime: QEMUControlling = QEMUBridge(), log: PhaseZeroLog) {
        self.runtime = runtime
        self.log = log
        let guest = URL.documentsDirectory.appendingPathComponent("Guest", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: guest, withIntermediateDirectories: true)
        } catch {
            log.record("Guest 目录创建失败 \(error.localizedDescription)")
        }
    }

    func startDefaultGuest(coreFlavor: String) {
        let guest = URL.documentsDirectory.appendingPathComponent("Guest", isDirectory: true)
        let configuration = VirtualMachineConfiguration(
            coreFlavor: coreFlavor,
            kernelPath: guest.appendingPathComponent("Image").path,
            initramfsPath: guest.appendingPathComponent("initramfs").path
        )
        start(configuration: configuration)
    }

    func start(configuration: VirtualMachineConfiguration) {
        lastError = nil
        let arguments: [String]
        do {
            arguments = try configuration.qemuArguments(serialLogPath: serialURL.path)
        } catch {
            present(error)
            return
        }
        guard machine.beginStart() else { return }

        do {
            try fileManager.createDirectory(
                at: serialURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try Data().write(to: serialURL, options: .atomic)
            try Data().write(to: qemuOutputURL, options: .atomic)
            guard let libraryURL = Bundle.main.privateFrameworksURL?
                .appendingPathComponent("ZeroVMQEMU.framework/ZeroVMQEMU") else {
                throw LaunchError.missingLibrary
            }
            try runtime.start(
                libraryPath: libraryURL.path,
                stdioPath: qemuOutputURL.path,
                arguments: arguments
            ) { [weak self] status in
                Task { @MainActor in
                    self?.qemuExited(status: status)
                }
            }
            machine.markRunning()
            log.record("QEMU M1 线程已创建；是否完成 Linux 引导以串口日志为准")
            startLogWatch()
        } catch {
            machine.cancelStart()
            present(error)
        }
    }

    func requestPowerDown() {
        guard machine.canPowerDown else { return }
        do {
            try runtime.requestPowerDown()
            _ = machine.beginPowerDown()
            log.record("已请求客户机 ACPI 关机")
        } catch {
            present(error)
        }
    }

    func makeTestReport(coreFlavor: String) -> String {
        """
        ZeroVM M1 test report
        Core flavor: \(coreFlavor)
        State: \(machine.state.displayName)
        Error: \(lastError ?? "none")

        [QEMU output]
        \(qemuOutputText)

        [Serial output]
        \(serialText)

        [App log]
        \(log.text)
        """
    }

    private func qemuExited(status: Int32) {
        refreshLogs()
        serialTask?.cancel()
        machine.complete(status: status)
        log.record(status == 0 ? "QEMU 正常退出；再次实验须重启 App" :
                   "QEMU 异常退出或被拦截；再次实验须重启 App，状态 \(status)")
        if status == -2 {
            lastError = "无法写入 QEMU 标准输出日志。请检查设备剩余空间并复制 App 日志。"
        } else if status != 0 {
            lastError = "QEMU 异常退出。请复制完整测试报告；重启 App 后才能再次启动。"
        }
    }

    private func startLogWatch() {
        serialTask?.cancel()
        serialOffset = 0
        qemuOutputOffset = 0
        previousLogErrors.removeAll()
        serialBuffer.removeAll()
        qemuOutputBuffer.removeAll()
        serialText = ""
        qemuOutputText = ""
        refreshLogs()
        serialTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 250_000_000)
                if Task.isCancelled { break }
                self?.refreshLogs()
            }
        }
    }

    private func refreshLogs() {
        if refreshLog(url: serialURL, offset: &serialOffset, buffer: &serialBuffer) {
            serialText = serialBuffer.text
        }
        if refreshLog(url: qemuOutputURL, offset: &qemuOutputOffset, buffer: &qemuOutputBuffer) {
            qemuOutputText = qemuOutputBuffer.text
        }
    }

    private func refreshLog(
        url: URL,
        offset: inout UInt64,
        buffer: inout BoundedTextBuffer
    ) -> Bool {
        guard fileManager.fileExists(atPath: url.path) else { return false }
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let size = try handle.seekToEnd()
            var changed = false
            if size < offset {
                offset = 0
                buffer.removeAll()
                changed = true
            }
            try handle.seek(toOffset: offset)
            let data = try handle.read(upToCount: 64 * 1024) ?? Data()
            if !data.isEmpty {
                offset += UInt64(data.count)
                buffer.append(String(decoding: data, as: UTF8.self))
                changed = true
            }
            previousLogErrors[url] = nil
            return changed
        } catch {
            let message = error.localizedDescription
            if previousLogErrors[url] != message {
                previousLogErrors[url] = message
                log.record("日志读取失败 \(url.lastPathComponent)：\(message)")
            }
            return false
        }
    }

    private func present(_ error: Error) {
        lastError = error.localizedDescription
        log.record("QEMU M1 操作失败 \(error.localizedDescription)")
    }

    enum LaunchError: LocalizedError {
        case missingLibrary

        var errorDescription: String? {
            "找不到内嵌的 ZeroVMQEMU.framework。"
        }
    }
}
