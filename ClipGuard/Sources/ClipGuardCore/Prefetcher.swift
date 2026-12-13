import AppKit

/// What the prefetcher needs from a pasteboard, so tests can fake it.
public struct PasteboardSnapshot {
    public let types: [[String]]                    // per item
    public let read: (_ item: Int, _ type: String) -> Data?

    public init(types: [[String]], read: @escaping (Int, String) -> Data?) {
        self.types = types
        self.read = read
    }
}

public protocol PasteboardSource: AnyObject {
    var changeCount: Int { get }
    /// Type lists only; must not trigger promise providers.
    func snapshot() -> PasteboardSnapshot
}

public final class NSPasteboardSource: PasteboardSource {
    public let pasteboard: NSPasteboard
    public init(_ pasteboard: NSPasteboard) { self.pasteboard = pasteboard }
    public var changeCount: Int { pasteboard.changeCount }
    public func snapshot() -> PasteboardSnapshot {
        let items = pasteboard.pasteboardItems ?? []
        return PasteboardSnapshot(types: items.map { $0.types.map(\.rawValue) }) { i, t in
            guard items.indices.contains(i) else { return nil }
            return items[i].data(forType: NSPasteboard.PasteboardType(t))
        }
    }
}

/// The actual fix. When TeamViewer puts a lazy promise on the pasteboard
/// (marked by com.teamviewer.TVClipboard), read every type once right away.
/// A provider is not asked again once a type's data has been supplied
/// (Apple docs; verified with cg-promiser), so TeamViewer's own later read gets
/// the stored data instead of calling its own provider — the self-wait seen in
/// all three hang reports.
///
/// - The pasteboard is often still empty when the change is detected (clear
///   bumps changeCount; entries arrive later without another bump), so an
///   empty pasteboard is re-checked a few times within ~1 s.
/// - Reads run on a background executor with a timeout; a provider that hangs
///   can never block detection. After 5 stuck reads in a row prefetch pauses
///   (bounds the number of abandoned threads).
///
/// `changed` must be called on the scheduler's queue.
public final class Prefetcher {
    public typealias Executor = (@escaping () -> Void) -> Void

    private let source: PasteboardSource
    private let marker: String
    private let timeout: Double
    private let scheduler: Scheduler
    private let background: Executor
    private let log: (String) -> Void

    public var emptyRetryDelays: [Double] = [0.01, 0.03, 0.06, 0.12, 0.25, 0.5]
    public var debug = false
    public static let stuckBeforePause = 5

    public private(set) var runs = 0
    public private(set) var timeouts = 0
    public private(set) var stuck = 0
    public private(set) var paused = false

    /// A fresh serial queue per prefetch, so one stuck read can't delay the next.
    public static let freshQueue: Executor = { work in
        DispatchQueue(label: "check-clipboard.prefetch").async(execute: work)
    }

    public init(source: PasteboardSource, marker: String = "com.teamviewer.TVClipboard",
                timeout: Double = 10, scheduler: Scheduler,
                background: @escaping Executor = Prefetcher.freshQueue,
                log: @escaping (String) -> Void = Log.line) {
        self.source = source
        self.marker = marker
        self.timeout = timeout
        self.scheduler = scheduler
        self.background = background
        self.log = log
    }

    private final class Box {
        private let lock = NSLock()
        private var _current = ""
        var finished = false  // scheduler queue only
        var current: String {
            get { lock.lock(); defer { lock.unlock() }; return _current }
            set { lock.lock(); _current = newValue; lock.unlock() }
        }
    }

    public func changed(_ cc: Int, attempt: Int = 0) {
        guard !paused else { return }
        let snap = source.snapshot()
        if debug {
            log("［除錯］第 \(cc) 次變動（第 \(attempt + 1) 次看）：\(snap.types.count) 項，格式 \(snap.types)")
        }
        if snap.types.isEmpty {
            guard attempt < emptyRetryDelays.count else { return }
            scheduler.after(emptyRetryDelays[attempt]) { [weak self] in
                guard let self, self.source.changeCount == cc else { return }  // newer change handles itself
                self.changed(cc, attempt: attempt + 1)
            }
            return
        }
        guard snap.types.contains(where: { $0.contains(marker) }) else { return }
        var jobs: [(Int, String)] = []
        for (i, types) in snap.types.enumerated() {
            for t in types where t != marker { jobs.append((i, t)) }
        }
        guard !jobs.isEmpty else { return }
        runs += 1
        let box = Box()
        let start = Date()
        let read = snap.read
        background { [scheduler] in
            var slowest = ("", 0)
            var bytes = 0
            for (i, t) in jobs {
                box.current = t
                let t0 = Date()
                let d = read(i, t)
                let ms = Int(Date().timeIntervalSince(t0) * 1000)
                bytes += d?.count ?? 0
                if ms >= slowest.1 { slowest = (t, ms) }
            }
            let elapsed = Int(Date().timeIntervalSince(start) * 1000)
            scheduler.async { [weak self] in
                guard let self else { return }
                if box.finished {  // timeout already fired
                    self.stuck = max(self.stuck - 1, 0)
                    self.log("預先讀取（第 \(cc) 次變動）在逾時之後才完成：\(elapsed) ms")
                } else {
                    box.finished = true
                    self.stuck = 0
                    self.log("預先讀取 TeamViewer 內容（第 \(cc) 次變動）：\(jobs.count) 種格式、\(bytes) bytes、\(elapsed) ms（最慢 \(slowest.0) \(slowest.1) ms）")
                }
            }
        }
        scheduler.after(timeout) { [weak self] in
            guard let self, !box.finished else { return }
            box.finished = true
            self.timeouts += 1
            self.stuck += 1
            self.log("⛔ 預先讀取（第 \(cc) 次變動）超過 \(Int(self.timeout)) 秒沒完成，卡在 \(box.current)：TeamViewer 可能已經卡住")
            if self.stuck >= Self.stuckBeforePause {
                self.paused = true
                self.log("⛔ 連續 \(Self.stuckBeforePause) 次卡住，暫停預先讀取（偵測照常進行）")
            }
        }
    }
}
