import WSUObjectiveC
import XCTest

// Classes as `objc-lower` leaves them: an override of `responds(to:)` or
// `forwardingTarget(for:)` is an ordinary method, registered under the
// selector the runtime asks for, with `_ObjCRootObject(self)` for `super`.

/// A protocol whose requirement Apple would declare optional, with the
/// default implementation the shim gives such a requirement.
private protocol Greeting: AnyObject {
    func greet(_ name: String) -> String
}

extension Greeting {
    func greet(_ name: String) -> String { "default" }
}

/// Implements the requirement.
private final class Greeter: Greeting {
    var greeted: [String] = []
    func greet(_ name: String) -> String {
        greeted.append(name)
        return "hello \(name)"
    }
    func wave() -> String { "wave" }
}

/// Does not implement it; the runtime is told it knows its methods.
private final class Silent: Greeting {}

/// Does not implement it; the runtime knows nothing of its methods.
private final class Unknown: Greeting {}

/// Has no method of its own but `own`, and forwards the rest.
private final class Forwarder: Greeting {
    var target: AnyObject?
    var declines: Set<String> = []
    var asked: [String] = []

    init(_ target: AnyObject?) { self.target = target }

    func responds(to aSelector: Selector!) -> Bool {
        asked.append("\(aSelector!)")
        guard !declines.contains("\(aSelector!)") else { return false }
        return _ObjCRootObject(self).responds(to: aSelector) || target.map { _objcResponds($0, to: aSelector) } == true
    }

    func forwardingTarget(for aSelector: Selector!) -> Any? {
        target ?? _ObjCRootObject(self).forwardingTarget(for: aSelector)
    }

    func own() -> String { "own" }
}

/// Forwards to itself, which Objective-C reads as not forwarding.
private final class SelfForwarder {
    func forwardingTarget(for aSelector: Selector!) -> Any? { self }
}

/// Forwards everything, without a `responds(to:)` of its own.
private final class PlainForwarder: Greeting {
    let target: AnyObject
    init(_ target: AnyObject) { self.target = target }
    func forwardingTarget(for aSelector: Selector!) -> Any? { target }
}

final class ForwardingTests: XCTestCase {
    override class func setUp() {
        _objcRegisterMethod(Greeter.self, "greet:") { o, a in o.greet(a[0] as String) }
        _objcRegisterMethod(Greeter.self, "wave") { o, _ in o.wave() }
        _objcRegisterKnownClass(Greeter.self)
        _objcRegisterKnownClass(Silent.self)
        _objcRegisterMethod(Forwarder.self, "respondsToSelector:") { o, a in o.responds(to: a[0] as Selector?) }
        _objcRegisterMethod(Forwarder.self, "forwardingTargetForSelector:") { o, a in o.forwardingTarget(for: a[0] as Selector?) }
        _objcRegisterMethod(Forwarder.self, "own") { o, _ in o.own() }
        _objcRegisterKnownClass(Forwarder.self)
        _objcRegisterMethod(SelfForwarder.self, "forwardingTargetForSelector:") { o, a in o.forwardingTarget(for: a[0] as Selector?) }
        _objcRegisterMethod(PlainForwarder.self, "forwardingTargetForSelector:") { o, a in o.forwardingTarget(for: a[0] as Selector?) }
    }

    // MARK: responds(to:)

    func testAClassThatOverridesRespondsAnswersForItself() {
        let forwarder = Forwarder(Greeter())
        XCTAssertTrue(_objcResponds(forwarder, to: "own"))
        XCTAssertTrue(_objcResponds(forwarder, to: "wave"), "the override adds its target's methods")
        XCTAssertFalse(_objcResponds(forwarder, to: "missing"))
        forwarder.declines = ["own"]
        XCTAssertFalse(_objcResponds(forwarder, to: "own"), "the override can deny a method the class has")
        XCTAssertEqual(forwarder.asked, ["own", "wave", "missing", "own"])
    }

    func testNSObjectsAnswerIsWhetherTheClassHasAMethod() {
        let forwarder = Forwarder(Greeter())
        XCTAssertTrue(_objcHasMethod(forwarder, "own"))
        XCTAssertFalse(_objcHasMethod(forwarder, "wave"))
        XCTAssertTrue(_ObjCRootObject(forwarder).responds(to: "own"))
        XCTAssertFalse(_ObjCRootObject(forwarder).responds(to: "wave"))
        XCTAssertFalse(_ObjCRootObject(forwarder).responds(to: nil))
        XCTAssertTrue(forwarder.asked.isEmpty, "the class's override is not asked")
        XCTAssertNil(_ObjCRootObject(forwarder).forwardingTarget(for: "wave"))
    }

    // MARK: Sending

    func testAMessageWithoutAMethodGoesToTheForwardingTarget() {
        let greeter = Greeter()
        let forwarder = Forwarder(greeter)
        XCTAssertEqual(_objcSend(forwarder, "own").value as? String, "own", "a method the receiver has is not forwarded")
        XCTAssertEqual(_objcSend(forwarder, "greet:", ["Ada"]).value as? String, "hello Ada")
        XCTAssertEqual(greeter.greeted, ["Ada"])
        XCTAssertFalse(_objcSend(forwarder, "missing").wasHandled, "the target has no method either")
        XCTAssertFalse(_objcSend(Forwarder(nil), "greet:", ["Ada"]).wasHandled)
        XCTAssertFalse(_objcSend(SelfForwarder(), "greet:", ["Ada"]).wasHandled)
        XCTAssertTrue(_objcForwardingTarget(forwarder, "x").map { $0 as AnyObject } === greeter)
        XCTAssertNil(_objcForwardingTarget(greeter, "x"))
    }

    func testForwardingChains() {
        let greeter = Greeter()
        let outer = Forwarder(Forwarder(greeter))
        XCTAssertEqual(_objcSend(outer, "wave").value as? String, "wave")
        XCTAssertTrue(_objcResponds(outer, to: "wave"))
    }

    // MARK: Optional requirements

    func testAnOptionalRequirementGoesToTheObjectThatImplementsIt() {
        let greeter = Greeter()
        var receiver: (any Greeting)? = greeter
        XCTAssertEqual(_objcOptional(receiver, "greet:")?.greet("Ada"), "hello Ada")
        receiver = nil
        XCTAssertNil(_objcOptional(receiver, "greet:")?.greet("Ada"))
        receiver = Forwarder(greeter)
        XCTAssertTrue(_objcOptional(receiver, "greet:") === greeter, "forwarded")
        XCTAssertEqual(_objcOptional(receiver, "greet:")?.greet("Grace"), "hello Grace")
        XCTAssertEqual(greeter.greeted, ["Ada", "Grace"])
    }

    func testAnOptionalRequirementAnObjectLacksIsNil() {
        XCTAssertNil(_objcOptional(Silent() as any Greeting, "greet:")?.greet("Ada"), "known to lack the method")
        let declining = Forwarder(Greeter())
        declining.declines = ["greet:"]
        XCTAssertNil(_objcOptional(declining as any Greeting, "greet:"), "its responds(to:) says no")
        XCTAssertNil(_objcOptional(Forwarder(nil) as any Greeting, "greet:"), "no method and no target")
        XCTAssertNil(_objcOptional(Forwarder(Silent()) as any Greeting, "greet:"), "the target lacks it too")
        // The runtime cannot tell that this class lacks it: the default answers.
        XCTAssertEqual(_objcOptional(Unknown() as any Greeting, "greet:")?.greet("Ada"), "default")
    }

    func testAFrameworksDelegateMessageReachesTheDefaultWhenAbsent() {
        // `_objcMessageTarget` never answers nil for an absent method: the
        // framework calls the default, which is what it does without one.
        let silent = Silent()
        XCTAssertTrue(_objcMessageTarget(silent as any Greeting, "greet:") === silent)
        let greeter = Greeter()
        XCTAssertTrue(_objcMessageTarget(Forwarder(greeter) as any Greeting, "greet:") === greeter)
        let declining = Forwarder(greeter)
        declining.declines = ["greet:"]
        XCTAssertNil(_objcMessageTarget(declining as any Greeting, "greet:"))
        XCTAssertNil(_objcMessageTarget(nil as (any Greeting)?, "greet:"))
    }

    func testAForwardingTargetIsNotAskedWhetherItResponds() {
        let inner = Forwarder(Greeter())
        inner.declines = ["greet:"]
        // Objective-C sends the forwarded message on without asking `inner`,
        // which has no method and forwards it in turn.
        XCTAssertEqual(_objcOptional(PlainForwarder(inner) as any Greeting, "greet:")?.greet("Ada"), "hello Ada")
        XCTAssertTrue(inner.asked.isEmpty)
    }
}
