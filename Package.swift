// swift-tools-version: 5.9
// SPDX-License-Identifier: GPL-2.0-or-later

import PackageDescription

let package = Package(
    name: "ZeroVMCoreTests",
    targets: [
        .target(
            name: "VMCore",
            path: "Sources/VMCore",
            exclude: [
                "PhaseZeroLog.swift",
                "QEMUBridge.swift",
                "VirtualMachineController.swift",
            ],
            sources: [
                "BoundedTextBuffer.swift",
                "VirtualMachineConfiguration.swift",
                "VirtualMachineStateMachine.swift",
            ]
        ),
        .testTarget(
            name: "VMCoreTests",
            dependencies: ["VMCore"],
            path: "Tests/VMCoreTests"
        ),
        .executableTarget(
            name: "VMCoreOfflineTests",
            dependencies: ["VMCore"],
            path: "Tests/OfflineRunner"
        ),
    ]
)
