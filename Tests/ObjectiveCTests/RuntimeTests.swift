import WSUObjectiveC
import XCTest

private class Base {
    var log: [String] = []
    func ping() { log.append("base.ping") }
    func take(_ sender: Any?) { log.append("base.take(\(sender.map { "\($0)" } ?? "nil"))") }
    func add(_ a: Int, to b: Int) -> Int { a + b }
    func maybe(_ flag: Bool) -> String? { flag ? "yes" : nil }
    class func make() -> String { "made" }
}

private final class Derived: Base {
    override func ping() { log.append("derived.ping") }
    func only() { log.append("derived.only") }
}

@MainActor
private final class Isolated {
    var hits = 0
    func bump(_ amount: Int) { hits += amount }
}

/// As the lowering declares for a module; this one registers `Unmade`.
enum __ObjCLoweredModule: _ObjCLoweredModule {
    static func _register() {
        _objcRegisterMethod(Unmade.self, "wait") { o, _ in o.wait() }
        _objcRegisterClassMethod(Unmade.self, "count") { c, _ in c.count() }
    }
}

private class Unmade {
    func wait() {}
    class func count() -> Int { 3 }
}

private final class UnmadeToo: Unmade {}

final class RuntimeTests: XCTestCase {
    /// A class answers for its methods before an instance of it, or anything
    /// else of its module, has run the module's registrations.
    func testAClassAnswersBeforeAnyInstanceIsMade() {
        XCTAssertFalse(_objcInstancesRespond(UnmadeToo.self, to: "other"))
        XCTAssertTrue(_objcInstancesRespond(UnmadeToo.self, to: "wait"))
        XCTAssertTrue(_objcInstancesRespond(Unmade.self, to: "wait"))
        XCTAssertEqual(_objcSendClass(UnmadeToo.self, "count").value as? Int, 3)
    }

    override class func setUp() {
        _objcRegisterMethod(Base.self, "ping") { o, _ in o.ping() }
        _objcRegisterMethod(Base.self, "take:") { o, a in o.take(a[0]) }
        _objcRegisterMethod(Base.self, "add:to:") { o, a in o.add(a[0], to: a[1]) }
        _objcRegisterMethod(Base.self, "maybe:") { o, a in o.maybe(a[0]) }
        _objcRegisterClassMethod(Base.self, "make") { c, _ in c.make() }
        _objcRegisterMethod(Derived.self, "only") { o, _ in o.only() }
        _objcRegisterMethod(Isolated.self, "bump:") { o, a in o.bump(a[0]) }
    }

    func testSelectorEqualityIsByName() {
        XCTAssertEqual(Selector("clicked:"), "clicked:")
        XCTAssertNotEqual(Selector("clicked:"), Selector("clicked"))
        XCTAssertEqual(Selector("a:b:")._argumentCount, 2)
        XCTAssertEqual("\(Selector("paste:"))", "paste:")
    }

    func testSendReachesRegisteredMethod() {
        let object = Base()
        XCTAssertTrue(_objcSend(object, "ping").wasHandled)
        XCTAssertEqual(object.log, ["base.ping"])
    }

    func testSendUsesSwiftOverrideThroughSuperclassRegistration() {
        // `ping` is registered on Base only. The implementation calls the
        // method on the receiver, so a subclass override runs.
        let object = Derived()
        _objcSend(object, "ping")
        XCTAssertEqual(object.log, ["derived.ping"])
    }

    func testSubclassOnlyMethodIsNotVisibleOnSuperclass() {
        XCTAssertTrue(_objcResponds(Derived(), to: "only"))
        XCTAssertFalse(_objcResponds(Base(), to: "only"))
    }

    func testUnknownSelectorIsNotHandled() {
        XCTAssertFalse(_objcSend(Base(), "missing:").wasHandled)
        XCTAssertFalse(_objcResponds(Base(), to: "missing:"))
    }

    func testArgumentsAreTypedByTheMethod() {
        let object = Base()
        XCTAssertEqual(_objcSend(object, "add:to:", [2, 40]).value as? Int, 42)
        _objcSend(object, "take:", ["sender"])
        _objcSend(object, "take:", [nil])
        _objcSend(object, "take:")
        XCTAssertEqual(object.log, ["base.take(sender)", "base.take(nil)", "base.take(nil)"])
    }

    func testNilResultIsNil() {
        let object = Base()
        XCTAssertEqual(_objcSend(object, "maybe:", [true]).value as? String, "yes")
        let result = _objcSend(object, "maybe:", [false])
        XCTAssertTrue(result.wasHandled)
        XCTAssertNil(result.value)
    }

    func testVoidResultIsNil() {
        let result = _objcSend(Base(), "ping")
        XCTAssertTrue(result.wasHandled)
        XCTAssertNil(result.value)
    }

    func testClassMethod() {
        XCTAssertEqual(_objcSendClass(Derived.self, "make").value as? String, "made")
        XCTAssertFalse(_objcSendClass(Base.self, "ping").wasHandled)
    }

    @MainActor
    func testMainActorIsolatedMethod() {
        let object = Isolated()
        _objcSend(object, "bump:", [5])
        XCTAssertEqual(object.hits, 5)
    }

    func testLoweringEntryPoints() {
        XCTAssertNil(_objcEnsure(()))
        XCTAssertEqual(_objcSelector("go:", ()), Selector("go:"))
        XCTAssertEqual(autoreleasepool { 7 }, 7)
    }
}
