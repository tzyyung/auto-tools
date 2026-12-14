// End-to-end scenarios against the real pasteboard server (pboard), using
// NAMED pasteboards only — the user's clipboard is never touched.
// Spawns the built executables: clipguard, cg-writer, cg-promiser.

import AppKit
import Foundation
import Testing

enum Bin {
    /// <package>/.build/debug, found from this file's location.
    static let dir: URL = {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<3 { url.deleteLastPathComponent() }   // Tests/ScenarioTests/file -> package root
        return url.appendingPathComponent(".build/debug")
    }()
    static func path(_ name: String) -> String { dir.appendingPathComponent(name).path }
}

struct Summary: Decodable {
    let changes: Int
    let pollCaught: Int
    let jumps: Int
    let firstBy: [String: Int]
    let recoveries: Int
    let down: [String]
    let prefetchRuns: Int
    let prefetchTimeouts: Int
    let prefetchPaused: Bool
    let restores: Int?
}

struct PromiserResult: Decodable {
    let hung: Bool
    let providerCalls: Int
    let selfRead: Bool
}

final class Running {
    let process = Process()
    private let out = Pipe()
    private var collected = Data()
    private let lock = NSLock()

    init(_ name: String, _ args: [String]) throws {
        process.executableURL = URL(fileURLWithPath: Bin.path(name))
        process.arguments = args
        process.standardOutput = out
        process.standardError = out
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            guard let self, !d.isEmpty else { return }
            self.lock.lock(); self.collected.append(d); self.lock.unlock()
        }
        try process.run()
    }

    func wait() -> String {
        process.waitUntilExit()
        Thread.sleep(forTimeInterval: 0.05)  // let the last chunk drain
        out.fileHandleForReading.readabilityHandler = nil
        let rest = out.fileHandleForReading.readDataToEndOfFile()
        lock.lock(); collected.append(rest); let d = collected; lock.unlock()
        return String(data: d, encoding: .utf8) ?? ""
    }

    func terminate() { if process.isRunning { process.terminate() } }
}

func uniqueName(_ tag: String) -> String { "cg-test-\(tag)-\(UUID().uuidString.prefix(8))" }

func decode<T: Decodable>(_ prefix: String, from output: String, as: T.Type) -> T? {
    guard let line = output.split(separator: "\n").last(where: { $0.hasPrefix(prefix) }) else { return nil }
    return try? JSONDecoder().decode(T.self, from: Data(line.dropFirst(prefix.count).utf8))
}

/// Start clipguard on a named pasteboard, give it time to connect, run `body`, collect its summary.
func withGuard(_ name: String, duration: Double, _ extra: [String] = [],
               _ body: () throws -> Void) throws -> (Summary?, String) {
    let g = try Running("clipguard", ["--pb", name, "--duration", "\(duration)", "--summary-json"] + extra)
    Thread.sleep(forTimeInterval: 1.0)
    defer { g.terminate() }
    try body()
    let out = g.wait()
    return (decode("SUMMARY ", from: out, as: Summary.self), out)
}

func write(_ name: String, count: Int, every gap: Double) throws {
    let w = try Running("cg-writer", [name, "\(count)", "\(gap)"])
    _ = w.wait()
}

@Suite("情境：偵測", .serialized)
struct DetectionScenarios {
    @Test("兩種都開：快速連寫 30 次全部抓到，不靠定時檢查")
    func bothSources() throws {
        let n = uniqueName("both")
        let (s, out) = try withGuard(n, duration: 5) { try write(n, count: 30, every: 0.05) }
        let sum = try #require(s, "沒有 SUMMARY：\(out)")
        #expect(sum.changes == 30)
        #expect(sum.pollCaught == 0)
        #expect(sum.jumps == 0, "有變動沒有被即時抓到")
        #expect(sum.down.isEmpty)
    }

    @Test("只開做法1：30 次全部抓到", arguments: [0.05, 0.15])
    func swizzleOnly(gap: Double) throws {
        let n = uniqueName("m1")
        let (s, _) = try withGuard(n, duration: 1.5 + 30 * gap + 2, ["--no-xpc"]) {
            try write(n, count: 30, every: gap)
        }
        let sum = try #require(s)
        #expect(sum.changes == 30)
        #expect(sum.pollCaught == 0)
        #expect(sum.jumps == 0, "有變動沒有被即時抓到")
    }

    @Test("只開做法2：30 次全部抓到")
    func xpcOnly() throws {
        let n = uniqueName("m2")
        let (s, _) = try withGuard(n, duration: 5, ["--no-swizzle"]) { try write(n, count: 30, every: 0.05) }
        let sum = try #require(s)
        #expect(sum.changes == 30)
        #expect(sum.pollCaught == 0)
        #expect(sum.jumps == 0, "有變動沒有被即時抓到")
        // The +15 ms follow-up after one push can occasionally see the next
        // change just before its own push is handled; both count as events.
        #expect((sum.firstBy["做法2"] ?? 0) + (sum.firstBy["補查"] ?? 0) == 30)
        #expect(sum.firstBy["做法1"] == nil)
    }

    @Test("做法2 中途斷線：自動重連，期間由做法1 撐住，不靠定時檢查")
    func xpcKilledMidway() throws {
        let n = uniqueName("kill")
        let (s, out) = try withGuard(n, duration: 10, ["--kill-xpc-after", "2.5"]) {
            try write(n, count: 60, every: 0.1)
        }
        let sum = try #require(s)
        #expect(sum.changes == 60)
        #expect(sum.pollCaught == 0)
        #expect(sum.jumps == 0, "有變動沒有被即時抓到")
        #expect(out.contains("做法2 已連線（重試）") || out.contains("做法2 已連線（判定失效後重連）"))
    }

    @Test("做法2 斷線、沒有其他來源可補：靠重試自己重連")
    func xpcRetriesAfterDisconnect() throws {
        let n = uniqueName("retry")
        let (s, out) = try withGuard(n, duration: 7, ["--no-swizzle", "--kill-xpc-after", "0.5", "--poll", "0.5"]) {
            Thread.sleep(forTimeInterval: 2.5)   // no writes: the health check can't trigger, only the retry can
            try write(n, count: 10, every: 0.2)
        }
        let sum = try #require(s)
        #expect(out.contains("做法2 已連線（重試）"))
        #expect(sum.changes == 10)
        #expect(sum.pollCaught == 0)
        #expect(sum.jumps == 0)
    }

    @Test("做法1 默默失效：判定失效一次、不洗版，全部由做法2 抓到")
    func swizzleMuted() throws {
        let n = uniqueName("mute")
        let (s, out) = try withGuard(n, duration: 13, ["--mute-swizzle-after", "1"]) {
            Thread.sleep(forTimeInterval: 0.5)
            try write(n, count: 30, every: 0.3)
        }
        let sum = try #require(s)
        #expect(sum.changes == 30)
        #expect(sum.pollCaught == 0)
        #expect(sum.jumps == 0, "有變動沒有被即時抓到")
        #expect(sum.down == ["做法1"])
        #expect(out.components(separatedBy: "做法1 判定失效").count - 1 == 1)
        #expect(out.components(separatedBy: "做法1 這次沒有通知").count - 1 == 3)
    }

    @Test("兩種都關掉：定時檢查仍能發現變動")
    func pollOnly() throws {
        let n = uniqueName("poll")
        let (s, _) = try withGuard(n, duration: 6, ["--no-swizzle", "--no-xpc", "--poll", "0.5"]) {
            try write(n, count: 5, every: 0.8)
        }
        let sum = try #require(s)
        #expect(sum.changes == 5)
        #expect(sum.pollCaught == 5)
    }
}

@Suite("情境：預先讀取防止卡死", .serialized)
struct PrefetchScenarios {
    @Test("沒有預先讀取：模擬程式自己讀自己會卡死（重現 TeamViewer）")
    func reproducesHangWithoutGuard() throws {
        let p = try Running("cg-promiser", [uniqueName("bare"), "0.5"])
        let r = try #require(decode("RESULT ", from: p.wait(), as: PromiserResult.self))
        #expect(r.hung)
        #expect(r.providerCalls == 1)
    }

    @Test("有預先讀取：不卡死，交資料只被呼叫 1 次", arguments: [1.0, 0.2, 0.05, 0.02])
    func guardPreventsHang(selfReadAfter: Double) throws {
        let n = uniqueName("guard")
        var result: PromiserResult?
        let (s, out) = try withGuard(n, duration: 1.5 + selfReadAfter + 1) {
            let p = try Running("cg-promiser", [n, "\(selfReadAfter)"])
            result = decode("RESULT ", from: p.wait(), as: PromiserResult.self)
        }
        let r = try #require(result)
        #expect(!r.hung)
        #expect(r.providerCalls == 1)
        #expect(s?.prefetchRuns == 1)
        #expect(out.contains("6 bytes"), "預先讀取讀到的內容不對：\(out)")   // "資料" in UTF-8
    }

    @Test("Mac 自己的內容：只為了能換回而讀 1 次，不算預先讀取")
    func macContentIsKeptOnce() throws {
        let n = uniqueName("other")
        var result: PromiserResult?
        let (s, _) = try withGuard(n, duration: 3) {
            let p = try Running("cg-promiser", [n, "1", "--no-marker", "--no-self-read"])
            result = decode("RESULT ", from: p.wait(), as: PromiserResult.self)
        }
        #expect(try #require(result).providerCalls == 1)
        #expect(s?.prefetchRuns == 0)
        #expect(s?.changes == 1)
    }

    @Test("關掉換回（--no-restore）：Mac 自己的內容完全不讀")
    func macContentUntouchedWhenRestoreOff() throws {
        let n = uniqueName("other-off")
        var result: PromiserResult?
        let (s, _) = try withGuard(n, duration: 3, ["--no-restore"]) {
            let p = try Running("cg-promiser", [n, "1", "--no-marker", "--no-self-read"])
            result = decode("RESULT ", from: p.wait(), as: PromiserResult.self)
        }
        #expect(try #require(result).providerCalls == 0)
        #expect(s?.prefetchRuns == 0)
    }

    @Test("TeamViewer 交資料時本身卡住：逾時記錄，偵測照常，不 crash")
    func hangingProviderTimesOut() throws {
        let n = uniqueName("hang")
        let (s, out) = try withGuard(n, duration: 9, ["--prefetch-timeout", "2"]) {
            let p = try Running("cg-promiser", [n, "30", "--hang", "--no-self-read"])
            Thread.sleep(forTimeInterval: 3)
            p.terminate()
            _ = p.wait()
            try write(n, count: 3, every: 0.4)
        }
        let sum = try #require(s, "監看程式沒有正常結束：\(out)")
        #expect(sum.prefetchTimeouts == 1)
        #expect(sum.changes == 4)
        #expect(out.contains("⛔ 預先讀取"))
    }
}

/// 2026-12-14 22:07:44: a Mac screenshot was replaced 136 ms later by TeamViewer's
/// own placeholder (the copy coming back), whose data can never be produced; 13 ms
/// later TeamViewer read it and hung. cg-promiser --hang plays TeamViewer.
@Suite("情境：繞回來的佔位", .serialized)
struct EchoScenarios {
    @Test("沒有 ClipGuard：繞回來的佔位 13 ms 後被自己讀到，卡死（重現）")
    func echoHangsWithoutGuard() throws {
        let n = uniqueName("echo-bare")
        try write(n, count: 1, every: 0)
        let p = try Running("cg-promiser", [n, "0.013", "--hang"])
        let r = try #require(decode("RESULT ", from: p.wait(), as: PromiserResult.self))
        #expect(r.hung)
    }

    @Test("有 ClipGuard：佔位立刻換回 Mac 的內容，13 ms 後讀到的是原內容，不卡死")
    func echoIsRestoredBeforeSelfRead() throws {
        let n = uniqueName("echo")
        var result: PromiserResult?
        let (s, out) = try withGuard(n, duration: 4) {
            try write(n, count: 1, every: 0)
            let p = try Running("cg-promiser", [n, "0.013", "--hang"])
            result = decode("RESULT ", from: p.wait(), as: PromiserResult.self)
        }
        let r = try #require(result, "模擬程式沒有結果：\(out)")
        #expect(!r.hung, "換回太慢：\(out)")
        #expect(r.providerCalls == 0, "繞回來的佔位被讀了")
        #expect(s?.restores == 1)
        #expect(s?.prefetchRuns == 0)
        let pb = NSPasteboard(name: NSPasteboard.Name(n))
        #expect(pb.string(forType: .string) == "test 1")
        pb.releaseGlobally()
    }

    @Test("PC 真的傳東西過來（Mac 複製 1.5 秒後）：照常預先讀取，不換回")
    func realContentFromPCIsNotRestored() throws {
        let n = uniqueName("echo-late")
        var result: PromiserResult?
        let (s, _) = try withGuard(n, duration: 5) {
            try write(n, count: 1, every: 0)
            Thread.sleep(forTimeInterval: 1.5)
            let p = try Running("cg-promiser", [n, "0.5"])
            result = decode("RESULT ", from: p.wait(), as: PromiserResult.self)
        }
        let r = try #require(result)
        #expect(!r.hung)
        #expect(s?.restores == 0)
        #expect(s?.prefetchRuns == 1)
    }
}

@Suite("情境：強固性", .serialized)
struct RobustnessScenarios {
    @Test("輸出管道被關掉（SIGPIPE）也正常結束")
    func sigpipe() throws {
        let g = Process()
        g.executableURL = URL(fileURLWithPath: Bin.path("clipguard"))
        g.arguments = ["--pb", uniqueName("pipe"), "--duration", "1.5", "--poll", "0.2"]
        let pipe = Pipe()
        g.standardOutput = pipe
        try g.run()
        try pipe.fileHandleForReading.close()   // reader goes away
        g.waitUntilExit()
        #expect(g.terminationReason == .exit)
        #expect(g.terminationStatus == 0)
    }

    @Test("亂給參數：略過並繼續執行")
    func badArguments() throws {
        let g = try Running("clipguard", ["--pb", uniqueName("args"), "--duration", "1",
                                          "--poll", "abc", "--what", "--followups", "x", "--kill-xpc-after"])
        let out = g.wait()
        #expect(g.process.terminationStatus == 0)
        #expect(out.contains("忽略不認得的參數：--what"))
        #expect(out.contains("開始監看"))
    }

    @Test("SIGTERM：印出摘要後正常結束")
    func sigterm() throws {
        let g = try Running("clipguard", ["--pb", uniqueName("term"), "--summary-json"])
        Thread.sleep(forTimeInterval: 1)
        g.process.terminate()
        let out = g.wait()
        #expect(g.process.terminationStatus == 0)
        #expect(decode("SUMMARY ", from: out, as: Summary.self) != nil)
    }

    @Test("測試工具拒絕不是 cg-test- 開頭的剪貼簿",
          // Only names that are harmless even if the guard were broken: the
          // dangerous ones ("Apple CFPasteboard general"…) are checked in the
          // unit tests against TestPasteboard.isAllowed, without a real pasteboard.
          arguments: ["general", "", "test-x", "cg-test-"])
    func helpersRefuseNonTestPasteboards(name: String) throws {
        let before = NSPasteboard.general.changeCount
        let w = try Running("cg-writer", [name, "1", "0"])
        _ = w.wait()
        #expect(w.process.terminationStatus == 2)
        let p = try Running("cg-promiser", [name, "0.1", "--no-self-read"])
        _ = p.wait()
        #expect(p.process.terminationStatus == 2)
        #expect(NSPasteboard.general.changeCount == before, "一般剪貼簿被動到了")
    }
}

@Suite("情境：記錄檔", .serialized)
struct LogFileScenarios {
    @Test("--log 寫到檔案、超過上限會輪替")
    func logFileRotates() throws {
        let dir = NSTemporaryDirectory() + "cg-logscn-\(UUID().uuidString)"
        let path = dir + "/clipguard.log"
        let n = uniqueName("log")
        let g = try Running("clipguard", ["--pb", n, "--duration", "6", "--log", path, "--log-max-mb", "0.01"])
        Thread.sleep(forTimeInterval: 1)
        try write(n, count: 400, every: 0.005)
        _ = g.wait()
        #expect(g.process.terminationStatus == 0)
        let main = try String(contentsOfFile: path, encoding: .utf8)
        #expect(main.contains("結束"))
        let size = (try FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
        #expect(size <= 10_486)
        #expect(size > 0)
        #expect(FileManager.default.fileExists(atPath: path + ".1"))
    }
}
