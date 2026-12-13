import Foundation
import XPC

/// Message shapes for pboard (Mach service com.apple.pasteboard.1), captured
/// with lldb from CoreFoundation in our own test binary (see NOTES.md).
public enum PboardProtocol {
    public static let service = "com.apple.pasteboard.1"
    public static let generalName = "Apple CFPasteboard general"

    public enum Key {
        public static let message = "com.apple.pboard.message"
        public static let name = "com.apple.pboard.pboardName"
        public static let uuid = "com.apple.pboard.uuid"
        public static let includeAvailableData = "com.apple.pboard.includeAvailableData"
        public static let change = "com.apple.pboard.change"
    }

    public enum Message {
        public static let create = "com.apple.pboard.create"
        public static let getCounts = "com.apple.pboard.get-counts"
        public static let refreshCache = "com.apple.pboard.refresh-cache"
    }

    public static func make(_ message: String, pboardName: String, uuid: xpc_object_t?) -> xpc_object_t {
        let d = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_string(d, Key.message, message)
        xpc_dictionary_set_string(d, Key.name, pboardName)
        if let uuid { xpc_dictionary_set_value(d, Key.uuid, uuid) }
        if message == Message.refreshCache {
            xpc_dictionary_set_bool(d, Key.includeAvailableData, false)
        }
        return d
    }

    /// create's reply must carry a uuid.
    public static func uuid(fromCreateReply r: xpc_object_t?) -> xpc_object_t? {
        guard let r, xpc_get_type(r) == XPC_TYPE_DICTIONARY else { return nil }
        guard let u = xpc_dictionary_get_value(r, Key.uuid), xpc_get_type(u) == XPC_TYPE_UUID else { return nil }
        return u
    }

    /// get-counts / refresh-cache replies carry the change counter.
    public static func isUsableCountsReply(_ r: xpc_object_t?) -> Bool {
        guard let r, xpc_get_type(r) == XPC_TYPE_DICTIONARY else { return false }
        return xpc_dictionary_get_value(r, Key.change) != nil
    }

    public static func describe(_ o: xpc_object_t?) -> String {
        guard let o else { return "（無）" }
        let c = xpc_copy_description(o)
        defer { free(c) }
        return String(String(cString: c).replacingOccurrences(of: "\n", with: " ").prefix(200))
    }
}

/// 做法2 (Deck): subscribe to pboard's cache-invalidation pushes directly.
/// After each burst of pushes, re-arm once (get-counts + refresh-cache).
///
/// Robustness: replies are async (a hung pboard can't block anything), events
/// from cancelled connections are ignored via a generation number, failures
/// reconnect with capped exponential backoff (1 s … 60 s), and pboard
/// restarts (CONNECTION_INTERRUPTED) start over with a fresh uuid.
public final class XPCSource {
    private let pboardName: String
    private let queue = DispatchQueue(label: "check-clipboard.xpc")
    private var conn: xpc_connection_t?
    private var uuid: xpc_object_t?
    private var generation = 0
    private var backoff = 1.0
    private var resubscribeWork: DispatchWorkItem?
    private let onSignal: () -> Void
    private let log: (String) -> Void
    public var countsOnly = false

    public init(pboardName: String, log: @escaping (String) -> Void = Log.line,
                onSignal: @escaping () -> Void) {
        self.pboardName = pboardName
        self.log = log
        self.onSignal = onSignal
    }

    public func start() { queue.async { self.connect(reason: "啟動") } }
    public func reconnect(reason: String) { queue.async { self.connect(reason: reason) } }
    public func cancelForTest() {
        queue.async {
            self.log("做法2 測試：手動切斷連線")
            if let c = self.conn { xpc_connection_cancel(c) }
        }
    }

    // All below run on `queue`.

    private func connect(reason: String) {
        generation += 1
        let gen = generation
        resubscribeWork?.cancel()
        if let old = conn {
            conn = nil
            xpc_connection_cancel(old)  // its error event is ignored: stale generation
        }
        uuid = nil
        let c = xpc_connection_create_mach_service(PboardProtocol.service, queue, 0)
        conn = c
        xpc_connection_set_event_handler(c) { [weak self] ev in self?.handle(ev, gen: gen) }
        xpc_connection_resume(c)
        send(c, PboardProtocol.Message.create) { [weak self] reply in
            guard let self, gen == self.generation else { return }
            guard let u = PboardProtocol.uuid(fromCreateReply: reply) else {
                self.retryLater(gen, "create 沒有回 uuid")
                return
            }
            self.uuid = u
            self.subscribe(gen) { ok in
                guard ok else { return }
                self.log("做法2 已連線（\(reason)）")
                self.backoff = 1
            }
        }
    }

    private func send(_ c: xpc_connection_t, _ m: String, completion: @escaping (xpc_object_t?) -> Void) {
        let d = PboardProtocol.make(m, pboardName: pboardName, uuid: uuid)
        xpc_connection_send_message_with_reply(c, d, queue) { reply in
            completion(xpc_get_type(reply) == XPC_TYPE_DICTIONARY ? reply : nil)
        }
    }

    private func subscribe(_ gen: Int, done: ((Bool) -> Void)? = nil) {
        guard gen == generation, let c = conn else { return }
        send(c, PboardProtocol.Message.getCounts) { [weak self] r1 in
            guard let self, gen == self.generation else { return }
            guard PboardProtocol.isUsableCountsReply(r1) else {
                self.retryLater(gen, "get-counts 回覆異常：\(PboardProtocol.describe(r1))")
                done?(false)
                return
            }
            if self.countsOnly { done?(true); return }
            self.send(c, PboardProtocol.Message.refreshCache) { r2 in
                guard gen == self.generation else { return }
                guard PboardProtocol.isUsableCountsReply(r2) else {
                    self.retryLater(gen, "refresh-cache 回覆異常：\(PboardProtocol.describe(r2))")
                    done?(false)
                    return
                }
                done?(true)
            }
        }
    }

    private func handle(_ ev: xpc_object_t, gen: Int) {
        guard gen == generation else { return }  // stale connection
        let type = xpc_get_type(ev)
        if type == XPC_TYPE_ERROR {
            if ev === XPC_ERROR_CONNECTION_INTERRUPTED {
                log("做法2 系統服務中斷，重新連線")
                connect(reason: "中斷後重連")
            } else {
                retryLater(gen, "連線失效：\(PboardProtocol.describe(ev))")
            }
            return
        }
        guard type == XPC_TYPE_DICTIONARY else { return }
        onSignal()
        // One change produces several pushes; re-arm once, 20 ms after the last.
        resubscribeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.subscribe(gen) }
        resubscribeWork = work
        queue.asyncAfter(deadline: .now() + 0.02, execute: work)
    }

    private func retryLater(_ gen: Int, _ why: String) {
        guard gen == generation else { return }
        let wait = backoff
        backoff = Self.nextBackoff(backoff)
        log("做法2 \(why)；\(Int(wait)) 秒後重連")
        queue.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self, gen == self.generation else { return }
            self.connect(reason: "重試")
        }
    }

    public static func nextBackoff(_ current: Double) -> Double { min(current * 2, 60) }
}
