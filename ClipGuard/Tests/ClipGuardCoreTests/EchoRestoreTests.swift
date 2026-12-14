import Foundation
import Testing
@testable import ClipGuardCore

/// The hang of 2026-12-14 22:07:44: a Mac screenshot was replaced 136 ms later by
/// TeamViewer's own placeholder (the same content coming back through a second
/// connection to the same PC). That placeholder's data depends on the Mac's
/// original, which is gone, so whoever reads it waits forever. The fix: keep the
/// Mac's own copy briefly and put it back when such a placeholder lands on it.
@Suite("Echo restore")
struct EchoRestoreTests {
    static let tv = "com.teamviewer.TVClipboard"
    static let png = "public.png"
    static let text = "public.utf8-plain-text"
    static let shot = Data(repeating: 7, count: 100)

    final class Env {
        let pb = FakePasteboard()
        let clock = ManualScheduler()
        let exec = ManualExecutor()
        let logs = LogCapture()
        lazy var p = Prefetcher(source: pb, timeout: 10, scheduler: clock,
                                background: exec.executor, log: logs.sink)

        /// The Mac copies something (not TeamViewer); its copy is kept once the background read runs.
        func macCopies(_ types: [String], data: Data = EchoRestoreTests.shot) {
            pb.changeCount += 1
            pb.types = [types]
            for t in types { pb.data[t] = data }
            p.changed(pb.changeCount)
            exec.runAll()
            clock.flush()
        }

        /// TeamViewer puts its placeholder on the pasteboard (its write bumps changeCount by 2).
        func teamViewerWrites(_ types: [String], after seconds: Double) {
            clock.advance(by: seconds)
            pb.changeCount += 2
            pb.types = [[EchoRestoreTests.tv] + types]
            pb.readLog = []
            p.changed(pb.changeCount)
        }
    }

    @Test func placeholderRightAfterMacCopyIsReplacedByTheOriginal() {
        let e = Env()
        e.macCopies([Self.png])
        e.teamViewerWrites([Self.png], after: 0.136)
        #expect(e.pb.writes.count == 1)
        #expect(e.pb.writes.first?.first?[Self.png] == Self.shot)
        #expect(e.pb.types == [[Self.png]])          // the placeholder is gone
        #expect(e.p.restores == 1)
        #expect(e.logs.has("換回"))
    }

    @Test func placeholderThatCameBackIsNeverRead() {
        // Asking TeamViewer for it would wait forever and freeze its main thread too.
        let e = Env()
        e.macCopies([Self.png])
        e.teamViewerWrites([Self.png], after: 0.136)
        #expect(e.pb.readLog.isEmpty)
        #expect(e.exec.jobs.isEmpty)
        #expect(e.p.runs == 0)
    }

    @Test func restoreHappensWithoutWaitingForTheClock() {
        // TeamViewer read its own placeholder 13 ms after writing it.
        let e = Env()
        e.macCopies([Self.png])
        e.teamViewerWrites([Self.png], after: 0.136)
        #expect(e.pb.writes.count == 1)              // before any further clock advance
    }

    @Test func ownWriteIsNotTreatedAsANewMacCopy() {
        let e = Env()
        e.macCopies([Self.png])
        e.teamViewerWrites([Self.png], after: 0.136)
        e.pb.readLog = []
        e.p.changed(e.pb.changeCount)                // the change our own write caused
        e.exec.runAll()
        e.clock.flush()
        #expect(e.pb.readLog.isEmpty)
        #expect(e.pb.writes.count == 1)
    }

    @Test func comingBackAgainIsRestoredOnceMoreThenLeftAlone() {
        let e = Env()
        e.macCopies([Self.png])
        e.teamViewerWrites([Self.png], after: 0.136)
        e.p.changed(e.pb.changeCount)                // our write
        e.teamViewerWrites([Self.png], after: 0.136) // comes back again
        e.p.changed(e.pb.changeCount)
        e.teamViewerWrites([Self.png], after: 0.136) // and again
        #expect(e.pb.writes.count == Prefetcher.maxRestores)
        #expect(e.logs.has("不再換回"))
        #expect(e.p.runs == 0)                       // still never asks TeamViewer for it
    }

    @Test func placeholderLongAfterMacCopyIsRealContentFromThePC() {
        let e = Env()
        e.macCopies([Self.png])
        e.teamViewerWrites([Self.png], after: 1.5)
        #expect(e.pb.writes.isEmpty)
        e.exec.runAll()
        #expect(e.p.runs == 1)                       // normal prefetch
        #expect(e.pb.readLog == [Self.png])
    }

    @Test func differentKindOfContentIsRealContentFromThePC() {
        let e = Env()
        e.macCopies([Self.text])
        e.teamViewerWrites([Self.png], after: 0.136)
        #expect(e.pb.writes.isEmpty)
        #expect(e.p.runs == 1)
    }

    @Test func textComingBackIsRestoredToo() {
        let e = Env()
        e.macCopies([Self.text, "public.utf16-plain-text"])
        e.teamViewerWrites([Self.text, "public.utf16-plain-text"], after: 0.2)
        #expect(e.pb.writes.count == 1)
        #expect(e.pb.writes.first?.first?.keys.sorted() == [Self.text, "public.utf16-plain-text"].sorted())
    }

    @Test func macCopyNotStoredYetIsLeftAloneAndNotRead() {
        let e = Env()
        e.pb.changeCount = 1
        e.pb.types = [[Self.png]]
        e.p.changed(1)                               // background read not run yet
        e.teamViewerWrites([Self.png], after: 0.136)
        #expect(e.pb.writes.isEmpty)
        #expect(e.p.runs == 0)
        #expect(e.logs.has("還沒存好"))
    }

    @Test func storedCopyIsDroppedSoonAfterwards() {
        let e = Env()
        e.macCopies([Self.png])
        #expect(e.p.holdsMacCopy)
        e.clock.advance(by: Prefetcher.echoWindow + 0.1)
        #expect(!e.p.holdsMacCopy)
    }

    @Test func storedCopyStaysWhileItKeepsComingBack() {
        let e = Env()
        e.macCopies([Self.png])
        e.teamViewerWrites([Self.png], after: 0.9)
        e.p.changed(e.pb.changeCount)
        e.teamViewerWrites([Self.png], after: 0.9)   // 1.8 s after the copy, 0.9 s after the restore
        #expect(e.pb.writes.count == 2)
    }

    @Test func tooLargeIsNotStored() {
        let e = Env()
        e.p.maxStoredBytes = 50
        e.macCopies([Self.png])                      // 100 bytes
        #expect(!e.p.holdsMacCopy)
        e.teamViewerWrites([Self.png], after: 0.136)
        #expect(e.pb.writes.isEmpty)
    }

    @Test func turnedOffMeansMacContentIsNeverRead() {
        let e = Env()
        e.p.restoreEchoes = false
        e.macCopies([Self.png])
        #expect(e.pb.readLog.isEmpty)
        e.teamViewerWrites([Self.png], after: 0.136)
        #expect(e.pb.writes.isEmpty)
    }

    @Test func onlyKindsTeamViewerCarriesAreRead() {
        let e = Env()
        e.macCopies([Self.text, "com.adobe.pdf", "com.microsoft.excel.xls"])
        #expect(e.pb.readLog == [Self.text])
        e.teamViewerWrites([Self.text], after: 0.136)
        #expect(e.pb.writes.first?.first?.keys.sorted() == [Self.text])
    }

    @Test func copyWithNothingTeamViewerCarriesIsNotKept() {
        let e = Env()
        e.macCopies(["public.file-url"])
        #expect(e.pb.readLog.isEmpty)
        #expect(!e.p.holdsMacCopy)
    }

    @Test func logNeverContainsTheContent() {
        let e = Env()
        let secret = Data("祕密內容-123".utf8)
        e.macCopies([Self.text], data: secret)
        e.teamViewerWrites([Self.text], after: 0.136)
        #expect(!e.logs.lines.joined().contains("祕密內容"))
    }
}
