// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import SwiftUI
import UIKit

@main
struct ZeroVMApp: App {
    var body: some Scene {
        WindowGroup {
            PhaseZeroView()
        }
    }
}

@MainActor
private struct PhaseZeroView: View {
    private enum SignatureState {
        case pending
        case signed([String: Bool])
        case unreadable
        case hosted

        var environment: String {
            switch self {
            case .pending: return "等待检查"
            case .hosted: return "容器宿主进程"
            case .signed, .unreadable: return "独立 App"
            }
        }
    }

    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var log: PhaseZeroLog
    @StateObject private var vm: VirtualMachineController
    @State private var available = "等待采样"
    @State private var footprint = "等待采样"
    @State private var debugger = "等待采样"
    @State private var signature = SignatureState.pending
    @State private var qemuResult = "等待检查"
    @State private var canary = "等待检查"
    @State private var didStart = false
    @State private var isChecking = false
    @State private var copied = false
    @State private var copiedTestReport = false

    private let memoryEntitlement = "com.apple.developer.kernel.increased-memory-limit"
    private let bundle = Bundle.main

    init() {
        let log = PhaseZeroLog()
        _log = StateObject(wrappedValue: log)
        _vm = StateObject(wrappedValue: VirtualMachineController(log: log))
    }

    private var coreFlavor: String {
        bundle.object(forInfoDictionaryKey: "ZeroVMCoreFlavor") as? String ?? "未知"
    }

    var body: some View {
        NavigationStack {
            List {
                Section("M1 · Linux 启动实验") {
                    Text("通过“文件”App 将固定 ARM64 Linux 内核和 initramfs 放入 ZeroVM/Guest。")
                        .font(.footnote)
                    LabeledContent("内核", value: "Guest/Image")
                    LabeledContent("初始内存盘", value: "Guest/initramfs")
                    LabeledContent("状态", value: vm.machine.state.displayName)
                    Button("启动 TCTI Linux") { vm.startDefaultGuest(coreFlavor: coreFlavor) }
                        .disabled(!vm.machine.canStart || coreFlavor.lowercased() != "tcti")
                    Button("请求客户机关机") { vm.requestPowerDown() }
                        .disabled(!vm.machine.canPowerDown)
                    if coreFlavor.lowercased() != "tcti" {
                        Text("当前为 \(coreFlavor) IPA；M1 首次启动实验仅允许 TCTI。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Text("每个 App 进程只能启动一次；“运行中”仅表示 QEMU 线程已创建，引导结果以串口为准。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if let error = vm.lastError {
                        Text(error).foregroundStyle(.red)
                    }
                    Button(copiedTestReport ? "已复制完整测试报告" : "复制完整测试报告") {
                        let device = "Device: \(UIDevice.current.model), iOS \(UIDevice.current.systemVersion)\n"
                        UIPasteboard.general.string = device + vm.makeTestReport(coreFlavor: coreFlavor)
                        copiedTestReport = true
                    }
                    if !vm.qemuOutputText.isEmpty {
                        Text("QEMU 输出与错误")
                            .font(.footnote)
                        Text(vm.qemuOutputText)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                        Text("Documents/Logs/zerovm-qemu-output.log")
                            .font(.footnote.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    Text(vm.serialText.isEmpty ? "等待串口输出" : vm.serialText)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                    Text("Documents/Logs/zerovm-serial.log")
                        .font(.footnote.monospaced())
                        .foregroundStyle(.secondary)
                }

                Section("设备与签名") {
                    LabeledContent("iOS", value: UIDevice.current.systemVersion)
                    LabeledContent("QEMU 风味", value: coreFlavor)
                    LabeledContent("运行环境", value: signature.environment)
                    LabeledContent("当前调试器", value: debugger)
                    if case .hosted = signature {
                        Text("当前进程的权限由容器宿主的签名决定。")
                            .font(.footnote)
                        if zerovm_in_livecontainer() {
                            Text("LiveContainer 用户请在 StikDebug 中选择 Use LiveContainer’s Bundle ID。")
                                .font(.footnote)
                        }
                    } else {
                        LabeledContent("get-task-allow", value: entitlementStatus("get-task-allow"))
                        LabeledContent("额外内存权限", value: entitlementStatus(memoryEntitlement))
                        Button("打开 StikDebug") { openDebugger() }
                    }
                }

                Section("实时内存") {
                    LabeledContent("os_proc_available_memory", value: available)
                    LabeledContent("phys_footprint", value: footprint)
                }

                Section("运行时自检") {
                    LabeledContent("QEMU 载入及入口点", value: qemuResult)
                    LabeledContent("签名指令对照", value: canary)
                    LabeledContent("256 MiB TXM JIT", value: "未启用")
                    Button("重新自检") { Task { await runChecks() } }
                        .disabled(isChecking)
                }

                Section("设备日志") {
                    Button(copied ? "已复制日志" : "复制日志") {
                        UIPasteboard.general.string = log.text
                        copied = true
                    }
                    .disabled(log.text.isEmpty)
                    Text("Documents/Logs/zerovm-latest.log")
                        .font(.footnote.monospaced())
                        .foregroundStyle(.secondary)
                    if let error = log.diskError {
                        Text("落盘失败：\(error)").foregroundStyle(.red)
                    }
                    Text(log.text)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
            }
            .navigationTitle("ZeroVM · M1")
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            if !didStart {
                didStart = true
                log.record("ZeroVM 启动，iOS \(UIDevice.current.systemVersion)，PID \(ProcessInfo.processInfo.processIdentifier)")
                await runChecks()
            } else {
                sampleDevice()
            }

            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: 2_000_000_000)
                } catch {
                    break
                }
                sampleDevice()
            }
        }
    }

    private func entitlementStatus(_ key: String) -> String {
        switch signature {
        case .pending: return "等待检查"
        case .signed(let entitlements): return entitlements[key] == true ? "已签入" : "未签入"
        case .unreadable: return "签名 XML 不可读"
        case .hosted: return "由宿主签名决定"
        }
    }

    private func sampleDevice() {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .binary
        formatter.allowedUnits = [.useMB]
        let availableBytes = zerovm_available_memory()
        available = formatter.string(fromByteCount: Int64(clamping: availableBytes))

        var physicalBytes: UInt64 = 0
        let result = zerovm_physical_footprint(&physicalBytes)
        footprint = result == 0 ? formatter.string(fromByteCount: Int64(clamping: physicalBytes)) : "Mach \(result)"

        let observed = zerovm_debugger_attached()
        let status = observed == 1 ? "已附加" : observed == 0 ? "当前未附加" : "无法读取"
        if status != debugger {
            debugger = status
            log.record("调试器 \(status)")
        }
    }

    private func runChecks() async {
        guard !isChecking else { return }
        isChecking = true
        copied = false
        defer { isChecking = false }

        signature = readSignature()
        log.record("QEMU 风味 \(coreFlavor)，运行环境 \(signature.environment)")
        sampleDevice()
        log.record("get-task-allow \(entitlementStatus("get-task-allow"))，额外内存权限 \(entitlementStatus(memoryEntitlement))")
        log.record("可用内存 \(available)，物理占用 \(footprint)")

        let start = DispatchTime.now().uptimeNanoseconds
        let value = zerovm_signed_canary()
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        canary = String(format: "%d · %.4f ms", value, elapsed)
        log.record("签名指令对照 \(canary)，TXM JIT 未启用")

        guard let frameworks = bundle.privateFrameworksURL else {
            qemuResult = "Frameworks 目录缺失"
            log.record("QEMU \(qemuResult)")
            return
        }
        let libraryURL = frameworks.appendingPathComponent("ZeroVMQEMU.framework/ZeroVMQEMU")
        let check = await Task.detached(priority: .userInitiated) {
            var error = [CChar](repeating: 0, count: 2048)
            let success = libraryURL.path.withCString { path in
                error.withUnsafeMutableBufferPointer {
                    zerovm_probe_qemu(path, $0.baseAddress, $0.count)
                }
            }
            return success ? nil : String(cString: error)
        }.value
        qemuResult = check == nil ? "通过" : "失败"
        log.record(check.map { "QEMU 载入失败 \($0)" } ?? "QEMU 载入成功，M1 入口点已解析")
    }

    private func readSignature() -> SignatureState {
        if zerovm_in_livecontainer() {
            return .hosted
        }

        guard let url = bundle.executableURL else { return .unreadable }
        do {
            let image = try Data(contentsOf: url, options: .mappedIfSafe)
            var isDylib = false
            let xml = image.withUnsafeBytes { buffer -> Data? in
                var size = 0
                guard let bytes = zerovm_entitlements_xml(
                    buffer.bindMemory(to: UInt8.self).baseAddress, buffer.count, &size, &isDylib
                ) else { return nil }
                return Data(bytes: bytes, count: size)
            }
            if isDylib {
                return .hosted
            }

            guard let xml else { return .unreadable }
            let plist = try PropertyListSerialization.propertyList(from: xml, format: nil)
            guard let values = plist as? [String: Any] else { return .unreadable }
            return .signed(values.compactMapValues { $0 as? Bool })
        } catch {
            log.record("读取签名失败 \(error.localizedDescription)")
            return .unreadable
        }
    }

    private func openDebugger() {
        guard case let .signed(entitlements) = signature,
              entitlements["get-task-allow"] == true,
              let identifier = bundle.bundleIdentifier else {
            log.record("无法请求调试器附加，签名中缺少可读的 get-task-allow")
            return
        }
        var request = URLComponents()
        request.scheme = "stikdebug"
        request.host = "enable-jit"
        request.queryItems = [
            URLQueryItem(name: "bundle-id", value: identifier),
            URLQueryItem(name: "pid", value: String(ProcessInfo.processInfo.processIdentifier))
        ]

        guard let url = request.url, UIApplication.shared.canOpenURL(url) else {
            log.record("无法打开 StikDebug，请检查安装状态")
            return
        }
        UIApplication.shared.open(url) { success in
            Task { @MainActor in
                log.record(success ? "已打开 StikDebug，等待调试器附加" : "StikDebug 打开失败")
            }
        }
    }
}
