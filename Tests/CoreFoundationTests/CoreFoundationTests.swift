import WSUCoreFoundation
import XCTest

final class CoreFoundationTests: XCTestCase {
    /// The check Mac code makes to tell a JSON Boolean from a JSON number.
    private func isBoolean(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber else { return nil }
        return CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    func testJSONBooleansAreBooleansAndNumbersAreNot() throws {
        let json = Data(#"{"yes": true, "no": false, "one": 1, "zero": 0, "real": 1.5, "big": 300, "text": "x"}"#.utf8)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Any])

        XCTAssertEqual(isBoolean(object["yes"]), true)
        XCTAssertEqual(isBoolean(object["no"]), true)
        XCTAssertEqual(isBoolean(object["one"]), false)
        XCTAssertEqual(isBoolean(object["zero"]), false)
        XCTAssertEqual(isBoolean(object["real"]), false)
        XCTAssertEqual(isBoolean(object["big"]), false)
        XCTAssertNil(isBoolean(object["text"]))

        let number = try XCTUnwrap(object["one"] as? NSNumber)
        XCTAssertEqual(CFGetTypeID(number), CFNumberGetTypeID())
        XCTAssertNotEqual(CFNumberGetTypeID(), CFBooleanGetTypeID())
    }

    func testSwiftValuesBridgedToNSNumber() {
        XCTAssertEqual(isBoolean(true as Any), true)
        XCTAssertEqual(isBoolean(1 as Any), false)
        XCTAssertEqual(isBoolean(Int8(1) as Any), false)
        XCTAssertEqual(isBoolean(UInt8(1) as Any), false)
        XCTAssertEqual(isBoolean(1.0 as Any), false)
        XCTAssertEqual(CFGetTypeID(NSNumber(value: false)), CFBooleanGetTypeID())
        XCTAssertEqual(CFGetTypeID(NSNumber(value: Int8(1))), CFNumberGetTypeID())
        XCTAssertEqual(CFGetTypeID(kCFBooleanTrue), CFBooleanGetTypeID())
        XCTAssertTrue(CFBooleanGetValue(kCFBooleanTrue))
    }

    func testOtherTypeIdentifiers() {
        XCTAssertEqual(CFGetTypeID("text" as NSString), CFStringGetTypeID())
        XCTAssertEqual(CFGetTypeID(Data([1]) as CFData), CFDataGetTypeID())
        XCTAssertEqual(CFGetTypeID(["a": 1] as CFDictionary), CFDictionaryGetTypeID())
        XCTAssertEqual(CFGetTypeID([1, 2] as CFArray), CFArrayGetTypeID())
        XCTAssertEqual(CFGetTypeID(NSNull()), CFNullGetTypeID())
    }

    func testBridgingCastsThroughTheAliases() {
        let string = "public.png" as CFString
        XCTAssertEqual(string as String, "public.png")
        let options = ["cache" as CFString: false] as CFDictionary
        XCTAssertEqual(options.count, 1)
        let typed = options as? [CFString: Any]
        XCTAssertEqual(typed?.count, 1)
    }

    func testRunLoopObserversFireInOrderAndStopWhenInvalidated() {
        let loop: CFRunLoop = CFRunLoopGetMain()
        var log: [String] = []
        let late = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 10) { _, activity in
            XCTAssertEqual(activity, .beforeWaiting)
            log.append("late")
        }
        let early = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, -5) { _, _ in
            log.append("early")
        }
        let once = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.allActivities.rawValue, false, 0) { _, _ in
            log.append("once")
        }
        CFRunLoopAddObserver(loop, late, .commonModes)
        CFRunLoopAddObserver(loop, early, .commonModes)
        CFRunLoopAddObserver(loop, once, .defaultMode)
        XCTAssertTrue(CFRunLoopContainsObserver(loop, late, .commonModes))

        loop._notifyObservers(.beforeWaiting)
        XCTAssertEqual(log, ["early", "once", "late"])
        XCTAssertFalse(CFRunLoopObserverIsValid(once))

        loop._notifyObservers(.afterWaiting)
        XCTAssertEqual(log, ["early", "once", "late"])

        CFRunLoopObserverInvalidate(early)
        loop._notifyObservers(.beforeWaiting)
        XCTAssertEqual(log, ["early", "once", "late", "late"])
        XCTAssertFalse(CFRunLoopContainsObserver(loop, early, .commonModes))

        CFRunLoopObserverInvalidate(late)
        loop._notifyObservers(.beforeWaiting)
        XCTAssertEqual(log.count, 4)
    }
}
