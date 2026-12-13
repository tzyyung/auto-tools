import Foundation

/// Timestamped log lines. `sink` is replaceable so tests can capture output.
public enum Log {
    public static var sink: (String) -> Void = { line in
        print(line)
        fflush(stdout)
    }

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    public static func line(_ s: String) {
        sink("\(formatter.string(from: Date())) \(s)")
    }
}

/// Append-only log file with one-step rotation: when the next line would push
/// the file past `maxBytes`, it is renamed to `<path>.1` (replacing the older
/// one) and a fresh file is started. Never throws or crashes on I/O errors
/// (disk full, file removed): the line is dropped instead.
public final class RotatingFileLog {
    public let path: String
    private let maxBytes: Int
    private var handle: FileHandle?
    private var size = 0
    private let lock = NSLock()

    /// Returns nil if the file can't be created or opened.
    public init?(path: String, maxBytes: Int) {
        self.path = path
        self.maxBytes = max(maxBytes, 1024)
        guard open() else { return nil }
    }

    deinit { try? handle?.close() }

    private func open() -> Bool {
        let fm = FileManager.default
        let dir = (path as NSString).deletingLastPathComponent
        if !dir.isEmpty {
            try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        }
        // Owner-only: the log lists when the clipboard changed and its formats.
        if !fm.fileExists(atPath: path) {
            guard fm.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600]) else { return false }
        }
        guard let h = FileHandle(forWritingAtPath: path) else { return false }
        guard let end = try? h.seekToEnd() else { try? h.close(); return false }
        handle = h
        size = Int(end)
        return true
    }

    private func rotate() {
        try? handle?.close()
        handle = nil
        let fm = FileManager.default
        let old = path + ".1"
        try? fm.removeItem(atPath: old)
        try? fm.moveItem(atPath: path, toPath: old)
        _ = open()
    }

    public func write(_ line: String) {
        let data = Data((line + "\n").utf8)
        lock.lock()
        defer { lock.unlock() }
        if size > 0, size + data.count > maxBytes { rotate() }
        if handle == nil, !open() { return }
        do {
            try handle?.write(contentsOf: data)
            size += data.count
        } catch {
            // e.g. the file was deleted or the disk is full: reopen next time.
            try? handle?.close()
            handle = nil
        }
    }
}

/// Where Monitor/Prefetcher run their bookkeeping. Production uses the main
/// queue; unit tests use a manual clock so timing logic is deterministic.
public protocol Scheduler: AnyObject {
    func async(_ work: @escaping () -> Void)
    func after(_ seconds: Double, _ work: @escaping () -> Void)
}

public final class MainScheduler: Scheduler {
    public init() {}
    public func async(_ work: @escaping () -> Void) {
        DispatchQueue.main.async(execute: work)
    }
    public func after(_ seconds: Double, _ work: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
}

/// Test helpers may only touch pasteboards whose name starts with this prefix.
/// An allow-list, not a deny-list: NSPasteboard(name: "Apple CFPasteboard general")
/// is the user's clipboard, and find/drag/font/ruler are system pasteboards.
public enum TestPasteboard {
    public static let prefix = "cg-test-"
    public static func isAllowed(_ name: String) -> Bool {
        name.hasPrefix(prefix) && name.count > prefix.count
    }
}
