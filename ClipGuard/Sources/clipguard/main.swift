// clipguard: detect pasteboard changes with events (做法1 swizzle + 做法2 XPC,
// slow poll as last resort) and prefetch TeamViewer's lazy clipboard data so
// TeamViewer never has to fulfil its own promise (the hang in its .hang reports).
//
// Reads TeamViewer's placeholders; keeps the Mac's own copy in memory for ~1 s
// and writes it back if TeamViewer's placeholder replaces it (echo restore).
// Contents are never logged or stored on disk.
// See NOTES.md for the investigation, measurements and test results.

import AppKit
import ClipGuardCore

signal(SIGPIPE, SIG_IGN)

let opt = Options.parse(Array(CommandLine.arguments.dropFirst()), warn: Log.line)
var logFile: RotatingFileLog?
if let path = opt.logPath {
    if let f = RotatingFileLog(path: path, maxBytes: Int(opt.logMaxMB * 1_048_576)) {
        logFile = f
        Log.sink = { f.write($0) }
    } else {
        Log.line("無法寫入記錄檔 \(path)，改為輸出到標準輸出")
    }
}
let pb = opt.pbName.map { NSPasteboard(name: NSPasteboard.Name($0)) } ?? NSPasteboard.general
let label = opt.pbName ?? "剪貼簿"
let scheduler = MainScheduler()
let monitor = Monitor(readCount: { pb.changeCount }, label: label, scheduler: scheduler)
monitor.followupDelays = opt.followups
monitor.quietChanges = opt.quiet

var prefetcher: Prefetcher?
if opt.prefetch {
    let p = Prefetcher(source: NSPasteboardSource(pb), marker: opt.marker,
                       timeout: opt.prefetchTimeout, scheduler: scheduler)
    p.debug = opt.debug
    p.restoreEchoes = opt.restore
    prefetcher = p
    monitor.onChange = { cc in p.changed(cc) }
}

var up: [String] = []
if opt.useSwizzle {
    if let why = Swizzle.install(onSignal: { DispatchQueue.main.async { monitor.signal(.swizzle) } }) {
        Log.line("做法1 沒有啟用：\(why)（改由做法2與定時檢查負責）")
    } else {
        monitor.activeEventSources.insert(.swizzle)
        up.append("做法1")
    }
}

var xpc: XPCSource?
if opt.useXPC {
    let s = XPCSource(pboardName: opt.pbName ?? PboardProtocol.generalName) {
        DispatchQueue.main.async { monitor.signal(.xpc) }
    }
    s.countsOnly = opt.xpcCountsOnly
    xpc = s
    monitor.activeEventSources.insert(.xpc)
    up.append("做法2")
    s.start()
}

monitor.onBroken = { src in
    switch src {
    case .xpc: xpc?.reconnect(reason: "判定失效後重連")
    case .swizzle: monitor.signal(.followup)  // re-arm by reading
    default: break
    }
}

Log.line("開始監看 \(label)\(opt.prefetch ? "（遇到 TeamViewer 內容會預先讀取）" : "")：\(up.isEmpty ? "只有定時檢查" : up.joined(separator: "＋"))＋每 \(opt.poll) 秒定時檢查")

let pollTimer = Timer(timeInterval: opt.poll, repeats: true) { _ in monitor.signal(.poll) }
RunLoop.main.add(pollTimer, forMode: .common)

NSWorkspace.shared.notificationCenter.addObserver(
    forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
) { _ in
    Log.line("系統醒來：重新訂閱")
    xpc?.reconnect(reason: "醒來")
    monitor.signal(.wake)
}

if let t = opt.killXPCAfter {
    DispatchQueue.main.asyncAfter(deadline: .now() + t) { xpc?.cancelForTest() }
}
if let t = opt.muteSwizzleAfter {
    DispatchQueue.main.asyncAfter(deadline: .now() + t) {
        Log.line("做法1 測試：停止通知（模擬默默失效）")
        Swizzle.muted = true
    }
}

func finish() {
    let pf = prefetcher.map { "｜預先讀取 \($0.runs) 次、逾時 \($0.timeouts) 次、換回 \($0.restores) 次" } ?? ""
    Log.line("結束｜\(monitor.summary())\(pf)")
    if opt.summaryJSON {
        var first: [String: Int] = [:]
        for (k, v) in monitor.firstBy { first[k.rawValue] = v }
        let dict: [String: Any] = [
            "changes": monitor.changes,
            "pollCaught": monitor.pollCaught,
            "jumps": monitor.jumps,
            "firstBy": first,
            "recoveries": monitor.recoveries,
            "down": monitor.down.map(\.rawValue),
            "prefetchRuns": prefetcher?.runs ?? 0,
            "prefetchTimeouts": prefetcher?.timeouts ?? 0,
            "prefetchPaused": prefetcher?.paused ?? false,
            "restores": prefetcher?.restores ?? 0,
        ]
        if let data = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]),
           let s = String(data: data, encoding: .utf8) {
            print("SUMMARY \(s)")
            fflush(stdout)
        }
    }
    exit(0)
}

var signalSources: [DispatchSourceSignal] = []
for sig in [SIGINT, SIGTERM] {
    signal(sig, SIG_IGN)
    let s = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    s.setEventHandler { finish() }
    s.resume()
    signalSources.append(s)
}
if let d = opt.duration {
    DispatchQueue.main.asyncAfter(deadline: .now() + d) { finish() }
}

RunLoop.main.run()
