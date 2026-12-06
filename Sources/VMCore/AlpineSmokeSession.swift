// SPDX-License-Identifier: GPL-2.0-or-later

import Darwin
import Foundation
import SwiftUI

@MainActor
final class AlpineSmokeSession: ObservableObject {
    enum Status: String {
        case idle = "等待启动"
        case booting = "Alpine 正在启动"
        case shell = "Alpine 串口已就绪"
        case stopping = "Alpine 正在关机"
        case stopped = "Alpine 已退出"
    }

    enum BootMode {
        case temporary
        case data
        case system
        case systemNetwork

        var folderName: String {
            switch self {
            case .temporary: return "AlpineSmoke"
            case .data: return "AlpinePersistent"
            case .system, .systemNetwork: return "AlpineSystem"
            }
        }

        var initramfsName: String {
            self == .systemNetwork ? "initramfs-network.cpio.gz" : "initramfs.cpio.gz"
        }

        var diskName: String? {
            switch self {
            case .temporary: return nil
            case .data: return "alpine-data.qcow2"
            case .system, .systemNetwork: return "alpine-system.qcow2"
            }
        }

        var storageDescription: String {
            switch self {
            case .temporary: return "临时根文件系统"
            case .data: return "qcow2 持久数据盘"
            case .system: return "qcow2 持久系统盘"
            case .systemNetwork: return "qcow2 持久系统盘，VirtIO IPv4 网络"
            }
        }
    }

    @Published private(set) var status: Status = .idle
    @Published private(set) var output = ""
    @Published private(set) var error: String?
    @Published private(set) var sending = false
    @Published private(set) var powerReady = false

    private static let outputLimit = 64 * 1024
    private var serial: DispatchSourceRead?
    private var serialFD: Int32 = -1
    private var powerFD: Int32 = -1
    private var bytes = Data()

    var canStart: Bool { status == .idle }
    var canSend: Bool { status == .shell && !sending }
    var canShutDown: Bool { status == .shell && powerReady }

    deinit {
        serial?.cancel()
    }

    func startPrepared(library: URL, log: PhaseZeroLog, mode: BootMode = .temporary) {
        guard canStart else { return }

        var locations = [(URL.documentsDirectory, "ZeroVM 文稿")]
        if let home = ProcessInfo.processInfo.environment["LC_HOME_PATH"], home.hasPrefix("/") {
            let documents = URL(fileURLWithPath: home, isDirectory: true)
                .appendingPathComponent("Documents", isDirectory: true)
            locations.append((documents, "LiveContainer 文稿"))
        }

        let folderName = mode.folderName
        for (documents, label) in locations {
            let folder = documents.appendingPathComponent(folderName, isDirectory: true)
            let hasBootFiles = ["Image", mode.initramfsName].allSatisfy { name in
                FileManager.default.isReadableFile(atPath: folder.appendingPathComponent(name).path)
            }
            if hasBootFiles {
                log.record("Alpine 启动文件来自" + label)
                start(folder: folder, library: library, log: log, mode: mode)
                return
            }
        }

        error = "文稿中的 \(folderName) 需要包含 Image 和 \(mode.initramfsName)。"
        log.record("未找到可读取的 \(folderName) 启动文件")
    }

    func start(folder: URL, library: URL, log: PhaseZeroLog, mode: BootMode = .temporary) {
        guard canStart else { return }

        error = nil
        let scoped = folder.startAccessingSecurityScopedResource()
        var keepScope = false
        defer {
            if scoped && !keepScope {
                folder.stopAccessingSecurityScopedResource()
            }
        }

        do {
            let kernel = folder.appendingPathComponent("Image")
            let initramfs = folder.appendingPathComponent(mode.initramfsName)
            let header = try leadingBytes(in: kernel, count: 64)
            let gzip = try leadingBytes(in: initramfs, count: 2)
            guard header.count == 64, header[56..<60].elementsEqual([0x41, 0x52, 0x4d, 0x64]),
                  gzip.elementsEqual([0x1f, 0x8b]) else {
                error = "启动文件夹需要包含 ARM64 Image 和 \(mode.initramfsName)。"
                return
            }

            let requiredMemory: UInt64 = (256 + 64 + 384) * 1024 * 1024
            guard zerovm_available_memory() >= requiredMemory else {
                error = "当前可用内存不足 704 MiB，无法启动这次 256 MiB 客户机测试。"
                return
            }

            var diskOptions: String?
            if let diskName = mode.diskName {
                let disk = folder.appendingPathComponent(diskName)
                guard FileManager.default.isWritableFile(atPath: disk.path),
                      try leadingBytes(in: disk, count: 4).elementsEqual([0x51, 0x46, 0x49, 0xfb]) else {
                    error = "持久磁盘缺失、不可写或格式无效。请检查 \(mode.folderName)/\(diskName)。"
                    return
                }

                let node: [String: Any] = [
                    "driver": "qcow2", "node-name": "alpine-data",
                    "file": ["driver": "file", "filename": disk.path],
                    "backing": NSNull()
                ]
                let encoded = try JSONSerialization.data(withJSONObject: node)
                diskOptions = String(decoding: encoded, as: UTF8.self)
            }

            var pendingPowerFD: Int32 = -1
            var detail = [CChar](repeating: 0, count: 2048)
            func launch(disk: UnsafePointer<CChar>?) -> Int32 {
                detail.withUnsafeMutableBufferPointer {
                    zerovm_start_alpine(library.path, kernel.path, initramfs.path, disk,
                                        mode == .system || mode == .systemNetwork,
                                        mode == .systemNetwork, &pendingPowerFD,
                                        $0.baseAddress, $0.count)
                }
            }

            let fd = diskOptions.map { $0.withCString { launch(disk: $0) } } ?? launch(disk: nil)
            guard fd >= 0 else {
                error = String(cString: detail)
                log.record("Alpine 启动失败 \(String(cString: detail))")
                return
            }

            let power = pendingPowerFD
            serialFD = fd
            powerFD = power
            status = .booting
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
            source.setEventHandler { [weak self] in
                Task { @MainActor in self?.receive(fd, log: log) }
            }
            source.setCancelHandler {
                Darwin.close(fd)
                if power >= 0 {
                    Darwin.close(power)
                }
                if scoped {
                    folder.stopAccessingSecurityScopedResource()
                }
            }
            serial = source
            keepScope = true
            source.resume()
            log.record("Alpine TCTI 启动，1 vCPU，256 MiB RAM，PL011 串口，\(mode.storageDescription)")
        } catch {
            self.error = "读取 Alpine 启动文件失败：\(error.localizedDescription)"
            log.record("读取 Alpine 启动文件失败 \(error.localizedDescription)")
        }
    }

    func reportImportError(_ error: Error) {
        self.error = error.localizedDescription
    }

    func send(_ command: String) {
        guard canSend, !command.isEmpty else { return }

        let input = Data((command + "\n").utf8)
        guard input.count <= 4096 else {
            error = "每条串口命令最多 4096 字节。"
            return
        }
        let copy = Darwin.dup(serialFD)
        guard copy >= 0 else {
            error = "无法打开串口写入通道。"
            return
        }

        sending = true
        error = nil
        let payload = input.withUnsafeBytes { DispatchData(bytes: $0) }
        DispatchIO.write(toFileDescriptor: copy, data: payload, runningHandlerOn: .main) { [weak self] _, result in
            Darwin.close(copy)
            Task { @MainActor in
                self?.sending = false
                if result != 0 {
                    self?.error = "串口写入失败（\(result)）。"
                }
            }
        }
    }

    func requestShutdown(log: PhaseZeroLog) {
        guard canShutDown else { return }

        var request = UInt8(ascii: "P")
        guard Darwin.send(powerFD, &request, 1, MSG_DONTWAIT) == 1 else {
            error = "发送关机请求失败（\(errno)）。"
            return
        }
        error = nil
        status = .stopping
        log.record("已发送 Alpine 关机请求")
    }

    private func leadingBytes(in url: URL, count: Int) throws -> Data {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        return try file.read(upToCount: count) ?? Data()
    }

    private func receive(_ fd: Int32, log: PhaseZeroLog) {
        guard serialFD == fd else { return }

        var chunk = [UInt8](repeating: 0, count: 4096)
        let count = chunk.withUnsafeMutableBytes {
            Darwin.recv(fd, $0.baseAddress, $0.count, MSG_DONTWAIT)
        }
        if count > 0 {
            bytes.append(contentsOf: chunk.prefix(count))
            if bytes.count > Self.outputLimit {
                bytes.removeFirst(bytes.count - Self.outputLimit)
            }
            output = String(decoding: bytes, as: UTF8.self)
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\u{001B}[6n", with: "")
            if status == .booting && output.contains("ZeroVM Alpine shell is ready on ttyAMA0.") {
                powerReady = powerFD >= 0 && output.contains("ZeroVM: power control is ready.")
                status = .shell
                if output.contains("ZeroVM: persistent system root is mounted.") {
                    log.record("Alpine 持久根文件系统已挂载")
                }
                if output.contains("ZeroVM: IPv4 DHCP lease configured.") {
                    log.record("Alpine 已通过 DHCP 配置 IPv4")
                } else if output.contains("ZeroVM: IPv4 DHCP setup failed on eth0.") {
                    log.record("Alpine eth0 DHCP 配置失败")
                }
                log.record("Alpine 已启动 PL011 shell")
            }
            if status == .shell && output.contains("ZeroVM: shutting down Alpine.") {
                status = .stopping
            }
            return
        }

        if count < 0 {
            let code = errno
            guard code != EINTR, code != EAGAIN, code != EWOULDBLOCK else { return }
            error = "串口读取失败（\(code)）。"
        }
        if status == .stopping && !output.contains("ZeroVM: system disk remounted read-only.") {
            error = "串口已断开，未收到系统盘同步完成的确认。"
        }
        serialFD = -1
        powerFD = -1
        powerReady = false
        serial?.cancel()
        serial = nil
        status = .stopped
        log.record("Alpine PL011 串口已关闭")
    }
}
