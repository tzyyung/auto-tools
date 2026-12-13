// Test helper reproducing TeamViewer's hang pattern on a NAMED pasteboard:
//  1. Put a lazy promise on the pasteboard, marked com.teamviewer.TVClipboard
//     (or not, with --no-marker). The provider needs the main thread.
//  2. After `wait` seconds the main thread blocks waiting for a background
//     thread that reads our OWN promise (like closing a session joins the
//     clipboard thread). If the provider must run, it blocks on main.sync
//     while main waits -> deadlock, reported after 5 s.
//  If another process already pulled the data, the provider is not called
//  again and the self-read returns at once.
//
// Only pasteboard names starting with "cg-test-" are accepted (see cg-writer).
// Usage: cg-promiser <cg-test-name> [wait-seconds] [--hang] [--no-marker] [--no-self-read]
// Prints: RESULT {"hung":Bool,"providerCalls":Int,"selfRead":Bool}
import AppKit
import ClipGuardCore

let args = CommandLine.arguments
guard args.count > 1, TestPasteboard.isAllowed(args[1]) else {
    FileHandle.standardError.write(Data("usage: cg-promiser <cg-test-name> [wait] [--hang] [--no-marker] [--no-self-read]\n".utf8))
    exit(2)
}
let pb = NSPasteboard(name: NSPasteboard.Name(args[1]))
let wait = args.count > 2 ? (Double(args[2]) ?? 1) : 1
let hang = args.contains("--hang")
let useMarker = !args.contains("--no-marker")
let selfRead = !args.contains("--no-self-read")
let marker = NSPasteboard.PasteboardType("com.teamviewer.TVClipboard")

let lock = NSLock()
var calls = 0
func providerCalls() -> Int { lock.lock(); defer { lock.unlock() }; return calls }

final class Owner: NSObject, NSPasteboardTypeOwner {
    func pasteboard(_ sender: NSPasteboard, provideDataForType type: NSPasteboard.PasteboardType) {
        lock.lock(); calls += 1; lock.unlock()
        if hang { while true { Thread.sleep(forTimeInterval: 60) } }
        var text = ""
        if Thread.isMainThread {
            text = "資料"
        } else {
            DispatchQueue.main.sync { text = "資料" }  // needs main, like TeamViewer's provider
        }
        sender.setString(text, forType: type)
    }
}
let owner = Owner()

pb.declareTypes(useMarker ? [marker, .string] : [.string], owner: owner)
if useMarker { pb.setData(Data("tv".utf8), forType: marker) }
print("PROMISED")
fflush(stdout)

RunLoop.main.run(until: Date().addingTimeInterval(wait))  // let other processes read

var hung = false
if selfRead {
    let done = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
        _ = pb.string(forType: .string)
        done.signal()
    }
    hung = done.wait(timeout: .now() + 5) == .timedOut
}
print("RESULT {\"hung\":\(hung),\"providerCalls\":\(providerCalls()),\"selfRead\":\(selfRead)}")
fflush(stdout)
exit(0)
