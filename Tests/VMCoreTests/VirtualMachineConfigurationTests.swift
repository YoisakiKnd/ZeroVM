// SPDX-License-Identifier: GPL-2.0-or-later

import XCTest
#if SWIFT_PACKAGE
@testable import VMCore
#else
@testable import ZeroVM
#endif

final class VirtualMachineConfigurationTests: XCTestCase {
    private let exists: (String) -> Bool = { $0 == "/kernel" || $0 == "/initramfs" }

    func testDefaultLaunchIsMinimalSingleCoreTCTI() throws {
        let configuration = VirtualMachineConfiguration(
            kernelPath: "/kernel", initramfsPath: "/initramfs"
        )
        let arguments = try configuration.qemuArguments(
            serialLogPath: "/serial.log", fileExists: exists
        )

        XCTAssertEqual(arguments[0], "qemu-system-aarch64")
        XCTAssertEqual(arguments.value(after: "-machine"), "virt,accel=tcg")
        XCTAssertEqual(arguments.value(after: "-cpu"), "cortex-a57")
        XCTAssertEqual(arguments.value(after: "-smp"), "1")
        XCTAssertEqual(arguments.value(after: "-m"), "512M")
        XCTAssertEqual(arguments.value(after: "-kernel"), "/kernel")
        XCTAssertEqual(arguments.value(after: "-initrd"), "/initramfs")
        XCTAssertEqual(arguments.value(after: "-serial"), "chardev:zerovm_serial")
        XCTAssertTrue(arguments.contains("-no-reboot"))
        XCTAssertFalse(arguments.joined(separator: " ").contains("split-wx"))
    }

    func testRejectsJITDuringM1() {
        let configuration = VirtualMachineConfiguration(
            coreFlavor: "jit", kernelPath: "/kernel", initramfsPath: "/initramfs"
        )
        XCTAssertThrowsError(try configuration.qemuArguments(
            serialLogPath: "/serial.log", fileExists: exists
        )) { error in
            XCTAssertEqual(error as? VirtualMachineConfiguration.ConfigurationError,
                           .unsupportedFlavor("jit"))
        }
    }

    func testRejectsMissingKernel() {
        let configuration = VirtualMachineConfiguration(
            kernelPath: "/missing", initramfsPath: "/initramfs"
        )
        XCTAssertThrowsError(try configuration.qemuArguments(
            serialLogPath: "/serial.log", fileExists: exists
        ))
    }

    func testEscapesCommaInChardevPath() throws {
        let configuration = VirtualMachineConfiguration(
            kernelPath: "/kernel", initramfsPath: "/initramfs"
        )
        let arguments = try configuration.qemuArguments(
            serialLogPath: "/tmp/a,b.log", fileExists: exists
        )
        XCTAssertEqual(arguments.value(after: "-chardev"),
                       "file,id=zerovm_serial,path=/tmp/a,,b.log,append=off")
    }

    func testRejectsInvalidMemory() {
        let configuration = VirtualMachineConfiguration(
            memoryMB: 500, kernelPath: "/kernel", initramfsPath: "/initramfs"
        )
        XCTAssertThrowsError(try configuration.qemuArguments(
            serialLogPath: "/serial.log", fileExists: exists
        ))
    }
}

private extension Array where Element == String {
    func value(after option: String) -> String? {
        guard let index = firstIndex(of: option), index + 1 < count else { return nil }
        return self[index + 1]
    }
}
