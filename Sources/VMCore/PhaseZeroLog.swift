// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import SwiftUI

@MainActor
final class PhaseZeroLog: ObservableObject {
    @Published private(set) var text = ""
    @Published private(set) var diskError: String?

    private static let capacity = 256
    private static let maxEntryCharacters = 512
    private static let maxDiskBytes = 512 * 1024
    private let fileURL: URL
    private let timestamp = ISO8601DateFormatter()
    private var entries = [String](repeating: "", count: capacity)
    private var nextEntry = 0
    private var entryCount = 0

    init() {
        fileURL = URL.documentsDirectory
            .appendingPathComponent("Logs", isDirectory: true)
            .appendingPathComponent("zerovm-latest.log")

        do {
            let handle = try FileHandle(forReadingFrom: fileURL)
            defer { try? handle.close() }
            let end = try handle.seekToEnd()
            let start = end > UInt64(Self.maxDiskBytes) ? end - UInt64(Self.maxDiskBytes) : 0
            try handle.seek(toOffset: start)
            let data = try handle.read(upToCount: Self.maxDiskBytes) ?? Data()
            var lines = String(decoding: data, as: UTF8.self).split(separator: "\n")[...]
            if start > 0 { lines = lines.dropFirst() }
            for line in lines.suffix(Self.capacity) {
                append(String(line.prefix(Self.maxEntryCharacters)))
            }
            text = snapshotText()
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // The first launch creates the file on the first write.
        } catch {
            diskError = error.localizedDescription
        }
    }

    func record(_ message: String) {
        let line = message.components(separatedBy: .newlines).joined(separator: " ")
        let entry = "\(timestamp.string(from: Date())) \(line)"
        append(String(entry.prefix(Self.maxEntryCharacters)))
        text = snapshotText()
        var snapshot = Data((text + "\n").utf8)
        // Bound bytes as well as lines because a Swift Character can contain many scalars.
        while snapshot.count > Self.maxDiskBytes, let newline = snapshot.firstIndex(of: 10) {
            snapshot.removeSubrange(...newline)
        }

        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try snapshot.write(to: fileURL, options: .atomic)
            diskError = nil
        } catch {
            diskError = error.localizedDescription
        }
    }

    private func append(_ entry: String) {
        entries[nextEntry] = entry
        nextEntry = (nextEntry + 1) % Self.capacity
        entryCount = min(entryCount + 1, Self.capacity)
    }

    private func snapshotText() -> String {
        let start = (nextEntry + Self.capacity - entryCount) % Self.capacity
        return (0..<entryCount).map { entries[(start + $0) % Self.capacity] }
            .joined(separator: "\n")
    }
}
