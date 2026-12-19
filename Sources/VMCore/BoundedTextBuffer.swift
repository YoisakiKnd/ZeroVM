// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

struct BoundedTextBuffer: Equatable, Sendable {
    let capacity: Int
    private(set) var text = ""

    init(capacity: Int = 256 * 1024) {
        self.capacity = max(1, capacity)
    }

    mutating func append(_ chunk: String) {
        guard !chunk.isEmpty else { return }
        text.append(chunk)
        trimIfNeeded()
    }

    mutating func removeAll() {
        text.removeAll(keepingCapacity: false)
    }

    private mutating func trimIfNeeded() {
        guard text.count > capacity else { return }
        let start = text.index(text.endIndex, offsetBy: -capacity)
        var suffix = text[start...]
        if let newline = suffix.firstIndex(of: "\n") {
            suffix = suffix[suffix.index(after: newline)...]
        }
        text = String(suffix)
    }
}
