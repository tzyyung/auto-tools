// Test helper: write N strings to a NAMED test pasteboard (never the general one).
// Usage: cg-writer <cg-test-...> <count> <interval-seconds>
// Only names starting with "cg-test-" are accepted: a deny-list is not enough,
// because NSPasteboard(name: "Apple CFPasteboard general") IS the user's
// clipboard (and find/drag/font/ruler are system pasteboards too).
import AppKit
import ClipGuardCore

let a = CommandLine.arguments
guard a.count >= 2, TestPasteboard.isAllowed(a[1]) else {
    FileHandle.standardError.write(Data("usage: cg-writer <cg-test-name> <count> <interval>\n".utf8))
    exit(2)
}
let pb = NSPasteboard(name: NSPasteboard.Name(a[1]))
let n = a.count > 2 ? max(Int(a[2]) ?? 5, 1) : 5
let gap = a.count > 3 ? max(Double(a[3]) ?? 1, 0) : 1
for i in 1...n {
    pb.clearContents()
    pb.setString("test \(i)", forType: .string)
    if i < n { Thread.sleep(forTimeInterval: gap) }
}
print("WROTE \(n)")
