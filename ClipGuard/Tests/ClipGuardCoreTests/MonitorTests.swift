import Testing
@testable import ClipGuardCore

@Suite("Monitor")
struct MonitorTests {
    final class Env {
        var count = 0
        let clock = ManualScheduler()
        let logs = LogCapture()
        var changed: [Int] = []
        var broken: [Source] = []
        lazy var monitor: Monitor = {
            let m = Monitor(readCount: { [unowned self] in self.count }, label: "pb",
                            scheduler: clock, log: logs.sink)
            m.activeEventSources = [.swizzle, .xpc]
            m.onChange = { [unowned self] in self.changed.append($0) }
            m.onBroken = { [unowned self] in self.broken.append($0) }
            return m
        }()
        init(start: Int = 100) {
            count = start
            _ = monitor
        }
    }

    // MARK: dedup / coalescing

    @Test func duplicateSignalsForOneChangeAreHandledOnce() {
        let e = Env()
        e.count = 101
        e.monitor.signal(.xpc)
        e.monitor.signal(.swizzle)
        e.monitor.signal(.xpc)
        e.clock.advance(by: 1)
        #expect(e.monitor.changes == 1)
        #expect(e.changed == [101])
        #expect(e.monitor.firstBy[.xpc] == 1)
        #expect(e.monitor.firstBy[.swizzle] == nil)
    }

    @Test func signalWithoutChangeDoesNothing() {
        let e = Env()
        e.monitor.signal(.xpc)
        e.clock.advance(by: 1)
        #expect(e.monitor.changes == 0)
        #expect(e.changed.isEmpty)
        #expect(e.monitor.duplicateSignals >= 1)
    }

    @Test func multiStepJumpCountsEveryStep() {
        let e = Env()
        e.count = 102  // TeamViewer bumps by 2
        e.monitor.signal(.xpc)
        e.clock.advance(by: 1)
        #expect(e.monitor.changes == 2)
        #expect(e.changed == [102])
    }

    // MARK: follow-ups

    @Test func followupCatchesSecondWriteRightAfterEvent() {
        let e = Env()
        e.count = 101
        e.monitor.signal(.swizzle)
        e.clock.advance(by: 0.005)
        e.count = 102                  // second write lands before the +15 ms follow-up
        e.clock.advance(by: 0.02)
        #expect(e.changed == [101, 102])
        #expect(e.monitor.firstBy[.followup] == 1)
    }

    @Test func followupsAreNotStackedByRepeatedSignals() {
        let e = Env()
        for _ in 0..<20 {
            e.monitor.signal(.xpc)
            e.clock.advance(by: 0.001)
        }
        e.clock.advance(by: 1)
        #expect(e.clock.pendingCount == 0)
    }

    @Test func pollOnlySignalDoesNotScheduleFollowups() {
        let e = Env()
        e.monitor.signal(.poll)
        e.clock.flush()
        #expect(e.clock.pendingCount == 0)
    }

    // MARK: poll as last resort

    @Test func changeFoundByPollIsFlagged() {
        let e = Env()
        e.count = 101
        e.monitor.signal(.poll)
        e.clock.advance(by: 1)
        #expect(e.monitor.pollCaught == 1)
        #expect(e.logs.has("兩種事件都沒通知"))
    }

    // MARK: health

    /// One burst: a change that `sources` signal, then the burst window closes.
    func burst(_ e: Env, _ sources: [Source]) {
        e.count += 1
        for s in sources { e.monitor.signal(s) }
        e.clock.advance(by: 0.5)
    }

    @Test func sourceMissingThreeBurstsIsDeclaredDownOnce() {
        let e = Env()
        burst(e, [.xpc])
        burst(e, [.xpc])
        #expect(e.broken.isEmpty)
        burst(e, [.xpc])
        #expect(e.broken == [.swizzle])
        #expect(e.monitor.down == [.swizzle])
        #expect(e.logs.count("做法1 判定失效") == 1)
        #expect(e.monitor.changes == 3)
    }

    @Test func downSourceIsQuietAndRetriedEveryTenMisses() {
        let e = Env()
        for _ in 0..<3 { burst(e, [.xpc]) }
        let linesAfterDown = e.logs.lines.filter { $0.contains("做法1") }.count
        for _ in 0..<20 { burst(e, [.xpc]) }
        #expect(e.logs.lines.filter { $0.contains("做法1") }.count == linesAfterDown)  // no spam
        #expect(e.broken.count == 3)  // declared down + 2 retries (after 10 and 20 more misses)
    }

    @Test func downSourceComingBackIsLoggedOnce() {
        let e = Env()
        for _ in 0..<3 { burst(e, [.xpc]) }
        burst(e, [.xpc, .swizzle])
        #expect(e.monitor.down.isEmpty)
        #expect(e.logs.count("做法1 恢復正常") == 1)
        burst(e, [.xpc, .swizzle])
        #expect(e.logs.count("做法1 恢復正常") == 1)
    }

    @Test func singleMissThenRecoveryResetsCounter() {
        let e = Env()
        burst(e, [.xpc])
        burst(e, [.xpc])
        burst(e, [.xpc, .swizzle])
        burst(e, [.xpc])
        burst(e, [.xpc])
        #expect(e.broken.isEmpty)
    }

    @Test func inactiveSourceIsNeverJudged() {
        let e = Env()
        e.monitor.activeEventSources = [.xpc]
        for _ in 0..<10 { burst(e, [.xpc]) }
        #expect(e.broken.isEmpty)
        #expect(!e.logs.has("做法1"))
    }

    @Test func changesWithinOneWindowAreOneBurst() {
        let e = Env()
        // three changes inside 0.3 s, swizzle silent: counts as ONE miss
        for _ in 0..<3 {
            e.count += 1
            e.monitor.signal(.xpc)
            e.clock.advance(by: 0.05)
        }
        e.clock.advance(by: 1)
        #expect(e.logs.count("做法1 這次沒有通知") == 1)
        #expect(e.broken.isEmpty)
    }

    @Test func quietModeHidesPerChangeLinesButKeepsWarnings() {
        let e = Env()
        e.monitor.quietChanges = true
        e.count = 101
        e.monitor.signal(.xpc)
        e.clock.advance(by: 1)
        #expect(!e.logs.has("先發現"))
        e.count = 102
        e.monitor.signal(.poll)
        e.clock.advance(by: 1)
        #expect(e.logs.has("兩種事件都沒通知"))
    }
}
