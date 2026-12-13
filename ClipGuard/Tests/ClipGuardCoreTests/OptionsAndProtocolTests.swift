import AppKit
import Foundation
import Testing
import XPC
@testable import ClipGuardCore

@Suite("Options")
struct OptionsTests {
    @Test func defaults() {
        let o = Options.parse([])
        #expect(o.pbName == nil)
        #expect(o.poll == 30)
        #expect(o.followups == [0.015])
        #expect(o.useSwizzle && o.useXPC && o.prefetch)
        #expect(o.prefetchTimeout == 10)
        #expect(o.marker == "com.teamviewer.TVClipboard")
    }

    @Test func unknownAndBadValuesAreIgnoredWithWarnings() {
        var warnings: [String] = []
        let o = Options.parse(["--what", "--poll", "abc", "--duration", "--prefetch-timeout"],
                              warn: { warnings.append($0) })
        #expect(o.poll == 30)
        #expect(o.duration == nil)
        #expect(o.prefetchTimeout == 10)
        #expect(warnings.count >= 3)
    }

    @Test func clamps() {
        let o = Options.parse(["--poll", "0", "--prefetch-timeout", "0.1", "--duration", "-5"])
        #expect(o.poll == 0.2)
        #expect(o.prefetchTimeout == 1)
        #expect(o.duration == nil)
    }

    @Test func nonFiniteNumbersRejected() {
        let o = Options.parse(["--poll", "inf", "--kill-xpc-after", "nan"])
        #expect(o.poll == 30)
        #expect(o.killXPCAfter == nil)
    }

    @Test func followupList() {
        #expect(Options.parse(["--followups", "0.015,0.05,0.15"]).followups == [0.015, 0.05, 0.15])
        #expect(Options.parse(["--followups", "x,-1,99"]).followups == [0.015])
        #expect(Options.parse(["--followups"]).followups == [0.015])
    }

    @Test func flags() {
        let o = Options.parse(["--pb", "t", "--no-swizzle", "--no-xpc", "--no-prefetch", "--quiet",
                               "--summary-json", "--marker", "m"])
        #expect(o.pbName == "t")
        #expect(!o.useSwizzle && !o.useXPC && !o.prefetch)
        #expect(o.quiet && o.summaryJSON)
        #expect(o.marker == "m")
    }
}

@Suite("PboardProtocol")
struct PboardProtocolTests {
    func string(_ d: xpc_object_t, _ k: String) -> String? {
        xpc_dictionary_get_string(d, k).map { String(cString: $0) }
    }

    @Test func messagesMatchCapturedShapes() {
        let u = xpc_uuid_create([UInt8](repeating: 7, count: 16))
        let create = PboardProtocol.make(PboardProtocol.Message.create, pboardName: "n", uuid: nil)
        #expect(string(create, PboardProtocol.Key.message) == "com.apple.pboard.create")
        #expect(string(create, PboardProtocol.Key.name) == "n")
        #expect(xpc_dictionary_get_value(create, PboardProtocol.Key.uuid) == nil)

        let counts = PboardProtocol.make(PboardProtocol.Message.getCounts, pboardName: "n", uuid: u)
        #expect(string(counts, PboardProtocol.Key.message) == "com.apple.pboard.get-counts")
        #expect(xpc_dictionary_get_value(counts, PboardProtocol.Key.uuid) != nil)

        let refresh = PboardProtocol.make(PboardProtocol.Message.refreshCache, pboardName: "n", uuid: u)
        #expect(string(refresh, PboardProtocol.Key.message) == "com.apple.pboard.refresh-cache")
        #expect(xpc_dictionary_get_value(refresh, PboardProtocol.Key.includeAvailableData) != nil)
        #expect(xpc_dictionary_get_bool(refresh, PboardProtocol.Key.includeAvailableData) == false)
    }

    @Test func createReplyNeedsUUID() {
        let ok = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_uuid(ok, PboardProtocol.Key.uuid, [UInt8](repeating: 1, count: 16))
        #expect(PboardProtocol.uuid(fromCreateReply: ok) != nil)

        let wrongType = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_string(wrongType, PboardProtocol.Key.uuid, "not-a-uuid")
        #expect(PboardProtocol.uuid(fromCreateReply: wrongType) == nil)
        #expect(PboardProtocol.uuid(fromCreateReply: xpc_dictionary_create(nil, nil, 0)) == nil)
        #expect(PboardProtocol.uuid(fromCreateReply: nil) == nil)
        #expect(PboardProtocol.uuid(fromCreateReply: xpc_string_create("x")) == nil)
    }

    @Test func countsReplyNeedsChange() {
        let ok = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_uint64(ok, PboardProtocol.Key.change, 5)
        #expect(PboardProtocol.isUsableCountsReply(ok))
        #expect(!PboardProtocol.isUsableCountsReply(xpc_dictionary_create(nil, nil, 0)))
        #expect(!PboardProtocol.isUsableCountsReply(nil))
    }

    @Test func backoffDoublesUpTo60() {
        var b = 1.0
        var seen: [Double] = []
        for _ in 0..<10 { seen.append(b); b = XPCSource.nextBackoff(b) }
        #expect(seen.prefix(7) == [1, 2, 4, 8, 16, 32, 60])
        #expect(seen.last == 60)
    }

    @Test func swizzleTargetStillMatchesThisMacOS() {
        // Guards the private-API assumption: if macOS changes it, 做法1 must
        // refuse to install (and this test tells us).
        let cls = objc_getClass("_CFPasteboardCache") as? AnyClass
        #expect(cls != nil)
        if let cls, let m = class_getInstanceMethod(cls, NSSelectorFromString("setChangeCount:")),
           let enc = method_getTypeEncoding(m) {
            #expect(String(cString: enc) == Swizzle.expectedEncoding)
        } else {
            Issue.record("setChangeCount: 不存在")
        }
    }
}

@Suite("Options：記錄檔")
struct LogOptionsTests {
    @Test func logPathExpandsTilde() {
        let o = Options.parse(["--log", "~/x/clipguard.log"])
        #expect(o.logPath == NSHomeDirectory() + "/x/clipguard.log")
    }
    @Test func logMaxClamped() {
        #expect(Options.parse(["--log-max-mb", "0"]).logMaxMB == 0.01)
        #expect(Options.parse(["--log-max-mb", "99999"]).logMaxMB == 1000)
        #expect(Options.parse([]).logMaxMB == 5)
    }
    @Test func missingLogPathWarns() {
        var w: [String] = []
        let o = Options.parse(["--log"], warn: { w.append($0) })
        #expect(o.logPath == nil)
        #expect(!w.isEmpty)
    }
}

@Suite("測試剪貼簿名稱")
struct TestPasteboardTests {
    @Test(arguments: ["Apple CFPasteboard general", "Apple CFPasteboard find", "Apple CFPasteboard drag",
                      "Apple CFPasteboard font", "Apple CFPasteboard ruler", "general", "", "cg-test-",
                      " cg-test-x", "CG-TEST-x"])
    func refused(_ name: String) { #expect(!TestPasteboard.isAllowed(name)) }

    @Test func systemNamesAreRefused() {
        for n in [NSPasteboard.general.name, .find, .drag, .font, .ruler] {
            #expect(!TestPasteboard.isAllowed(n.rawValue), "\(n.rawValue)")
        }
    }

    @Test func testNamesAllowed() { #expect(TestPasteboard.isAllowed("cg-test-abc")) }
}
