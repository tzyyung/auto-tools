import Foundation
import Testing
@testable import ClipGuardCore

@Suite("Prefetcher")
struct PrefetcherTests {
    static let tv = "com.teamviewer.TVClipboard"

    final class Env {
        let pb = FakePasteboard()
        let clock = ManualScheduler()
        let exec = ManualExecutor()
        let logs = LogCapture()
        lazy var p = Prefetcher(source: pb, timeout: 10, scheduler: clock,
                                background: exec.executor, log: logs.sink)
    }

    // MARK: who gets read

    @Test func teamViewerContentIsReadExceptTheMarker() {
        let e = Env()
        e.pb.types = [[Self.tv, "public.utf8-plain-text", "public.utf16-plain-text"]]
        e.p.changed(1)
        e.exec.runAll()
        e.clock.flush()
        #expect(e.pb.readLog == ["public.utf8-plain-text", "public.utf16-plain-text"])
        #expect(e.p.runs == 1)
        #expect(e.logs.has("預先讀取 TeamViewer 內容"))
    }

    @Test func nonTeamViewerContentIsNeverReadWhenRestoreIsOff() {
        let e = Env()
        e.p.restoreEchoes = false
        e.pb.types = [["public.utf8-plain-text"]]
        e.p.changed(1)
        e.exec.runAll()
        #expect(e.pb.readLog.isEmpty)
        #expect(e.p.runs == 0)
    }

    @Test func markerOnlyHasNothingToRead() {
        let e = Env()
        e.pb.types = [[Self.tv]]
        e.p.changed(1)
        #expect(e.exec.jobs.isEmpty)
        #expect(e.p.runs == 0)
    }

    @Test func allItemsAreRead() {
        let e = Env()
        e.pb.types = [[Self.tv, "public.png"], ["public.file-url"]]
        e.p.changed(1)
        e.exec.runAll()
        #expect(e.pb.readLog == ["public.png", "public.file-url"])
    }

    // MARK: empty pasteboard right after the change

    @Test func emptyAtDetectionThenContentArrives() {
        let e = Env()
        e.pb.changeCount = 1
        e.pb.types = []
        e.p.changed(1)
        #expect(e.p.runs == 0)
        e.clock.advance(by: 0.005)
        e.pb.types = [[Self.tv, "public.utf8-plain-text"]]   // entries registered later
        e.clock.advance(by: 0.05)
        e.exec.runAll()
        #expect(e.p.runs == 1)
        #expect(e.pb.readLog == ["public.utf8-plain-text"])
    }

    @Test func emptyRetriesStopWhenAnotherChangeHappens() {
        let e = Env()
        e.pb.changeCount = 1
        e.p.changed(1)
        e.pb.changeCount = 2                                 // newer change takes over
        e.pb.types = [[Self.tv, "public.utf8-plain-text"]]
        e.clock.advance(by: 2)
        #expect(e.p.runs == 0)
    }

    @Test func emptyForeverGivesUpAfterAboutOneSecond() {
        let e = Env()
        e.pb.changeCount = 1
        e.p.changed(1)
        e.clock.advance(by: 5)
        #expect(e.clock.pendingCount == 0)
        #expect(e.p.runs == 0)
    }

    // MARK: stuck reads

    @Test func stuckReadTimesOutAndIsReported() {
        let e = Env()
        e.pb.types = [[Self.tv, "public.utf8-plain-text"]]
        e.p.changed(1)
        e.exec.drop()                     // the read never returns
        e.clock.advance(by: 10.5)
        #expect(e.p.timeouts == 1)
        #expect(e.p.stuck == 1)
        #expect(e.logs.has("超過 10 秒沒完成"))
        #expect(!e.p.paused)
    }

    @Test func lateFinishAfterTimeoutReducesStuckCount() {
        let e = Env()
        e.pb.types = [[Self.tv, "public.utf8-plain-text"]]
        e.p.changed(1)
        e.clock.advance(by: 10.5)         // timeout fires first
        e.exec.runAll()                   // then the read finally returns
        e.clock.flush()
        #expect(e.p.timeouts == 1)
        #expect(e.p.stuck == 0)
        #expect(e.logs.has("在逾時之後才完成"))
    }

    @Test func finishBeforeTimeoutCancelsTimeout() {
        let e = Env()
        e.pb.types = [[Self.tv, "public.utf8-plain-text"]]
        e.p.changed(1)
        e.exec.runAll()
        e.clock.advance(by: 20)
        #expect(e.p.timeouts == 0)
        #expect(!e.logs.has("⛔"))
    }

    @Test func fiveStuckInARowPausesPrefetch() {
        let e = Env()
        e.pb.types = [[Self.tv, "public.utf8-plain-text"]]
        for cc in 1...5 {
            e.p.changed(cc)
            e.exec.drop()
            e.clock.advance(by: 11)
        }
        #expect(e.p.paused)
        #expect(e.logs.has("暫停預先讀取"))
        e.p.changed(6)
        #expect(e.p.runs == 5)            // no more attempts once paused
    }

    @Test func successResetsStuckCounter() {
        let e = Env()
        e.pb.types = [[Self.tv, "public.utf8-plain-text"]]
        for cc in 1...4 {
            e.p.changed(cc)
            e.exec.drop()
            e.clock.advance(by: 11)
        }
        e.p.changed(5)
        e.exec.runAll()
        e.clock.flush()
        #expect(e.p.stuck == 0)
        e.p.changed(6)
        e.exec.drop()
        e.clock.advance(by: 11)
        #expect(!e.p.paused)
    }

    @Test func customMarker() {
        let pb = FakePasteboard()
        let clock = ManualScheduler()
        let exec = ManualExecutor()
        let p = Prefetcher(source: pb, marker: "x.marker", scheduler: clock,
                           background: exec.executor, log: { _ in })
        p.restoreEchoes = false   // this test is about the marker name only
        pb.types = [[Self.tv, "public.utf8-plain-text"]]
        p.changed(1)
        #expect(p.runs == 0)
        pb.types = [["x.marker", "public.utf8-plain-text"]]
        p.changed(2)
        #expect(p.runs == 1)
    }
}
