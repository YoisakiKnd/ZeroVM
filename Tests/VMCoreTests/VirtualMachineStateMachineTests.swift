// SPDX-License-Identifier: GPL-2.0-or-later

import XCTest
#if SWIFT_PACKAGE
@testable import VMCore
#else
@testable import ZeroVM
#endif

final class VirtualMachineStateMachineTests: XCTestCase {
    func testNormalLifecycleConsumesProcess() {
        var machine = VirtualMachineStateMachine()
        XCTAssertTrue(machine.canStart)
        XCTAssertTrue(machine.beginStart())
        XCTAssertEqual(machine.state, .starting)

        machine.markRunning()
        XCTAssertTrue(machine.consumesProcess)
        XCTAssertTrue(machine.canPowerDown)
        XCTAssertTrue(machine.beginPowerDown())
        XCTAssertEqual(machine.state, .stopping)

        machine.complete(status: 0)
        XCTAssertEqual(machine.state, .exited(0))
        XCTAssertFalse(machine.canStart)
        XCTAssertFalse(machine.beginStart())
    }

    func testFailedThreadCreationCanBeRetried() {
        var machine = VirtualMachineStateMachine()
        XCTAssertTrue(machine.beginStart())
        machine.cancelStart()
        XCTAssertEqual(machine.state, .idle)
        XCTAssertFalse(machine.consumesProcess)
        XCTAssertTrue(machine.beginStart())
    }

    func testFatalExitCannotRestartQEMU() {
        var machine = VirtualMachineStateMachine()
        XCTAssertTrue(machine.beginStart())
        machine.markRunning()
        machine.complete(status: -1)
        XCTAssertEqual(machine.state, .exited(-1))
        XCTAssertFalse(machine.canStart)
    }
}

final class BoundedTextBufferTests: XCTestCase {
    func testBufferKeepsLatestOutput() {
        var buffer = BoundedTextBuffer(capacity: 16)
        buffer.append("first line\nsecond line\n")
        buffer.append("third line\n")
        XCTAssertLessThanOrEqual(buffer.text.count, 16)
        XCTAssertTrue(buffer.text.contains("third line"))
    }

    func testBufferHandlesChunkLargerThanCapacity() {
        var buffer = BoundedTextBuffer(capacity: 4)
        buffer.append("abcdefgh")
        XCTAssertEqual(buffer.text, "efgh")
    }

    func testBufferCanBeReset() {
        var buffer = BoundedTextBuffer(capacity: 4)
        buffer.append("abc")
        buffer.removeAll()
        XCTAssertTrue(buffer.text.isEmpty)
    }
}
