import FoundationCompat
import WinSDK
import XCTest

/// `contentsOfDirectory(at:includingPropertiesForKeys:options:)` as the
/// standard overlay pins it: Sources/FoundationCompat/DirectoryListing.swift.
final class DirectoryListingTests: XCTestCase {
    private let manager = FileManager.default
    private var folder: URL!

    override func setUpWithError() throws {
        folder = manager.temporaryDirectory.appendingPathComponent("WSUListingTests-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? manager.removeItem(at: folder)
    }

    /// What Foundation lists of a folder that does not change, this lists
    /// too, except that a hidden file is also one whose name begins with a
    /// dot, as on a Mac (Foundation skips only what Windows marks hidden).
    func testAStillFolderIsListedAsFoundationListsIt() throws {
        try Data("a".utf8).write(to: folder.appendingPathComponent("file.txt"))
        try Data("b".utf8).write(to: folder.appendingPathComponent(".dot"))
        try Data("c".utf8).write(to: folder.appendingPathComponent("marked"))
        XCTAssertTrue(folder.appendingPathComponent("marked").withUnsafeFileSystemRepresentation { path in
            String(cString: path!).withCString(encodedAs: UTF16.self) { SetFileAttributesW($0, DWORD(FILE_ATTRIBUTE_HIDDEN)) }
        })
        try manager.createDirectory(at: folder.appendingPathComponent("sub folder"), withIntermediateDirectories: false)
        try Data("d".utf8).write(to: folder.appendingPathComponent("sub folder/inner"))

        for options: FileManager.DirectoryEnumerationOptions in [[], [.skipsHiddenFiles], [.skipsSubdirectoryDescendants]] {
            let listed = try manager._wsuContentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: options)
            var foundations = try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: options)
            if options.contains(.skipsHiddenFiles) { foundations.removeAll { $0.lastPathComponent == ".dot" } }
            XCTAssertEqual(listed.map(\.absoluteString).sorted(), foundations.map(\.absoluteString).sorted(), "\(options)")
            XCTAssertEqual(listed.filter(\.hasDirectoryPath).map(\.lastPathComponent), ["sub folder"])
        }
        let visible = try manager._wsuContentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)
        XCTAssertEqual(Set(visible.map(\.lastPathComponent)), ["file.txt", "sub folder"])
    }

    /// A folder that cannot be listed gives Foundation's error.
    func testAMissingFolderGivesFoundationsError() {
        let missing = folder.appendingPathComponent("missing", isDirectory: true)
        XCTAssertThrowsError(try manager._wsuContentsOfDirectory(at: missing, includingPropertiesForKeys: nil)) { error in
            XCTAssertEqual((error as NSError).domain, NSCocoaErrorDomain)
            XCTAssertEqual((error as NSError).code, CocoaError.Code.fileReadNoSuchFile.rawValue)
        }
    }

    /// An entry renamed or removed while the folder is listed is no failure,
    /// as on a Mac. (Foundation's own threw in about one listing in ten.)
    func testAnEntryThatGoesWhileTheFolderIsListedIsNoFailure() throws {
        final class Writer: @unchecked Sendable {
            private let lock = NSLock()
            private var stopping = false
            private var finished = false
            func stop() { lock.lock(); stopping = true; lock.unlock() }
            var isStopping: Bool { lock.lock(); defer { lock.unlock() }; return stopping }
            func finish() { lock.lock(); finished = true; lock.unlock() }
            var isFinished: Bool { lock.lock(); defer { lock.unlock() }; return finished }
        }
        let folder = self.folder!
        let writer = Writer()
        Thread.detachNewThread {
            var index = 0
            while !writer.isStopping {
                let temporary = folder.appendingPathComponent("\(index).tmp"), final = folder.appendingPathComponent("\(index).json")
                _ = FileManager.default.createFile(atPath: temporary.path, contents: Data("x".utf8))
                try? FileManager.default.moveItem(at: temporary, to: final)
                try? FileManager.default.removeItem(at: final)
                index += 1
            }
            writer.finish()
        }
        defer {
            writer.stop()
            while !writer.isFinished { Thread.sleep(forTimeInterval: 0.01) }
        }
        var failures = 0
        for _ in 0..<1500 {
            do {
                _ = try manager._wsuContentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            } catch {
                failures += 1
            }
        }
        XCTAssertEqual(failures, 0)
    }
}
