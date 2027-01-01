import FoundationCompat
import WinSDK
import WSUDarwin
import XCTest

/// `contentsOfDirectory(at:includingPropertiesForKeys:options:)` and
/// `enumerator(at:includingPropertiesForKeys:options:errorHandler:)` as the
/// standard overlay pins them: Sources/FoundationCompat/DirectoryListing.swift.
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

    /// A file where a folder was asked for is answered as Foundation answers it.
    func testAFileWhereAFolderWasAskedForIsFoundationsAnswer() throws {
        let file = folder.appendingPathComponent("file.txt")
        try Data("a".utf8).write(to: file)
        let ours = Result { try manager._wsuContentsOfDirectory(at: file, includingPropertiesForKeys: nil, options: []) }
        let foundations = Result { try manager.contentsOfDirectory(at: file, includingPropertiesForKeys: nil, options: []) }
        switch (ours, foundations) {
        case (.success(let a), .success(let b)): XCTAssertEqual(a, b)
        case (.failure(let a), .failure(let b)):
            XCTAssertEqual((a as NSError).domain, (b as NSError).domain)
            XCTAssertEqual((a as NSError).code, (b as NSError).code)
        default: XCTFail("\(ours) is not what Foundation answers, \(foundations)")
        }
    }

    /// An enumeration goes on past an entry that goes meanwhile, with a
    /// handler and without one, and tells the handler of no error: what
    /// stays in the folder is always reached. (Foundation's own ends early
    /// without a handler, and reports the entry to one.)
    /// An app that counts what a folder holds, to limit what a program writes
    /// there, must hear of what it could not count: a folder nobody may list,
    /// and a file whose name Windows reads as another. A Mac's enumerator
    /// tells the handler of a folder it may not read.
    func testAnEnumerationTellsOfWhatIsThereAndCannotBeRead() throws {
        let folder = self.folder!
        try Data().write(to: folder.appendingPathComponent("plain.txt"))
        for mode in [mode_t(0), 0o300] {
            let hidden = folder.appendingPathComponent("hidden-\(mode)", isDirectory: true)
            try manager.createDirectory(at: hidden, withIntermediateDirectories: false)
            try Data(count: 10).write(to: hidden.appendingPathComponent("inside"))
            XCTAssertEqual(WSUDarwin.chmod(hidden.path, mode), 0)
        }
        defer { for mode in [mode_t(0), 0o300] { _ = WSUDarwin.chmod(folder.appendingPathComponent("hidden-\(mode)").path, 0o700) } }
        // A name with a dot at its end, which only the extended-length form of a path names.
        let dotted = #"\\?\"# + folder.path.replacingOccurrences(of: "/", with: "\\") + "\\dotted."
        let made = dotted.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_WRITE), 0, nil, DWORD(CREATE_NEW), 0, nil)
        }
        XCTAssertNotEqual(made, INVALID_HANDLE_VALUE)
        CloseHandle(made)
        defer { _ = dotted.withCString(encodedAs: UTF16.self) { DeleteFileW($0) } }

        var told: [String: Int] = [:]
        var listed: [String] = []
        let entries = try XCTUnwrap(manager._wsuEnumerator(at: folder, includingPropertiesForKeys: nil) { item, error in
            told[item.lastPathComponent] = (error as? CocoaError)?.code.rawValue ?? -1
            return true
        })
        while let entry = entries.nextObject() as? URL { listed.append(entry.lastPathComponent) }
        XCTAssertTrue(listed.contains("plain.txt"), "\(listed)")
        XCTAssertFalse(listed.contains("inside"), "what a folder nobody may list holds was listed: \(listed)")
        let refused = CocoaError.fileReadNoPermission.rawValue
        XCTAssertEqual(told["hidden-0"], refused, "\(told), listed \(listed)")
        XCTAssertEqual(told["hidden-192"], refused, "\(told), listed \(listed)")
        XCTAssertTrue(listed.contains { $0.hasPrefix("dotted") } || told.keys.contains { $0.hasPrefix("dotted") },
                      "a file was neither listed nor told of: \(told), listed \(listed)")

        // A handler that stops at the first of them ends the enumeration there.
        var stops = 0
        let stopped = try XCTUnwrap(manager._wsuEnumerator(at: folder, includingPropertiesForKeys: nil) { _, _ in
            stops += 1
            return false
        })
        while stopped.nextObject() != nil {}
        XCTAssertEqual(stops, 1)
    }

    func testAnEnumerationGoesOnPastAnEntryThatGoesMeanwhile() throws {
        final class Writer: @unchecked Sendable {
            private let lock = NSLock()
            private var stopping = false
            private var finished = false
            private var count = 0
            func stop() { lock.lock(); stopping = true; lock.unlock() }
            var isStopping: Bool { lock.lock(); defer { lock.unlock() }; return stopping }
            func finish() { lock.lock(); finished = true; lock.unlock() }
            var isFinished: Bool { lock.lock(); defer { lock.unlock() }; return finished }
            func round() { lock.lock(); count += 1; lock.unlock() }
            var rounds: Int { lock.lock(); defer { lock.unlock() }; return count }
        }
        let folder = self.folder!
        let inner = folder.appendingPathComponent("zz-inner", isDirectory: true)
        try manager.createDirectory(at: inner, withIntermediateDirectories: false)
        try Data().write(to: inner.appendingPathComponent("last.txt"))
        let writer = Writer()
        Thread.detachNewThread {
            var index = 0
            while !writer.isStopping {
                let temporary = folder.appendingPathComponent("\(index).tmp"), final = folder.appendingPathComponent("\(index).json")
                _ = FileManager.default.createFile(atPath: temporary.path, contents: Data("x".utf8))
                try? FileManager.default.moveItem(at: temporary, to: final)
                try? FileManager.default.removeItem(at: final)
                index += 1
                writer.round()
            }
            writer.finish()
        }
        defer {
            writer.stop()
            while !writer.isFinished { Thread.sleep(forTimeInterval: 0.01) }
        }
        var reported = 0
        let end = Date().addingTimeInterval(2)
        while Date() < end {
            for handler in [nil, { (_: URL, _: any Error) -> Bool in reported += 1; return false }] as [((URL, any Error) -> Bool)?] {
                let entries = try XCTUnwrap(manager._wsuEnumerator(at: folder, includingPropertiesForKeys: nil, options: [], errorHandler: handler))
                var names: Set<String> = []
                for case let item as URL in entries { names.insert(item.lastPathComponent) }
                XCTAssertTrue(names.isSuperset(of: ["zz-inner", "last.txt"]), "\(names)")
            }
        }
        XCTAssertEqual(reported, 0, "an entry that went was reported as an error")
        XCTAssertGreaterThan(writer.rounds, 50, "nothing changed the folder meanwhile")
    }

    /// An entry that went is no error though a file of its name is back by
    /// the time the error is looked at, as the temporary file of
    /// Foundation's atomic writes, which has one name, comes back.
    func testAnEntryThatGoesAndComesBackUnderItsNameIsNoFailure() throws {
        final class Writer: @unchecked Sendable {
            private let lock = NSLock()
            private var stopping = false
            private var finished = false
            private var count = 0
            func stop() { lock.lock(); stopping = true; lock.unlock() }
            var isStopping: Bool { lock.lock(); defer { lock.unlock() }; return stopping }
            func finish() { lock.lock(); finished = true; lock.unlock() }
            var isFinished: Bool { lock.lock(); defer { lock.unlock() }; return finished }
            func round() { lock.lock(); count += 1; lock.unlock() }
            var rounds: Int { lock.lock(); defer { lock.unlock() }; return count }
        }
        let same = folder.appendingPathComponent("same.tmp")
        let writer = Writer()
        Thread.detachNewThread {
            while !writer.isStopping {
                try? Data("x".utf8).write(to: same)
                try? FileManager.default.removeItem(at: same)
                writer.round()
            }
            writer.finish()
        }
        defer {
            writer.stop()
            while !writer.isFinished { Thread.sleep(forTimeInterval: 0.01) }
        }
        var reported: [String] = []
        let end = Date().addingTimeInterval(1)
        while Date() < end {
            let entries = try XCTUnwrap(manager._wsuEnumerator(at: folder, includingPropertiesForKeys: nil, options: [], errorHandler: { item, error in
                reported.append("\(item.lastPathComponent): \(error)")
                return true
            }))
            for case _ as URL in entries {}
        }
        XCTAssertEqual(reported.count, 0, "an entry that went was reported as an error: \(reported.prefix(3))")
        XCTAssertGreaterThan(writer.rounds, 50, "nothing changed the folder meanwhile")
    }
}
