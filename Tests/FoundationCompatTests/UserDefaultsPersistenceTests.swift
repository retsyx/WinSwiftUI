// Defaults saved as they change (UserDefaultsPersistence.swift).
//
// A real save writes into the user's own profile, which a test must not
// touch, so each test replaces how a store is saved with a record of what
// would have been saved. The stores are suites of the test's own, changed in
// memory only.

@testable import FoundationCompat
import Foundation
import XCTest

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
    private var suiteName: String!

    override func setUp() {
        record = Record()
        let record = record!
        previousSave = persistence.replaceSave { record.add($0) }
        suiteName = "WSUDefaultsPersistenceTests-\(UUID().uuidString)"
        suite = UserDefaults(suiteName: suiteName)
        persistence.setEnabled(true)
    }

    override func tearDown() {
        persistence.setEnabled(false)
        for key in suite.dictionaryRepresentation().keys where key.hasPrefix("wsu.") { suite.removeObject(forKey: key) }
        persistence.replaceSave(previousSave)
    }

    /// Waits a while longer than a save takes to come.
    private func settle() {
        let waited = expectation(description: "settled")
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(400)) { waited.fulfill() }
        wait(for: [waited], timeout: 5)
    }

    func testAWriteIsSavedMomentsLaterOffTheWritingThread() {
        suite._wsuSet("on", forKey: "wsu.flag")
        XCTAssertEqual(suite.string(forKey: "wsu.flag"), "on", "the value is set at once")
        settle()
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
        settle()
        XCTAssertEqual(record.count(of: suite), 1)
        XCTAssertEqual(suite.integer(forKey: "wsu.count"), 19)
    }

    func testSynchronizingNowSavesWaitingStoresAndTheStandardStoreBeforeReturning() {
        suite._wsuSet(1, forKey: "wsu.now")
        _wsuSynchronizeDefaults()
        XCTAssertEqual(record.count(of: suite), 1, "the waiting store")
        XCTAssertEqual(record.count(of: .standard), 1, "and the standard store")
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
        settle()
        XCTAssertEqual(record.count(of: .standard), 1, "writes made before launch are saved")
    }
}
