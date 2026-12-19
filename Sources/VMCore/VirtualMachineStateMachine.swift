// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

enum VirtualMachineState: Equatable, Sendable {
    case idle
    case starting
    case running
    case stopping
    case exited(Int32)

    var displayName: String {
        switch self {
        case .idle: return "待启动"
        case .starting: return "正在启动 QEMU"
        case .running: return "QEMU 运行中"
        case .stopping: return "已请求客户机关机"
        case .exited(let status): return status == 0 ? "QEMU 已正常退出" : "QEMU 异常退出（\(status)）"
        }
    }
}

struct VirtualMachineStateMachine: Equatable, Sendable {
    private(set) var state = VirtualMachineState.idle
    private(set) var consumesProcess = false

    var canStart: Bool { state == .idle && !consumesProcess }
    var canPowerDown: Bool { state == .running }

    mutating func beginStart() -> Bool {
        guard canStart else { return false }
        state = .starting
        return true
    }

    mutating func cancelStart() {
        guard state == .starting else { return }
        state = .idle
    }

    mutating func markRunning() {
        guard state == .starting else { return }
        state = .running
        consumesProcess = true
    }

    mutating func beginPowerDown() -> Bool {
        guard canPowerDown else { return false }
        state = .stopping
        return true
    }

    mutating func complete(status: Int32) {
        guard state != .idle else { return }
        consumesProcess = true
        state = .exited(status)
    }
}
