// `UserDefaults` as Mac code uses it: compiled the way an app is, with the
// standard overlay in its module, so `standard`, `init?(suiteName:)` and the
// persistent-domain members below are pins, which give a store of the shim's
// class (FoundationCompat/UserDefaultsPersistence.swift): it is saved moments
// after it changes, and is kept in the local application data folder the
// environment names. The setters are Foundation's own, which an app's
// subclass can override.
//
// The test points `LOCALAPPDATA` at a folder of its own in the temporary
// directory, so that every store it makes, and every real save, stays there.

@testable import FoundationCompat
import Foundation
import WinSDK
import XCTest

/// An app's own subclass, as LAD's tests have one to keep their preferences
/// in memory, written as `objc-lower` leaves it: a subclass of the shim's
/// class where the app wrote `UserDefaults`.
private final class MemoryDefaults: _WSUUserDefaults {
    private let lock = NSLock()
    private var values: [String: Any] = [:]

    init() { super.init(suiteName: nil)! }

    override func object(forKey key: String) -> Any? { lock.withLock { values[key] } }
    override func set(_ value: Any?, forKey key: String) { lock.withLock { values[key] = value } }
    override func removeObject(forKey key: String) { lock.withLock { values[key] = nil } }

    var keys: Set<String> { lock.withLock { Set(values.keys) } }
}

final class UserDefaultsPinsTests: XCTestCase {
    private final class Record: @unchecked Sendable {
        private let lock = NSLock()
        private var saved: [ObjectIdentifier] = []
        func add(_ store: UserDefaults) { lock.withLock { saved.append(ObjectIdentifier(store)) } }
        func count(of store: UserDefaults) -> Int { lock.withLock { saved.filter { $0 == ObjectIdentifier(store) }.count } }
    }

    private var folder: URL!
    private var previousLocal: String?

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("WSUDefaultsPins-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        previousLocal = ProcessInfo.processInfo.environment["LOCALAPPDATA"]
        XCTAssertTrue(setLocal(_wsuWindowsPath(folder.path)))
    }

    override func tearDown() {
        _ = setLocal(previousLocal)
        try? FileManager.default.removeItem(at: folder)
    }

    private func setLocal(_ value: String?) -> Bool {
        let name = Array("LOCALAPPDATA".utf16) + [0]
        guard let value else { return SetEnvironmentVariableW(name, nil) }
        return SetEnvironmentVariableW(name, Array(value.utf16) + [0])
    }

    func testTheStandardStoreIsTheShims() {
        XCTAssertTrue(UserDefaults.standard === _wsuStandardDefaults)
    }

    func testEveryStoreAnAppMakesIsOfTheShimsClass() throws {
        let name = "WSUMade-\(UUID().uuidString.prefix(8))"
        let suite = try XCTUnwrap(UserDefaults(suiteName: name))
        let inferred: UserDefaults? = .init(suiteName: name)
        let make: (String?) -> UserDefaults? = UserDefaults.init(suiteName:)
        for store in [suite, try XCTUnwrap(inferred), try XCTUnwrap(make(name)), UserDefaults.standard] {
            XCTAssertTrue(type(of: store) == _WSUUserDefaults.self, "\(type(of: store))")
        }
        XCTAssertFalse(suite === inferred, "a new object each time")

        // No suite name is the standard store, as on a Mac.
        let unnamed = try XCTUnwrap(UserDefaults(suiteName: nil))
        XCTAssertFalse(unnamed === UserDefaults.standard)
        let key = "wsu.unnamed-\(UUID().uuidString.prefix(8))"
        unnamed.set("shared", forKey: key)
        XCTAssertEqual(UserDefaults.standard.string(forKey: key), "shared")
        UserDefaults.standard.removeObject(forKey: key)
        XCTAssertNil(unnamed.object(forKey: key))
    }

    func testAnAppsOwnSubclassKeepsWhatItIsGivenAndNothingOfItIsSaved() throws {
        let persistence = _WSUDefaultsPersistence.shared
        let record = Record()
        let previous = persistence.replaceSave { record.add($0) }
        persistence.setEnabled(true)
        defer {
            persistence.setEnabled(false)
            persistence.replaceSave(previous)
        }

        let memory = MemoryDefaults()
        let defaults: UserDefaults = memory
        let place = URL(fileURLWithPath: NSTemporaryDirectory())
        defaults.set(1, forKey: "wsu.count")
        defaults.set(true, forKey: "wsu.flag")
        defaults.set(place, forKey: "wsu.folder")
        defaults.set("Claude", forKey: "wsu.text")
        defaults.set(1.25, forKey: "wsu.scale")
        XCTAssertEqual(memory.keys, ["wsu.count", "wsu.flag", "wsu.folder", "wsu.text", "wsu.scale"], "through its own set(_:forKey:)")
        XCTAssertTrue(defaults.bool(forKey: "wsu.flag"), "through its own object(forKey:)")
        XCTAssertEqual(defaults.string(forKey: "wsu.text"), "Claude")
        XCTAssertEqual(defaults.integer(forKey: "wsu.count"), 1)
        XCTAssertEqual(defaults.url(forKey: "wsu.folder")?.lastPathComponent, place.lastPathComponent)
        defaults.removeObject(forKey: "wsu.count")
        XCTAssertEqual(memory.keys, ["wsu.flag", "wsu.folder", "wsu.text", "wsu.scale"], "through its own removeObject(forKey:)")
        XCTAssertNil(defaults.object(forKey: "wsu.count"))

        // The standard store, whose name it was made with, has none of it,
        // and the object is not saved.
        XCTAssertNil(UserDefaults.standard.object(forKey: "wsu.text"))
        _wsuSynchronizeDefaults()
        XCTAssertEqual(record.count(of: memory), 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [], "nothing is written where the app's stores are kept")
    }

    func testASuiteIsKeptInTheFolderTheEnvironmentNames() throws {
        let name = "WSUSuite-\(UUID().uuidString.prefix(8))"
        let suite = try XCTUnwrap(UserDefaults(suiteName: name))
        suite.set("here", forKey: "place")
        XCTAssertTrue(suite.synchronize())
        let file = folder.appendingPathComponent(name + ".plist")
        let saved = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String: Any]
        XCTAssertEqual(saved?["place"] as? String, "here")
        suite.removeObject(forKey: "place")
        XCTAssertTrue(suite.synchronize())
    }

    /// LAD's tests make a suite and clear it by the same name.
    func testAPersistentDomainIsTheSuiteOfItsName() throws {
        let name = "WSUDomain-\(UUID().uuidString.prefix(8))"
        let suite = try XCTUnwrap(UserDefaults(suiteName: name))
        suite.set(3, forKey: "count")
        XCTAssertEqual(UserDefaults.standard.persistentDomain(forName: name)?["count"] as? Int, 3)
        UserDefaults.standard.removePersistentDomain(forName: name)
        XCTAssertNil(suite.object(forKey: "count"), "clearing the domain clears the suite")
        UserDefaults.standard.setPersistentDomain(["mode": "edges"], forName: name)
        XCTAssertEqual(suite.string(forKey: "mode"), "edges")
        let file = folder.appendingPathComponent(name + ".plist")
        let saved = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String: Any]
        XCTAssertEqual(saved?["mode"] as? String, "edges", "kept in the folder the environment names")
        UserDefaults.standard.removePersistentDomain(forName: name)
    }

    func testEachSetterAsMacCodeCallsItSavesTheStore() throws {
        let persistence = _WSUDefaultsPersistence.shared
        let record = Record()
        let previous = persistence.replaceSave { record.add($0) }
        persistence.setEnabled(true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "WSUDefaultsPins"))
        defer {
            persistence.setEnabled(false)
            for key in ["text", "count", "ratio", "scale", "flag", "folder", "optional"] {
                defaults.removeObject(forKey: key)
            }
            persistence.replaceSave(previous)
        }

        let place = URL(fileURLWithPath: NSTemporaryDirectory())
        let nothing: String? = nil
        let writes: [(String, () -> Void)] = [
            ("a string", { defaults.set("Claude", forKey: "text") }),
            ("an integer literal", { defaults.set(4, forKey: "count") }),
            ("a Float", { defaults.set(Float(0.5), forKey: "ratio") }),
            ("a Double", { defaults.set(1.25, forKey: "scale") }),
            ("a Bool", { defaults.set(true, forKey: "flag") }),
            ("a URL", { defaults.set(place, forKey: "folder") }),
            ("nil", { defaults.set(nothing, forKey: "optional") }),
            ("a removal", { defaults.removeObject(forKey: "text") }),
        ]
        for (name, write) in writes {
            let before = record.count(of: defaults)
            write()
            _wsuSynchronizeDefaults()
            XCTAssertEqual(record.count(of: defaults), before + 1, "\(name): the store was saved")
        }
        XCTAssertNil(defaults.string(forKey: "text"))
        XCTAssertEqual(defaults.integer(forKey: "count"), 4)
        XCTAssertEqual(defaults.float(forKey: "ratio"), 0.5)
        XCTAssertEqual(defaults.double(forKey: "scale"), 1.25)
        XCTAssertTrue(defaults.bool(forKey: "flag"))
        XCTAssertNotNil(defaults.url(forKey: "folder"))
        XCTAssertNil(defaults.object(forKey: "optional"))
    }
}
