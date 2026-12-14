import Foundation
@testable import ClipGuardCore

/// Virtual clock: nothing runs until `advance` is called; work runs in time
/// order (ties in scheduling order), including work scheduled while advancing.
final class ManualScheduler: Scheduler {
    private(set) var now = 0.0
    private var seq = 0
    private var items: [(t: Double, seq: Int, work: () -> Void)] = []

    func async(_ work: @escaping () -> Void) { after(0, work) }
    func after(_ seconds: Double, _ work: @escaping () -> Void) {
        seq += 1
        items.append((now + max(seconds, 0), seq, work))
    }

    func advance(by d: Double) {
        let end = now + d
        while let i = nextIndex(upTo: end) {
            let item = items.remove(at: i)
            now = max(now, item.t)
            item.work()
        }
        now = end
    }

    func flush() { advance(by: 0) }
    var pendingCount: Int { items.count }

    private func nextIndex(upTo end: Double) -> Int? {
        items.indices
            .filter { items[$0].t <= end + 1e-9 }
            .min { (items[$0].t, items[$0].seq) < (items[$1].t, items[$1].seq) }
    }
}

final class LogCapture {
    private(set) var lines: [String] = []
    var sink: (String) -> Void { { [weak self] in self?.lines.append($0) } }
    func count(_ needle: String) -> Int { lines.filter { $0.contains(needle) }.count }
    func has(_ needle: String) -> Bool { count(needle) > 0 }
}

/// Fake pasteboard: tests set changeCount and item types, and control reads.
final class FakePasteboard: PasteboardSource {
    var changeCount = 0
    var types: [[String]] = []
    var readLog: [String] = []
    var data: [String: Data] = [:]

    func snapshot() -> PasteboardSnapshot {
        let t = types
        return PasteboardSnapshot(types: t) { [weak self] _, type in
            self?.readLog.append(type)
            return self?.data[type] ?? Data("x".utf8)
        }
    }

    /// What was written back, in order. Writing replaces the contents and bumps changeCount once.
    var writes: [[[String: Data]]] = []
    func write(_ items: [[(type: String, data: Data)]]) -> Int {
        writes.append(items.map { Dictionary($0.map { ($0.type, $0.data) }, uniquingKeysWith: { a, _ in a }) })
        types = items.map { $0.map(\.type) }
        changeCount += 1
        return changeCount
    }
}

/// Background executor that the test drives: run jobs now, later, or never (stuck).
final class ManualExecutor {
    private(set) var jobs: [() -> Void] = []
    var executor: Prefetcher.Executor { { [weak self] work in self?.jobs.append(work) } }
    func runAll() {
        let j = jobs
        jobs = []
        j.forEach { $0() }
    }
    func drop() { jobs = [] }
}
