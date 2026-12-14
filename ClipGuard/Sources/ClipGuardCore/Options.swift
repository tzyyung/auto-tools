import Foundation

public struct Options: Equatable {
    public var pbName: String?
    public var poll = 30.0
    public var followups: [Double] = [0.015]
    public var duration: Double?
    public var useSwizzle = true
    public var useXPC = true
    public var prefetch = true
    public var restore = true
    public var prefetchTimeout = 10.0
    public var marker = "com.teamviewer.TVClipboard"
    public var quiet = false
    public var xpcCountsOnly = false
    public var debug = false
    public var summaryJSON = false
    public var logPath: String?
    public var logMaxMB = 5.0
    public var killXPCAfter: Double?
    public var muteSwizzleAfter: Double?

    public init() {}

    /// Never fails: unknown flags and bad values are reported via `warn` and ignored.
    public static func parse(_ args: [String], warn: (String) -> Void = { _ in }) -> Options {
        var o = Options()
        var it = args.makeIterator()
        func number(_ flag: String) -> Double? {
            guard let raw = it.next() else { warn("\(flag) 缺少數值"); return nil }
            guard let v = Double(raw), v.isFinite else { warn("\(flag) 的數值不正確：\(raw)"); return nil }
            return v
        }
        while let a = it.next() {
            switch a {
            case "--pb": o.pbName = it.next()
            case "--poll": if let v = number(a) { o.poll = max(v, 0.2) }
            case "--followups":
                let list = (it.next() ?? "").split(separator: ",").compactMap { Double($0) }.filter { $0 > 0 && $0 < 5 }
                if list.isEmpty { warn("--followups 沒有有效數值，維持預設") } else { o.followups = list }
            case "--duration": if let v = number(a), v > 0 { o.duration = v }
            case "--no-swizzle": o.useSwizzle = false
            case "--no-xpc": o.useXPC = false
            case "--no-prefetch": o.prefetch = false
            case "--no-restore": o.restore = false
            case "--prefetch-timeout": if let v = number(a) { o.prefetchTimeout = max(v, 1) }
            case "--marker": if let m = it.next(), !m.isEmpty { o.marker = m }
            case "--quiet": o.quiet = true
            case "--xpc-counts-only": o.xpcCountsOnly = true
            case "--debug": o.debug = true
            case "--summary-json": o.summaryJSON = true
            case "--log":
                if let p = it.next(), !p.isEmpty { o.logPath = (p as NSString).expandingTildeInPath } else { warn("--log 缺少路徑") }
            case "--log-max-mb": if let v = number(a) { o.logMaxMB = min(max(v, 0.01), 1000) }
            case "--kill-xpc-after": o.killXPCAfter = number(a)
            case "--mute-swizzle-after": o.muteSwizzleAfter = number(a)
            default: warn("忽略不認得的參數：\(a)")
            }
        }
        return o
    }
}
