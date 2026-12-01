// The rest of a Mac's file and run-loop semantics, as Mac code reaches them:
// Docs/mac-file-semantics.md. This file is compiled the way an app is, with
// the standard overlay in its module, so the Foundation members below are the
// pinned ones and the Darwin calls are WSUDarwin's under Apple's name.
//
// Everything is made in a folder of the test's own in the temporary
// directory, and removed afterwards.

import Darwin
import Foundation
import XCTest

final class MacFileSemanticsPinsTests: XCTestCase {
    private let manager = FileManager.default
    private var folder: URL!

    override func setUpWithError() throws {
        folder = manager.temporaryDirectory.appendingPathComponent("WSUFileSemanticsPins-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try? manager.removeItem(at: folder)
        XCTAssertFalse(manager.fileExists(atPath: folder.path), "the test's folder could not be removed")
    }

    // MARK: A file held open

    /// LAD's `EngineBuildArtifacts.removeIfAbandoned`: the build folder goes
    /// while the app still holds its worker's log.
    func testAFolderWhoseLogIsHeldIsRemoved() throws {
        let build = folder.appendingPathComponent("LAD-build-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: build, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let log = build.appendingPathComponent("stderr.log")
        manager.createFile(atPath: log.path, contents: nil)
        let handle = try FileHandle(forWritingTo: log)
        defer { try? handle.close() }
        try handle.write(contentsOf: Data("worker output".utf8))
        try manager.removeItem(at: build)
        XCTAssertFalse(manager.fileExists(atPath: build.path))
    }

    func testAFileHeldByAPathInitialiserIsRemovedAndRenamed() throws {
        let path = folder.appendingPathComponent("held.txt").path
        XCTAssertTrue(manager.createFile(atPath: path, contents: Data("contents".utf8)))
        let reader = try XCTUnwrap(FileHandle(forReadingAtPath: path))
        defer { reader.closeFile() }
        let writer = try XCTUnwrap(FileHandle(forUpdatingAtPath: path))
        defer { writer.closeFile() }
        try manager.moveItem(atPath: path, toPath: path + ".moved")
        try manager.removeItem(atPath: path + ".moved")
        XCTAssertFalse(manager.fileExists(atPath: path + ".moved"))
        XCTAssertEqual(reader.readDataToEndOfFile(), Data("contents".utf8))
        // A descriptor of the file handle's, as Mac code asks for one.
        var status = stat()
        XCTAssertEqual(fstat(writer.fileDescriptor, &status), 0)
    }

    // MARK: Replacing an item

    /// LAD's `ProjectDevelopmentMigrationTests.testAtomicReplacementSupportsLegacyFilesPackagesAndRollback`.
    func testReplacementAsLADMigratesAndAutosaves() throws {
        let original = folder.appendingPathComponent("Original.lad")
        let package = folder.appendingPathComponent("Staged.lad", isDirectory: true)
        let rollback = folder.appendingPathComponent("Rollback.lad.zip")
        let bytes = Data("original archive bytes".utf8)
        try bytes.write(to: original)
        try bytes.write(to: rollback)
        try manager.createDirectory(at: package, withIntermediateDirectories: false)
        try Data("manifest".utf8).write(to: package.appendingPathComponent("project.json"))

        _ = try manager.replaceItemAt(original, withItemAt: package, options: .usingNewMetadataOnly)
        XCTAssertEqual(try Data(contentsOf: original.appendingPathComponent("project.json")), Data("manifest".utf8))
        _ = try manager.replaceItemAt(original, withItemAt: rollback, options: .usingNewMetadataOnly)
        XCTAssertEqual(try Data(contentsOf: original), bytes)
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: folder.path), ["Original.lad"])

        // LAD's autosave: a package written beside the original, then put in its place.
        try manager.removeItem(at: original)
        try manager.createDirectory(at: original, withIntermediateDirectories: false)
        try Data("first".utf8).write(to: original.appendingPathComponent("project.json"))
        let staging = folder.appendingPathComponent(".LAD-copy-\(UUID().uuidString).lad", isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
        try Data("second".utf8).write(to: staging.appendingPathComponent("project.json"))
        XCTAssertTrue(manager.fileExists(atPath: original.path))
        _ = try manager.replaceItemAt(original, withItemAt: staging, options: .usingNewMetadataOnly)
        XCTAssertEqual(try Data(contentsOf: original.appendingPathComponent("project.json")), Data("second".utf8))
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: folder.path), ["Original.lad"])
    }

    // MARK: Extended attributes

    /// LAD's `ProjectFolderIconTests`: the Finder's custom-icon flag on a folder.
    func testFinderInfoOnAFolderAsLADWritesAndReadsIt() throws {
        var info = Data(repeating: 0, count: 32)
        info[8] = 0x04
        info[9] = 0x10
        let written = info.withUnsafeBytes {
            setxattr(folder.path, "com.apple.FinderInfo", $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW)
        }
        XCTAssertEqual(written, 0, "errno \(errno)")
        var read = [UInt8](repeating: 0, count: 32)
        let count = read.withUnsafeMutableBytes {
            getxattr(folder.path, "com.apple.FinderInfo", $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW)
        }
        XCTAssertEqual(count, 32)
        XCTAssertEqual(UInt16(read[8]) << 8 | UInt16(read[9]), 0x0410)
        let other = folder.appendingPathComponent("Other", isDirectory: true)
        try manager.createDirectory(at: other, withIntermediateDirectories: false)
        let missing = read.withUnsafeMutableBytes {
            getxattr(other.path, "com.apple.FinderInfo", $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW)
        }
        XCTAssertEqual(missing, -1)
        XCTAssertEqual(errno, ENOATTR)
    }

    // MARK: Run-loop modes

    /// LAD's `PartsSidebarScrollTests.waitForDragTrackingEffect`: a timer
    /// added for `.common` fires while the loop runs in `.eventTracking`.
    func testACommonTimerFiresWhileTheLoopRunsForEventTracking() {
        let tracking = RunLoop.Mode("NSEventTrackingRunLoopMode")
        final class Seen: @unchecked Sendable { var count = 0; var mode: RunLoop.Mode? }
        let seen = Seen()
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { _ in
            seen.count += 1
            seen.mode = RunLoop.current.currentMode
        }
        RunLoop.main.add(timer, forMode: .common)
        defer { timer.invalidate() }
        let deadline = Date(timeIntervalSinceNow: 3)
        while seen.count < 3, Date() < deadline {
            guard RunLoop.main.run(mode: tracking, before: Date(timeIntervalSinceNow: 0.05)) else { break }
        }
        XCTAssertGreaterThanOrEqual(seen.count, 3)
        XCTAssertEqual(seen.mode, tracking)
        // Apple's signature, which Windows Foundation lacks.
        RunLoop.main.acceptInput(forMode: RunLoop.Mode("NSModalPanelRunLoopMode"), before: Date(timeIntervalSinceNow: 0.01))
    }
}
