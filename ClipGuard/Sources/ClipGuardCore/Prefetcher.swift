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
    /// Replace the contents with real data (no promises). Returns the new changeCount.
    func write(_ items: [[(type: String, data: Data)]]) -> Int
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
    public func write(_ items: [[(type: String, data: Data)]]) -> Int {
        pasteboard.clearContents()
        let objects: [NSPasteboardItem] = items.map { entries in
            let item = NSPasteboardItem()
            for e in entries { item.setData(e.data, forType: NSPasteboard.PasteboardType(e.type)) }
            return item
        }
        pasteboard.writeObjects(objects)
        return pasteboard.changeCount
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
/// Echo restore: a copy made on the Mac can come back as TeamViewer's own
/// placeholder (2 PCs × 2 connections: connection 1 writes it into the PC,
/// connection 2 sees that PC's clipboard change and sends it back). That
/// placeholder's data depends on the Mac's original, which it just replaced, so
/// any read of it waits forever — the hang of 2026-12-14 22:07:44 (placeholder
/// 136 ms after a Mac screenshot, TeamViewer's own read 13 ms later). So the
/// Mac's copy is kept in memory for `echoWindow`, and a placeholder of the same
/// kind arriving within it is replaced by the original right away (writing back
/// takes ~1–4 ms for 3–8 MB) and never read. At most `maxRestores` times per copy,
/// so a copy that keeps coming back can't ping-pong forever. Contents are never
/// logged or written anywhere else.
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

    public static let echoWindow = 1.0
    public static let maxRestores = 2
    public var restoreEchoes = true
    public var maxStoredBytes = 64 * 1_048_576
    /// Only the kinds TeamViewer carries (its placeholders on 2026-12-14 were
    /// utf8/utf16 text and png). Reading every type would make apps like Excel
    /// render all their lazy formats (PDF, images…) on every copy.
    public var keptTypes: Set<String> = [
        "public.utf8-plain-text", "public.utf16-plain-text", "public.utf16-external-plain-text",
        "public.rtf", "public.html", "public.png", "public.tiff",
    ]
    public private(set) var restores = 0
    public var holdsMacCopy: Bool { macCopy?.items != nil }

    private final class MacCopy {
        let types: Set<String>
        let at = Date()
        var items: [[(type: String, data: Data)]]?   // nil while being read, or too large
        var tooLarge = false
        var restores = 0
        var token = 0
        init(types: Set<String>) { self.types = types }
    }
    private var macCopy: MacCopy?
    private var ownWrites: [Int] = []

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
        if ownWrites.contains(cc) { return }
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
        guard snap.types.contains(where: { $0.contains(marker) }) else {
            if restoreEchoes { keepMacCopy(snap) }
            return
        }
        if restoreEchoes, cameBack(cc, snap) { return }
        guard !paused else { return }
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
                    if self.paused, self.stuck == 0 {
                        self.paused = false
                        self.log("預先讀取已恢復（所有逾時工作都已完成）")
                    }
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

    // MARK: echo restore

    private func keepMacCopy(_ snap: PasteboardSnapshot) {
        let kept = keptTypes
        let types = snap.types.map { $0.filter { kept.contains($0) } }
        let all = Set(types.joined())
        guard !all.isEmpty else { macCopy = nil; return }   // nothing TeamViewer would carry
        let copy = MacCopy(types: all)
        macCopy = copy
        scheduleDrop(copy)
        let read = snap.read, limit = maxStoredBytes
        background { [scheduler] in
            var items: [[(type: String, data: Data)]] = []
            var total = 0
            var tooLarge = false
            outer: for (i, ts) in types.enumerated() {
                var entries: [(type: String, data: Data)] = []
                for t in ts {
                    guard let d = read(i, t) else { continue }
                    total += d.count
                    if total > limit { tooLarge = true; break outer }
                    entries.append((t, d))
                }
                if !entries.isEmpty { items.append(entries) }
            }
            scheduler.async { [weak self] in
                guard let self, self.macCopy === copy else { return }  // newer copy or dropped
                if tooLarge { copy.tooLarge = true } else { copy.items = items }
            }
        }
    }

    /// Forget the copy `echoWindow` after the last copy or restore.
    private func scheduleDrop(_ copy: MacCopy) {
        copy.token += 1
        let token = copy.token
        scheduler.after(Self.echoWindow) { [weak self] in
            guard let self, self.macCopy === copy, copy.token == token else { return }
            self.macCopy = nil
        }
    }

    /// True when this placeholder is the Mac's copy coming back: handled here, never read.
    private func cameBack(_ cc: Int, _ snap: PasteboardSnapshot) -> Bool {
        guard let copy = macCopy else { return false }
        let incoming = Set(snap.types.joined()).subtracting([marker])
        guard !incoming.isDisjoint(with: copy.types) else { return false }
        let ms = Int(Date().timeIntervalSince(copy.at) * 1000)
        guard let items = copy.items else {
            log(copy.tooLarge
                ? "⚠️ 第 \(cc) 次變動：剛複製的內容被 TeamViewer 蓋掉（\(ms) ms 後），內容太大沒有保留，無法換回"
                : "⚠️ 第 \(cc) 次變動：剛複製的內容被 TeamViewer 蓋掉（\(ms) ms 後），內容還沒存好，無法換回")
            return true
        }
        guard copy.restores < Self.maxRestores else {
            if copy.restores == Self.maxRestores {
                copy.restores += 1
                log("⛔ 第 \(cc) 次變動：剛複製的內容換回 \(Self.maxRestores) 次又被蓋掉，不再換回")
            }
            return true
        }
        copy.restores += 1
        restores += 1
        let t0 = Date()
        let written = source.write(items)
        let writeMs = Date().timeIntervalSince(t0) * 1000
        ownWrites.append(written)
        if ownWrites.count > 8 { ownWrites.removeFirst() }
        scheduleDrop(copy)
        log(String(format: "↩︎ 第 %d 次變動：剛複製的內容被 TeamViewer 蓋掉（%d ms 後），已換回（第 %d 次，寫回 %.1f ms）",
                   cc, ms, copy.restores, writeMs))
        return true
    }
}
