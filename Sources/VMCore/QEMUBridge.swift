// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

protocol QEMUControlling {
    func start(
        libraryPath: String,
        stdioPath: String,
        arguments: [String],
        completion: @escaping (Int32) -> Void
    ) throws
    func requestPowerDown() throws
}

final class QEMUBridge: QEMUControlling {
    enum BridgeError: LocalizedError {
        case invalidArguments
        case unableToCopyArgument
        case runtime(String)

        var errorDescription: String? {
            switch self {
            case .invalidArguments: return "QEMU 启动参数无效。"
            case .unableToCopyArgument: return "无法复制 QEMU 启动参数。"
            case .runtime(let message): return message
            }
        }
    }

    private final class CompletionBox {
        let completion: (Int32) -> Void

        init(completion: @escaping (Int32) -> Void) {
            self.completion = completion
        }
    }

    func start(
        libraryPath: String,
        stdioPath: String,
        arguments: [String],
        completion: @escaping (Int32) -> Void
    ) throws {
        guard !arguments.isEmpty, arguments.count <= Int32.max else {
            throw BridgeError.invalidArguments
        }

        var copies = [UnsafeMutablePointer<CChar>]()
        copies.reserveCapacity(arguments.count)
        defer {
            for pointer in copies { free(pointer) }
        }
        for argument in arguments {
            guard let pointer = strdup(argument) else { throw BridgeError.unableToCopyArgument }
            copies.append(pointer)
        }
        var pointers = copies.map { UnsafePointer<CChar>($0) } + [nil]

        let box = CompletionBox(completion: completion)
        let context = Unmanaged.passRetained(box).toOpaque()
        var error = [CChar](repeating: 0, count: 2048)
        let started = libraryPath.withCString { path in
            stdioPath.withCString { stdioPath in
                pointers.withUnsafeMutableBufferPointer { argv in
                    error.withUnsafeMutableBufferPointer { errorBuffer in
                        zerovm_start_qemu(
                            path, stdioPath, Int32(arguments.count), argv.baseAddress,
                        context,
                        { context, status in
                            guard let context else { return }
                            let box = Unmanaged<CompletionBox>
                                .fromOpaque(context)
                                .takeRetainedValue()
                            DispatchQueue.main.async {
                                box.completion(status)
                            }
                        },
                            errorBuffer.baseAddress, errorBuffer.count
                        )
                    }
                }
            }
        }
        guard started else {
            Unmanaged<CompletionBox>.fromOpaque(context).release()
            throw BridgeError.runtime(String(cString: error))
        }
    }

    func requestPowerDown() throws {
        var error = [CChar](repeating: 0, count: 2048)
        let success = error.withUnsafeMutableBufferPointer {
            zerovm_qemu_request_powerdown($0.baseAddress, $0.count)
        }
        guard success else { throw BridgeError.runtime(String(cString: error)) }
    }
}
