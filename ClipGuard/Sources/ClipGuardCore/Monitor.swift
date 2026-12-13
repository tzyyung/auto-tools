import Foundation

public enum Source: String, CaseIterable {
    case swizzle = "做法1"
    case xpc = "做法2"
    case followup = "補查"
    case poll = "定時檢查"
    case wake = "醒來"

    var isEvent: Bool { self == .swizzle || self == .xpc }
}

/// Single handler for every change signal. All methods must be called on the
/// scheduler's queue.
///
/// - Signals arriving together are coalesced into one changeCount read.
/// - A change is acted on only when changeCount differs from the last one seen,
///   so duplicate signals from several sources are harmless.
/// - After an event signal, re-read once more after `followupDelays` to catch
///   a second write right behind the first. (An earlier prototype that read on
///   every raw signal missed changes without it; this coalescing version was
///   measured to need it for nothing else — 5/5 runs, 0 jumps without it.)
/// - Health: each burst of changes records which event sources signalled. A
///   source missing 3 bursts in a row is declared down (recovery attempted,
///   logging goes quiet), retried every 10 further misses, and logged once
///   when it comes back.
public final class Monitor {
    public let label: String
    private let readCount: () -> Int
    private let scheduler: Scheduler
    private let log: (String) -> Void

    public var followupDelays: [Double] = [0.015]
    public var burstWindow: Double = 0.3
    public var quietChanges = false
    public var activeEventSources = Set<Source>()
    public var onBroken: ((Source) -> Void)?
    public var onChange: ((Int) -> Void)?

    public static let missesBeforeDown = 3
    public static let retryEveryWhileDown = 10

    private var last: Int
    private var pending: [Source] = []
    private var drainScheduled = false
    private var followupsPending = false
    private var burstOpen = false
    private var burstCredited = Set<Source>()
    private var misses: [Source: Int] = [:]

    public private(set) var down = Set<Source>()
    public private(set) var changes = 0
    public private(set) var firstBy: [Source: Int] = [:]
    public private(set) var duplicateSignals = 0
    public private(set) var recoveries = 0
    public private(set) var pollCaught = 0
    /// Detections where changeCount moved by more than 1: intermediate
    /// changes were not caught when they happened (normal for TeamViewer's
    /// double write; a miss for writers that bump by exactly 1).
    public private(set) var jumps = 0

    public init(readCount: @escaping () -> Int, label: String, scheduler: Scheduler,
                log: @escaping (String) -> Void = Log.line) {
        self.readCount = readCount
        self.label = label
        self.scheduler = scheduler
        self.log = log
        self.last = readCount()  // also arms 做法1 for this pasteboard
    }

    public func signal(_ s: Source) {
        if !pending.contains(s) { pending.append(s) }
        guard !drainScheduled else {
            duplicateSignals += 1
            return
        }
        drainScheduled = true
        scheduler.async { [weak self] in self?.drain() }
    }

    private func drain() {
        drainScheduled = false
        let sources = pending
        pending = []
        guard let first = sources.first else { return }
        let cc = readCount()  // re-reading re-arms 做法1
        if cc != last {
            let old = last
            last = cc
            changes += max(cc - old, 1)
            if cc - old > 1 { jumps += 1 }
            firstBy[first, default: 0] += 1
            if first == .poll {
                pollCaught += 1
                log("⚠️ \(label) \(old) → \(cc)：兩種事件都沒通知，是定時檢查發現的")
            } else if !quietChanges {
                log("\(label) \(old) → \(cc)（\(first.rawValue) 先發現）")
            }
            onChange?(cc)
            if !burstOpen {
                burstOpen = true
                burstCredited = []
                scheduler.after(burstWindow) { [weak self] in self?.closeBurst() }
            }
        } else if sources.contains(where: { $0.isEvent }) {
            duplicateSignals += 1
        }
        if burstOpen {
            for s in sources where s.isEvent { burstCredited.insert(s) }
        }
        if sources.contains(where: { $0.isEvent || $0 == .wake }) {
            scheduleFollowups()
        }
    }

    private func scheduleFollowups() {
        guard !followupsPending, let maxDelay = followupDelays.max() else { return }
        followupsPending = true
        for d in followupDelays {
            scheduler.after(d) { [weak self] in self?.signal(.followup) }
        }
        scheduler.after(maxDelay) { [weak self] in self?.followupsPending = false }
    }

    private func closeBurst() {
        burstOpen = false
        for src in [Source.swizzle, .xpc] where activeEventSources.contains(src) {
            if burstCredited.contains(src) {
                if down.remove(src) != nil || (misses[src] ?? 0) > 0 {
                    log("\(src.rawValue) 恢復正常")
                }
                misses[src] = 0
                continue
            }
            let n = (misses[src] ?? 0) + 1
            misses[src] = n
            if down.contains(src) {
                if n % Self.retryEveryWhileDown == 0 {
                    recoveries += 1
                    onBroken?(src)
                }
                continue
            }
            log("\(src.rawValue) 這次沒有通知（連續 \(n) 次）")
            if n >= Self.missesBeforeDown {
                down.insert(src)
                misses[src] = 0
                recoveries += 1
                log("\(src.rawValue) 判定失效，改由另一種方式負責；背景會繼續嘗試恢復")
                onBroken?(src)
            }
        }
    }

    public func summary() -> String {
        let f = firstBy.map { "\($0.key.rawValue) \($0.value)" }.sorted().joined(separator: "、")
        return "變動 \(changes) 次｜先發現：\(f.isEmpty ? "無" : f)｜重複通知已略過 \(duplicateSignals)｜嘗試恢復 \(recoveries) 次"
    }
}
