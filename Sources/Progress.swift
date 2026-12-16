import Foundation

/// Tracks bytes and items, and renders the progress bar with speed and ETA.
final class ProgressTracker: @unchecked Sendable {
    private let lock = NSLock()
    let totalItems: Int
    let totalBytes: Int64
    private(set) var doneItems = 0
    private(set) var failedItems = 0
    private(set) var exportedFiles = 0
    private var doneBytes: Int64 = 0
    private var failedBytes: Int64 = 0
    private var inflight: [UUID: (size: Int64, fraction: Double)] = [:]
    private var samples: [(t: TimeInterval, bytes: Double)] = []
    private let start = Date()

    init(totalItems: Int, totalBytes: Int64) {
        self.totalItems = totalItems
        self.totalBytes = totalBytes
    }

    func begin(size: Int64) -> UUID {
        let id = UUID()
        lock.lock(); inflight[id] = (size, 0); lock.unlock()
        return id
    }

    func update(_ id: UUID, fraction: Double) {
        lock.lock(); if let e = inflight[id] { inflight[id] = (e.size, min(1, max(e.fraction, fraction))) }; lock.unlock()
    }

    func end(_ id: UUID, success: Bool, files: Int) {
        lock.lock(); defer { lock.unlock() }
        guard let e = inflight.removeValue(forKey: id) else { return }
        if success { doneBytes += e.size; exportedFiles += files }
    }

    func itemFinished(success: Bool, bytes: Int64) {
        lock.lock(); defer { lock.unlock() }
        doneItems += 1
        if !success { failedItems += 1; failedBytes += bytes }
    }

    var transferred: Double {
        lock.lock(); defer { lock.unlock() }
        return transferredUnlocked
    }

    private var transferredUnlocked: Double {
        Double(doneBytes) + inflight.values.reduce(0) { $0 + Double($1.size) * $1.fraction }
    }

    var elapsed: TimeInterval { Date().timeIntervalSince(start) }

    func line(width: Int) -> String {
        lock.lock(); defer { lock.unlock() }
        let now = elapsed
        let bytes = transferredUnlocked
        samples.append((now, bytes))
        while let f = samples.first, now - f.t > 8 { samples.removeFirst() }

        var speed = 0.0
        if let f = samples.first, let l = samples.last, l.t - f.t > 0.5 { speed = (l.bytes - f.bytes) / (l.t - f.t) }
        let avg = now > 0 ? bytes / now : 0
        let remaining = Double(totalBytes - failedBytes) - bytes
        let eta = avg > 1 ? remaining / avg : .infinity

        let fraction: Double = totalBytes > 0
            ? min(1, (bytes + Double(failedBytes)) / Double(totalBytes))
            : (totalItems > 0 ? Double(doneItems) / Double(totalItems) : 1)

        var text = String(format: " %5.1f%%  %d/%d  %@/%@  ↓ %@/s  ETA %@",
                          fraction * 100, doneItems, totalItems,
                          fmtBytes(bytes), fmtBytes(Double(totalBytes)), fmtBytes(speed), fmtDuration(eta))
        if failedItems > 0 { text += "  ✗ \(failedItems)" }

        let barWidth = max(10, min(40, width - text.count - 3))
        let filled = Int((fraction * Double(barWidth)).rounded(.down))
        let bar = "[" + String(repeating: "█", count: filled) + String(repeating: "░", count: barWidth - filled) + "]"
        let full = bar + text
        return full.count > width - 1 ? String(full.prefix(width - 1)) : full
    }
}
