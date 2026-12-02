// Paths past MAX_PATH, a move or removal Windows refuses for a moment, and a
// home directory fixed by `CFFIXED_USER_HOME`, as Mac code reaches them:
// Docs/mac-file-semantics.md. This file is compiled the way an app is, with
// the standard overlay in its module, so the Foundation members below are the
// pinned ones and the Darwin calls are WSUDarwin's under Apple's name.
//
// Everything is made in a folder of the test's own in the temporary
// directory, and removed afterwards; the one environment variable a test
// sets is its own process's, and is put back.

import Darwin
import Foundation
import XCTest

final class LongPathPinsTests: XCTestCase {
    private let manager = FileManager.default
    private var folder: URL!

    override func setUpWithError() throws {
        folder = manager.temporaryDirectory.appendingPathComponent("WSULongPathPins-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try? manager.removeItem(at: folder)
        XCTAssertFalse(manager.fileExists(atPath: folder.path), "the test's folder could not be removed")
    }

    /// LAD's `ProjectPackage.writeAtomic` and `readFile`, on a design saved
    /// in a deep folder: thirteen of LAD's tests failed so at 273 to 502
    /// characters, at `FileHandle(forWritingTo:)` after the atomic write.
    func testADesignPackageIsWrittenAndReadBackPastMaxPath() throws {
        for length in [300, 1000] {
            var root = folder.appendingPathComponent("\(length)")
            while root.path.count < length - 140 { root.appendPathComponent(String(repeating: "d", count: 40)) }
            let package = root.appendingPathComponent(".LAD-copy-\(UUID().uuidString).lad", isDirectory: true)
            let target = package.appendingPathComponent("revisions/\(UUID().uuidString)/recipe-" + String(repeating: "a", count: 64) + ".json")
            XCTAssertTrue(target.path.hasPrefix("/"))
            XCTAssertGreaterThan(target.path.count, length - 10)

            // Writing.
            try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: target, options: .atomic)
            let writing = try FileHandle(forWritingTo: target)
            try writing.synchronize()
            try writing.close()
            XCTAssertTrue(manager.fileExists(atPath: target.path))

            // Reading back, as `requireRegularFile` and `readFile` do.
            let values = try target.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            XCTAssertEqual(values.isRegularFile, true)
            XCTAssertEqual(values.isSymbolicLink, false)
            XCTAssertEqual(try package.resourceValues(forKeys: [.isDirectoryKey]).isDirectory, true)
            let size = try manager.attributesOfItem(atPath: target.path)[.size] as? NSNumber
            XCTAssertEqual(size?.intValue, 2)
            let reading = try FileHandle(forReadingFrom: target)
            XCTAssertEqual(try reading.read(upToCount: 1_048_576), Data("{}".utf8))
            try reading.close()

            // A directory synchronized through a descriptor, a rename that
            // publishes without replacing, and listing.
            let descriptor = open(target.deletingLastPathComponent().path, O_RDONLY)
            XCTAssertGreaterThanOrEqual(descriptor, 0, "errno \(errno)")
            XCTAssertEqual(fsync(descriptor), 0)
            XCTAssertEqual(close(descriptor), 0)
            let published = root.appendingPathComponent("Design.lad", isDirectory: true)
            XCTAssertEqual(renamex_np(package.path, published.path, UInt32(RENAME_EXCL)), 0, "errno \(errno)")
            let listed = try XCTUnwrap(manager.enumerator(atPath: published.path)?.allObjects as? [String])
            XCTAssertTrue(listed.contains { $0.hasSuffix(target.lastPathComponent) && $0.hasPrefix("revisions/") }, "\(listed)")
            try manager.removeItem(at: published)
            XCTAssertFalse(manager.fileExists(atPath: published.path))
        }
    }

    func testDarwinCallsTakeALongPathInAMacAppsForm() throws {
        var deep = folder!
        while deep.path.count < 330 { deep.appendPathComponent(String(repeating: "d", count: 40)) }
        try manager.createDirectory(at: deep, withIntermediateDirectories: true)
        let file = deep.appendingPathComponent("file.txt").path
        XCTAssertTrue(file.hasPrefix("/"))
        let descriptor = open(file, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        XCTAssertGreaterThanOrEqual(descriptor, 0, "errno \(errno)")
        XCTAssertEqual(close(descriptor), 0)
        var info = stat()
        XCTAssertEqual(lstat(file, &info), 0)
        XCTAssertEqual(rename(file, file + ".moved"), 0)
        XCTAssertEqual(unlink(file + ".moved"), 0)
        XCTAssertEqual(rmdir(deep.path), 0, "errno \(errno)")
    }
}

/// `JSONSerialization` writes numbers as Apple's does (Overlay/Standard/JSONPins.swift).
final class JSONNumberPinsTests: XCTestCase {
    func testNumbersAreWrittenAsOnAMac() throws {
        let object: [String: Any] = ["red": 0.1, "count": 3, "visible": true, "size": Float(7.6)]
        let text = String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
        XCTAssertEqual(text, #"{"count":3,"red":0.10000000000000001,"size":7.5999999046325684,"visible":true}"#)
        // Reading is Foundation's, and gives the same values back.
        let read = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        XCTAssertEqual(read["red"] as? Double, 0.1)
    }
}

final class FixedHomePinsTests: XCTestCase {
    private var folder: URL!
    private var previous: String?

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("WSUFixedHomePins-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        previous = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"]
    }

    override func tearDownWithError() throws {
        if let previous { setenv("CFFIXED_USER_HOME", previous, 1) } else { unsetenv("CFFIXED_USER_HOME") }
        try? FileManager.default.removeItem(at: folder)
    }

    /// A program run "in an empty profile" sees that profile as its home, as
    /// a Mac program does under `CFFIXED_USER_HOME`.
    func testEveryHomeLookupAnswersWithTheFixedHome() throws {
        let box = folder.path
        setenv("CFFIXED_USER_HOME", box, 1)
        XCTAssertEqual(NSHomeDirectory(), box)
        XCTAssertTrue(NSHomeDirectory().hasPrefix("/"))
        XCTAssertEqual(NSHomeDirectoryForUser(nil), box)
        XCTAssertEqual(NSHomeDirectoryForUser(NSUserName()), box)
        XCTAssertEqual(FileManager.default.homeDirectoryForCurrentUser.path, box)
        XCTAssertEqual(FileManager.default.homeDirectory(forUser: NSUserName())?.path, box)
        XCTAssertEqual(("~/.local/bin/claude" as NSString).expandingTildeInPath, box + "/.local/bin/claude")
        XCTAssertEqual((box + "/.codex" as NSString).abbreviatingWithTildeInPath, "~/.codex")
        XCTAssertEqual(ProcessInfo.processInfo.environment["HOME"], box)
        XCTAssertEqual(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex").path, box + "/.codex")
    }
}
