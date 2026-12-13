import Foundation
import Testing
@testable import ClipGuardCore

@Suite("RotatingFileLog")
struct RotatingFileLogTests {
    func tempDir() -> String {
        let d = NSTemporaryDirectory() + "cg-log-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
        return d
    }
    func size(_ p: String) -> Int {
        (try? FileManager.default.attributesOfItem(atPath: p)[.size] as? Int) ?? -1
    }

    @Test func appendsLines() throws {
        let p = tempDir() + "/a.log"
        let log = try #require(RotatingFileLog(path: p, maxBytes: 10_000))
        log.write("one")
        log.write("二")
        #expect(try String(contentsOfFile: p, encoding: .utf8) == "one\n二\n")
    }

    @Test func appendsToExistingFile() throws {
        let p = tempDir() + "/a.log"
        try "old\n".write(toFile: p, atomically: true, encoding: .utf8)
        let log = try #require(RotatingFileLog(path: p, maxBytes: 10_000))
        log.write("new")
        #expect(try String(contentsOfFile: p, encoding: .utf8) == "old\nnew\n")
    }

    @Test func rotatesAndKeepsOnlyOneOldFile() throws {
        let d = tempDir()
        let p = d + "/a.log"
        let log = try #require(RotatingFileLog(path: p, maxBytes: 2048))
        for i in 0..<500 { log.write("line \(i) " + String(repeating: "x", count: 40)) }
        #expect(size(p) <= 2048)
        #expect(size(p + ".1") <= 2048)
        #expect(size(p + ".1") > 0)
        let files = try FileManager.default.contentsOfDirectory(atPath: d).sorted()
        #expect(files == ["a.log", "a.log.1"])
        let last = try String(contentsOfFile: p, encoding: .utf8)
        #expect(last.contains("line 499"))
    }

    @Test func newFilesAreOwnerOnly() throws {
        let d = tempDir() + "/new"
        let p = d + "/a.log"
        let log = try #require(RotatingFileLog(path: p, maxBytes: 2048))
        for i in 0..<100 { log.write("line \(i) " + String(repeating: "x", count: 40)) }   // forces rotation too
        func mode(_ x: String) -> Int { ((try? FileManager.default.attributesOfItem(atPath: x)[.posixPermissions]) as? Int) ?? -1 }
        #expect(mode(p) == 0o600)
        #expect(mode(p + ".1") == 0o600)
        #expect(mode(d) == 0o700)
    }

    @Test func createsMissingDirectory() throws {
        let p = tempDir() + "/sub/dir/a.log"
        let log = try #require(RotatingFileLog(path: p, maxBytes: 10_000))
        log.write("x")
        #expect(size(p) == 2)
    }

    @Test func unwritablePathReturnsNil() {
        #expect(RotatingFileLog(path: "/System/cg-test-should-fail/a.log", maxBytes: 10_000) == nil)
    }

    @Test func survivesFileDeletedUnderneath() throws {
        let p = tempDir() + "/a.log"
        let log = try #require(RotatingFileLog(path: p, maxBytes: 10_000))
        log.write("before")
        try FileManager.default.removeItem(atPath: p)
        log.write("after-1")   // may be lost (written to the unlinked inode)
        log.write("after-2")
        // must not crash; and rotation/reopen keeps working afterwards
        for i in 0..<300 { log.write("fill \(i) " + String(repeating: "y", count: 40)) }
        #expect(FileManager.default.fileExists(atPath: p))
    }
}
