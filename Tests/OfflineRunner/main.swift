// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
@testable import VMCore

struct OfflineTestFailure: Error, CustomStringConvertible {
    let description: String
}

func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    guard condition() else { throw OfflineTestFailure(description: message) }
}

func expectEqual<T: Equatable>(_ actual: T, _ expected: T) throws {
    guard actual == expected else {
        throw OfflineTestFailure(description: "Expected \(expected), got \(actual)")
    }
}

func value(_ arguments: [String], after option: String) throws -> String {
    guard let index = arguments.firstIndex(of: option), index + 1 < arguments.count else {
        throw OfflineTestFailure(description: "Missing option \(option)")
    }
    return arguments[index + 1]
}

let filesExist: (String) -> Bool = { $0 == "/kernel" || $0 == "/initramfs" }

let tests: [(String, () throws -> Void)] = [
    ("default QEMU arguments", {
        let configuration = VirtualMachineConfiguration(
            kernelPath: "/kernel", initramfsPath: "/initramfs"
        )
        let arguments = try configuration.qemuArguments(
            serialLogPath: "/serial.log", fileExists: filesExist
        )
        try expectEqual(arguments[0], "qemu-system-aarch64")
        try expectEqual(try value(arguments, after: "-machine"), "virt,accel=tcg")
        try expectEqual(try value(arguments, after: "-cpu"), "cortex-a57")
        try expectEqual(try value(arguments, after: "-smp"), "1")
        try expectEqual(try value(arguments, after: "-m"), "512M")
        try expect(arguments.contains("-no-reboot"), "Missing -no-reboot")
        try expect(!arguments.joined(separator: " ").contains("split-wx"), "M1 must not enable JIT")
    }),
    ("JIT rejected in M1", {
        let configuration = VirtualMachineConfiguration(
            coreFlavor: "jit", kernelPath: "/kernel", initramfsPath: "/initramfs"
        )
        do {
            _ = try configuration.qemuArguments(serialLogPath: "/serial.log", fileExists: filesExist)
            throw OfflineTestFailure(description: "JIT configuration unexpectedly passed")
        } catch VirtualMachineConfiguration.ConfigurationError.unsupportedFlavor("jit") {
            return
        }
    }),
    ("missing kernel rejected", {
        let configuration = VirtualMachineConfiguration(
            kernelPath: "/missing", initramfsPath: "/initramfs"
        )
        do {
            _ = try configuration.qemuArguments(serialLogPath: "/serial.log", fileExists: filesExist)
            throw OfflineTestFailure(description: "Missing kernel unexpectedly passed")
        } catch VirtualMachineConfiguration.ConfigurationError.missingFile {
            return
        }
    }),
    ("QEMU chardev comma escaping", {
        let configuration = VirtualMachineConfiguration(
            kernelPath: "/kernel", initramfsPath: "/initramfs"
        )
        let arguments = try configuration.qemuArguments(
            serialLogPath: "/tmp/a,b.log", fileExists: filesExist
        )
        try expectEqual(try value(arguments, after: "-chardev"),
                        "file,id=zerovm_serial,path=/tmp/a,,b.log,append=off")
    }),
    ("normal lifecycle is one shot", {
        var machine = VirtualMachineStateMachine()
        try expect(machine.beginStart(), "Initial start rejected")
        machine.markRunning()
        try expect(machine.beginPowerDown(), "Power-down rejected while running")
        machine.complete(status: 0)
        try expectEqual(machine.state, .exited(0))
        try expect(!machine.beginStart(), "QEMU restart must require a new process")
    }),
    ("failed thread creation can retry", {
        var machine = VirtualMachineStateMachine()
        try expect(machine.beginStart(), "Initial start rejected")
        machine.cancelStart()
        try expect(machine.canStart, "Retry rejected before QEMU was consumed")
    }),
    ("bounded text keeps latest bytes", {
        var buffer = BoundedTextBuffer(capacity: 4)
        buffer.append("abcdefgh")
        try expectEqual(buffer.text, "efgh")
        buffer.removeAll()
        try expect(buffer.text.isEmpty, "Buffer reset failed")
    }),
]

var failures = 0
for (name, test) in tests {
    do {
        try test()
        print("PASS \(name)")
    } catch {
        failures += 1
        FileHandle.standardError.write(Data("FAIL \(name): \(error)\n".utf8))
    }
}
print("\(tests.count - failures)/\(tests.count) offline tests passed")
if failures > 0 { exit(1) }
