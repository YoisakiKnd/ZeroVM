// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

struct VirtualMachineConfiguration: Equatable, Sendable {
    var coreFlavor = "tcti"
    var memoryMB = 512
    var kernelPath = ""
    var initramfsPath = ""

    func validate(fileExists: (String) -> Bool) throws {
        guard coreFlavor.lowercased() == "tcti" else {
            throw ConfigurationError.unsupportedFlavor(coreFlavor)
        }
        guard (128...2048).contains(memoryMB), memoryMB.isMultiple(of: 128) else {
            throw ConfigurationError.invalidMemory
        }
        guard !kernelPath.isEmpty, fileExists(kernelPath) else {
            throw ConfigurationError.missingFile(kind: "Linux 内核", path: kernelPath)
        }
        guard !initramfsPath.isEmpty, fileExists(initramfsPath) else {
            throw ConfigurationError.missingFile(kind: "initramfs", path: initramfsPath)
        }
    }

    func qemuArguments(
        serialLogPath: String,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) throws -> [String] {
        try validate(fileExists: fileExists)
        guard !serialLogPath.isEmpty else { throw ConfigurationError.missingSerialLog }

        let serialPath = Self.escapeQEMUOptionValue(serialLogPath)
        return [
            "qemu-system-aarch64",
            "-no-user-config",
            "-nodefaults",
            "-machine", "virt,accel=tcg",
            "-cpu", "cortex-a57",
            "-smp", "1",
            "-m", "\(memoryMB)M",
            "-kernel", kernelPath,
            "-initrd", initramfsPath,
            "-append", "console=ttyAMA0 earlycon=pl011,0x09000000 rdinit=/init panic=1",
            "-chardev", "file,id=zerovm_serial,path=\(serialPath),append=off",
            "-serial", "chardev:zerovm_serial",
            "-display", "none",
            "-monitor", "none",
            "-no-reboot",
        ]
    }

    static func escapeQEMUOptionValue(_ value: String) -> String {
        value.replacingOccurrences(of: ",", with: ",,")
    }

    enum ConfigurationError: LocalizedError, Equatable {
        case unsupportedFlavor(String)
        case invalidMemory
        case missingFile(kind: String, path: String)
        case missingSerialLog

        var errorDescription: String? {
            switch self {
            case .unsupportedFlavor(let flavor):
                return "M1 首次启动仅允许 TCTI；当前 IPA 为 \(flavor)。"
            case .invalidMemory:
                return "内存须为 128～2048 MiB，且按 128 MiB 对齐。"
            case .missingFile(let kind, let path):
                return path.isEmpty ? "未配置\(kind)。" : "\(kind)不存在：\(path)"
            case .missingSerialLog:
                return "未配置串口日志路径。"
            }
        }
    }
}
