import FoundationCompat
import XCTest

/// Answers `pong` itself.
private final class Responder: NSObject {
    var pongs = 0
    func pong() -> NSString {
        pongs += 1
        return "pong"
    }

    static let registered: Void = {
        _objcRegisterMethod(Responder.self, "pong") { o, _ in o.pong() }
    }()

    override init() {
        _ = Responder.registered
        super.init()
    }
}

/// An NSObject subclass that overrides `responds(to:)` and
/// `forwardingTarget(for:)`, as `objc-lower` leaves it: the overrides are
/// ordinary methods, registered under the selectors the runtime asks for,
/// and `super` is `_ObjCRootObject(self)`.
private final class Proxy: NSObject {
    let target: Responder

    init(_ target: Responder) {
        _ = Proxy.registered
        self.target = target
        super.init()
    }

    func responds(to aSelector: Selector!) -> Bool {
        _ObjCRootObject(self).responds(to: aSelector) || target.responds(to: aSelector)
    }

    func forwardingTarget(for aSelector: Selector!) -> Any? {
        target.responds(to: aSelector) ? target : _ObjCRootObject(self).forwardingTarget(for: aSelector)
    }

    static let registered: Void = {
        _objcRegisterMethod(Proxy.self, "respondsToSelector:") { o, a in o.responds(to: a[0] as Selector?) }
        _objcRegisterMethod(Proxy.self, "forwardingTargetForSelector:") { o, a in o.forwardingTarget(for: a[0] as Selector?) }
    }()
}

final class SelectorForwardingTests: XCTestCase {
    func testRespondsAndPerformHonourAClasssForwarding() {
        let responder = Responder()
        let proxy = Proxy(responder)
        let object: NSObject = proxy
        // Through NSObject, as framework code sees the object.
        XCTAssertTrue(object.responds(to: Selector("pong")))
        XCTAssertFalse(object.responds(to: Selector("missing")))
        XCTAssertTrue(object.forwardingTarget(for: Selector("pong")).map { $0 as AnyObject } === responder)
        XCTAssertNil(object.forwardingTarget(for: Selector("missing")))
        XCTAssertEqual(object.perform(Selector("pong"))?.takeUnretainedValue() as? NSString, "pong")
        XCTAssertEqual(responder.pongs, 1)
    }

    func testAnObjectWithoutOverridesAnswersByItsMethods() {
        let responder: NSObject = Responder()
        XCTAssertTrue(responder.responds(to: Selector("pong")))
        XCTAssertNil(responder.forwardingTarget(for: Selector("pong")))
        XCTAssertFalse(Proxy.instancesRespond(to: Selector("pong")), "a class's instances are asked by method")
    }
}
