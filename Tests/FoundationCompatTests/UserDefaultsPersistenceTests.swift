// Defaults saved as they change, and where they are kept
// (UserDefaultsPersistence.swift).
//
// Each test's stores are named by paths in a folder of its own in the
// temporary directory, so that even a real save stays there: Core Foundation
// saves every changed store of the process at once. Most tests replace how a
// store is saved with a record of what would have been saved.

@testable import FoundationCompat
import Foundation
import XCTest

final class UserDefaultsLocationTests: XCTestCase {
    func testAStoreIsKeptUnderItsNameInTheFolder() {
        let folder = #"C:\Users\someone\AppData\Local"#
        func path(_ name: String?) -> String { _wsuDefaultsPath(forSuite: name, folder: folder, standardName: "studio.lad.cad") }
        XCTAssertEqual(path(nil), folder + #"\studio.lad.cad"#, "the standard store, by the bundle identifier")
        XCTAssertEqual(path(""), folder + #"\studio.lad.cad"#)
        XCTAssertEqual(path("group.example.shared"), folder + #"\group.example.shared"#, "a suite, by its name")
        XCTAssertEqual(path(#"D:\elsewhere\store"#), #"D:\elsewhere\store"#, "a path is kept")
        XCTAssertEqual(path(#"\\server\share\store"#), #"\\server\share\store"#)
    }

    /// Core Foundation keeps a store named by an absolute path at that path:
    /// what the standard store and the suites rely on.
    func testAStoreNamedByAPathIsSavedThere() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("WSUDefaultsLocation-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let name = _wsuWindowsPath(folder.path) + #"\probe"#
        let store = try XCTUnwrap(UserDefaults(suiteName: name))
        store.set("kept", forKey: "wsu.where")
        XCTAssertTrue(store.synchronize())
        let file = folder.appendingPathComponent("probe.plist")
        let saved = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String: Any]
        XCTAssertEqual(saved?["wsu.where"] as? String, "kept")
        store.removeObject(forKey: "wsu.where")
        XCTAssertTrue(store.synchronize())
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "an emptied store's file is removed")
    }
}

final class UserDefaultsPersistenceTests: XCTestCase {
    /// The stores that would have been saved, and on which threads.
    private final class Record: @unchecked Sendable {
        private let lock = NSLock()
        private var saved: [(store: ObjectIdentifier, onMain: Bool)] = []

        func add(_ store: UserDefaults) {
            let entry = (ObjectIdentifier(store), Thread.isMainThread)
            lock.withLock { saved.append(entry) }
        }

        func count(of store: UserDefaults) -> Int {
            lock.withLock { saved.filter { $0.store == ObjectIdentifier(store) }.count }
        }

        var anyOnMain: Bool { lock.withLock { saved.contains { $0.onMain } } }
        var isEmpty: Bool { lock.withLock { saved.isEmpty } }
    }

    private let persistence = _WSUDefaultsPersistence.shared
    private var record: Record!
    private var previousSave: ((UserDefaults) -> Void)!
    private var suite: UserDefaults!
    private var folder: URL!

    override func setUpWithError() throws {
        record = Record()
        let record = record!
        previousSave = persistence.replaceSave { record.add($0) }
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("WSUDefaultsPersistence-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        suite = UserDefaults(suiteName: _wsuWindowsPath(folder.path) + #"\store"#)
        persistence.setEnabled(true)
    }

    override func tearDown() {
        persistence.setEnabled(false)
        for key in suite.dictionaryRepresentation().keys where key.hasPrefix("wsu.") { suite.removeObject(forKey: key) }
        persistence.replaceSave(previousSave)
        try? FileManager.default.removeItem(at: folder)
    }

    /// Waits a while longer than a save takes to come.
    private func settle() {
        let waited = expectation(description: "settled")
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(400)) { waited.fulfill() }
        wait(for: [waited], timeout: 5)
    }

    /// Waits for a store's first save, which a loaded machine (`swift test
    /// --parallel`) brings later than `settle()` waits, and then settles,
    /// for a save that would follow it.
    private func settle(afterSaveOf store: UserDefaults) {
        let deadline = Date().addingTimeInterval(10)
        while record.count(of: store) == 0, Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        settle()
    }

    func testAWriteIsSavedMomentsLaterOffTheWritingThread() {
        suite._wsuSet("on", forKey: "wsu.flag")
        XCTAssertEqual(suite.string(forKey: "wsu.flag"), "on", "the value is set at once")
        settle(afterSaveOf: suite)
        XCTAssertEqual(record.count(of: suite), 1, "the store was saved")
        XCTAssertFalse(record.anyOnMain, "not on the writing thread")
    }

    func testEveryFormOfWriteSavesItsStore() {
        let writes: [(String, (UserDefaults) -> Void)] = [
            ("Any?", { $0._wsuSet("text", forKey: "wsu.any") }),
            ("Int", { $0._wsuSet(3, forKey: "wsu.int") }),
            ("Float", { $0._wsuSet(Float(1.5), forKey: "wsu.float") }),
            ("Double", { $0._wsuSet(2.5, forKey: "wsu.double") }),
            ("Bool", { $0._wsuSet(true, forKey: "wsu.bool") }),
            ("URL?", { $0._wsuSet(URL(fileURLWithPath: "C:\\folder\\file.txt"), forKey: "wsu.url") }),
            ("removeObject", { $0._wsuRemoveObject(forKey: "wsu.any") }),
        ]
        for (name, write) in writes {
            let before = record.count(of: suite)
            write(suite)
            _wsuSynchronizeDefaults()
            XCTAssertEqual(record.count(of: suite), before + 1, "\(name): the store was saved")
        }
        XCTAssertNil(suite.object(forKey: "wsu.any"))
        XCTAssertEqual(suite.integer(forKey: "wsu.int"), 3)
        XCTAssertEqual(suite.float(forKey: "wsu.float"), 1.5)
        XCTAssertEqual(suite.double(forKey: "wsu.double"), 2.5)
        XCTAssertTrue(suite.bool(forKey: "wsu.bool"))
        XCTAssertNotNil(suite.url(forKey: "wsu.url"))
    }

    func testABurstOfWritesIsSavedOnce() {
        for index in 0..<20 { suite._wsuSet(index, forKey: "wsu.count") }
        settle(afterSaveOf: suite)
        XCTAssertEqual(record.count(of: suite), 1)
        XCTAssertEqual(suite.integer(forKey: "wsu.count"), 19)
    }

    func testSynchronizingNowSavesWaitingStoresAndTheStandardStoreBeforeReturning() {
        suite._wsuSet(1, forKey: "wsu.now")
        _wsuSynchronizeDefaults()
        XCTAssertEqual(record.count(of: suite), 1, "the waiting store")
        XCTAssertEqual(record.count(of: _wsuStandardDefaults), 1, "and the standard store")
        settle()
        XCTAssertEqual(record.count(of: suite), 1, "and not again")
    }

    func testNothingIsSavedWhileSavingIsOff() {
        persistence.setEnabled(false)
        suite._wsuSet(1, forKey: "wsu.off")
        _wsuDefaultsChanged(suite)
        _wsuSynchronizeDefaults()
        settle()
        XCTAssertTrue(record.isEmpty)
        XCTAssertEqual(suite.integer(forKey: "wsu.off"), 1, "the value is still set")
    }

    func testTurningSavingOnSavesTheStandardStore() {
        persistence.setEnabled(false)
        _wsuSaveDefaultsAsTheyChange()
        settle(afterSaveOf: _wsuStandardDefaults)
        XCTAssertEqual(record.count(of: _wsuStandardDefaults), 1, "writes made before launch are saved")
    }
}
