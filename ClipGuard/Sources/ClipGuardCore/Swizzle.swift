import AppKit
import ObjectiveC

/// 做法1 (Chromium base/mac/pasteboard_changed_observation.mm): pboard tells
/// processes with a clean cache that it is stale via the XPC message
/// "com.apple.pboard.invalidate-cache"; CoreFoundation turns that into
/// -[_CFPasteboardCache setChangeCount:]. Replacing that method IN OUR OWN
/// PROCESS gives a change event. Private: the type encoding is checked first and
/// nothing is swapped if macOS changed it.
public enum Swizzle {
    public static let expectedEncoding = "v20@0:8i16"

    typealias OrigIMP = @convention(c) (AnyObject, Selector, Int32) -> Void
    private static var original: OrigIMP?   // written once, before the swap
    private static var installed = false

    /// Test hook: keep forwarding to the original but stop signalling.
    public static var muted = false

    /// Returns nil on success, or why it was not installed.
    public static func install(onSignal: @escaping () -> Void) -> String? {
        if installed { return "已經安裝過" }
        guard let cls = objc_getClass("_CFPasteboardCache") as? AnyClass else {
            return "找不到 _CFPasteboardCache"
        }
        let sel = NSSelectorFromString("setChangeCount:")
        guard let m = class_getInstanceMethod(cls, sel) else { return "找不到 setChangeCount:" }
        guard let encC = method_getTypeEncoding(m) else { return "讀不到型別編碼" }
        let enc = String(cString: encC)
        guard enc == expectedEncoding else { return "型別編碼變了（\(enc)），macOS 內部可能改版" }

        // Keep the original BEFORE swapping, so a call that lands mid-swap
        // still reaches the real implementation.
        original = unsafeBitCast(method_getImplementation(m), to: OrigIMP.self)
        let block: @convention(block) (AnyObject, Int32) -> Void = { obj, value in
            if !Swizzle.muted { onSignal() }
            Swizzle.original?(obj, sel, value)
        }
        method_setImplementation(m, imp_implementationWithBlock(block))
        installed = true
        return nil
    }
}
