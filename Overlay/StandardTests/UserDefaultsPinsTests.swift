// `UserDefaults`'s setters as Mac code calls them: compiled the way an app is,
// with the standard overlay in its module, so each call below is a pin, and
// the store it changes is saved moments later
// (FoundationCompat/UserDefaultsPersistence.swift).
//
// A real save writes into the user's own profile, which a test must not
// touch, so the test records what would have been saved instead. The store is
// a suite of the test's own, changed in memory only.

@testable import FoundationCompat
import Foundation
import XCTest

final class UserDefaultsPinsTests: XCTestCase {
    private final class Record: @unchecked Sendable {
        private let lock = NSLock()
        private var saved: [ObjectIdentifier] = []
        func add(_ store: UserDefaults) { lock.withLock { saved.append(ObjectIdentifier(store)) } }
        func count(of store: UserDefaults) -> Int { lock.withLock { saved.filter { $0 == ObjectIdentifier(store) }.count } }
    }

    func testEachSetterAsMacCodeCallsItSavesTheStore() throws {
        let persistence = _WSUDefaultsPersistence.shared
        let record = Record()
        let previous = persistence.replaceSave { record.add($0) }
        persistence.setEnabled(true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "WSUDefaultsPins-\(UUID().uuidString)"))
        defer {
            persistence.setEnabled(false)
            for key in ["text", "count", "ratio", "scale", "flag", "folder", "optional"] {
                defaults.removeObject(forKey: key)
            }
            persistence.replaceSave(previous)
        }

        let folder = URL(fileURLWithPath: NSTemporaryDirectory())
        let nothing: String? = nil
        let writes: [(String, () -> Void)] = [
            ("a string", { defaults.set("Claude", forKey: "text") }),
            ("an integer literal", { defaults.set(4, forKey: "count") }),
            ("a Float", { defaults.set(Float(0.5), forKey: "ratio") }),
            ("a Double", { defaults.set(1.25, forKey: "scale") }),
            ("a Bool", { defaults.set(true, forKey: "flag") }),
            ("a URL", { defaults.set(folder, forKey: "folder") }),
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
