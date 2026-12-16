import Foundation

// MARK: - Console (screen output + optional log file)

/// Writes to the terminal (with one live status line) and, for warnings, errors and
/// statistics, also to the log file. Successful exports are never written to the log.
final class Console: @unchecked Sendable {
    static let shared = Console()
    private let lock = NSLock()
    private var statusLine = ""
    /// Our own copy of the terminal, so stderr itself can be redirected to capture macOS messages.
    private let outFD: Int32 = dup(STDERR_FILENO)
    let isTTY: Bool
    private var logHandle: FileHandle?
    private(set) var warnings = 0
    private(set) var errors = 0
    private let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    private init() { isTTY = isatty(outFD) != 0 }

    enum Kind { case screen, stats, warning, error }

    /// `.screen`: terminal only. `.stats`: terminal + log. `.warning` / `.error`: terminal + log, counted.
    func log(_ s: String, _ kind: Kind = .screen) {
        lock.lock(); defer { lock.unlock() }
        if isTTY && !statusLine.isEmpty { write("\r\u{1B}[2K") }
        write(s + "\n")
        if isTTY && !statusLine.isEmpty { write(statusLine) }
        switch kind {
        case .screen: return
        case .stats: break
        case .warning: warnings += 1
        case .error: errors += 1
        }
        writeToLog(s, kind)
    }

    func warn(_ s: String) { log(s, .warning) }
    func error(_ s: String) { log(s, .error) }

    /// Only in the log file (e.g. the run header).
    func fileOnly(_ s: String) {
        lock.lock(); defer { lock.unlock() }
        writeToLog(s, .stats)
    }

    private func writeToLog(_ s: String, _ kind: Kind) {
        guard let logHandle else { return }
        let label: String
        switch kind {
        case .warning: label = "WAARSCHUWING "
        case .error: label = "FOUT         "
        default: label = ""
        }
        let stamp = stampFormatter.string(from: Date())
        var text = ""
        var lines = s.split(separator: "\n", omittingEmptySubsequences: false)
        while lines.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeFirst() }
        for (i, line) in lines.enumerated() {
            text += i == 0 ? "\(stamp)  \(label)\(line)\n" : "                     \(line)\n"
        }
        logHandle.write(text.data(using: .utf8)!)
    }

    func attachLogFile(_ url: URL) throws {
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        let h = try FileHandle(forWritingTo: url)
        h.seekToEndOfFile()
        lock.lock(); logHandle = h; lock.unlock()
    }

    /// Redirects stderr, so messages that macOS frameworks print (e.g. from Photos or iCloud)
    /// are shown on screen as before and also end up in the log as warnings.
    func captureSystemMessages() {
        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else { return }
        dup2(fds[1], STDERR_FILENO)
        close(fds[1])
        let reader = FileHandle(fileDescriptor: fds[0], closeOnDealloc: true)
        Thread.detachNewThread { [self] in
            var buffer = Data()
            while true {
                let chunk = reader.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let nl = buffer.firstIndex(of: 0x0A) {
                    let line = String(decoding: buffer[buffer.startIndex..<nl], as: UTF8.self)
                    buffer.removeSubrange(buffer.startIndex...nl)
                    let t = line.trimmingCharacters(in: .whitespaces)
                    if !t.isEmpty { self.warn("macOS: \(t)") }
                }
            }
        }
    }

    func status(_ s: String) {
        lock.lock(); defer { lock.unlock() }
        guard isTTY else { return }
        statusLine = s
        write("\r\u{1B}[2K" + s)
    }

    func endStatus() {
        lock.lock(); defer { lock.unlock() }
        if isTTY && !statusLine.isEmpty { write("\n") }
        statusLine = ""
    }

    private func write(_ s: String) {
        let d = s.data(using: .utf8)!
        d.withUnsafeBytes { buf in
            var off = 0
            while off < buf.count {
                let n = Darwin.write(outFD, buf.baseAddress! + off, buf.count - off)
                if n <= 0 { break }
                off += n
            }
        }
    }

    func terminalWidth() -> Int {
        var w = winsize()
        if ioctl(outFD, TIOCGWINSZ, &w) == 0, w.ws_col > 0 { return Int(w.ws_col) }
        return 100
    }
}

// MARK: - Small thread-safe helpers

final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    /// Sets the flag; returns true if it was already set.
    @discardableResult func set() -> Bool { lock.lock(); defer { lock.unlock() }; let old = value; value = true; return old }
}

final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func run(_ f: () -> Void) {
        lock.lock(); let first = !done; done = true; lock.unlock()
        if first { f() }
    }
}

final class Activity: @unchecked Sendable {
    private let lock = NSLock()
    private var last = Date()
    func touch() { lock.lock(); last = Date(); lock.unlock() }
    var idle: TimeInterval { lock.lock(); defer { lock.unlock() }; return Date().timeIntervalSince(last) }
}

// MARK: - Formatting

func fmtBytes(_ b: Double) -> String {
    let units = ["B", "KB", "MB", "GB", "TB"]
    var v = max(0, b), u = 0
    while v >= 1000 && u < units.count - 1 { v /= 1000; u += 1 }
    return u == 0 ? "\(Int(v)) B" : String(format: "%.1f %@", v, units[u])
}

func fmtDuration(_ s: Double) -> String {
    guard s.isFinite, s >= 0, s < 360_000 else { return "--:--" }
    let t = Int(s)
    return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60)
                     : String(format: "%02d:%02d", t / 60, t % 60)
}

/// Makes a string safe to use as a single file or folder name.
func sanitizeName(_ name: String, fallback: String) -> String {
    var s = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
    s = String(String.UnicodeScalarView(s.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }))
    s = s.trimmingCharacters(in: .whitespacesAndNewlines)
    if s.hasPrefix(".") { s = "_" + s.dropFirst() }
    if s.isEmpty { s = fallback }
    if s.utf8.count > 200 {
        let ext = (s as NSString).pathExtension
        let base = String((s as NSString).deletingPathExtension.prefix(120))
        s = ext.isEmpty ? base : base + "." + ext
    }
    return s
}

func uniqueName(_ name: String, in used: inout Set<String>) -> String {
    var candidate = name, n = 2
    while used.contains(candidate.lowercased()) { candidate = "\(name) (\(n))"; n += 1 }
    used.insert(candidate.lowercased())
    return candidate
}
