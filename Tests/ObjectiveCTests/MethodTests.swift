import WSUObjectiveC
import XCTest

// The Objective-C runtime's functions that find a method, answered from the
// registrations (Sources/ObjectiveC/Methods.swift), and the selector of a
// method named without labels that the compiler checks takes no arguments.

private class Document {
    func save() {}
    func rename(_ name: String) {}
    class func untitled() -> String { "Untitled" }
    func unregistered() {}
}

private final class Drawing: Document {
    func export() {}
}

/// A class with no registrations of its own.
private final class Empty {}

/// Registers its class methods when one is first looked for.
private final class Late: _ObjCResolvesClassMethods {
    nonisolated(unsafe) static var resolved = 0
    static func shared() -> String { "shared" }

    static func _objcResolveClassMethod(_ selector: Selector) -> Bool {
        resolved += 1
        _objcRegisterClassMethod(Late.self, "shared") { c, _ in c.shared() }
        return true
    }
}

@MainActor
private final class Panel {
    func center() {}
    func move(to place: Int) {}
    nonisolated func identify() -> Int { 1 }
}

final class MethodTests: XCTestCase {
    override class func setUp() {
        _objcRegisterMethod(Document.self, "save") { o, _ in o.save() }
        _objcRegisterMethod(Document.self, "rename:") { o, a in o.rename(a[0]) }
        _objcRegisterClassMethod(Document.self, "untitled") { c, _ in c.untitled() }
        _objcRegisterMethod(Drawing.self, "export") { o, _ in o.export() }
    }

    func testAnInstanceMethodIsTheOneItsNearestClassRegistered() throws {
        let save = try XCTUnwrap(class_getInstanceMethod(Document.self, "save"))
        // The same method each time, and for a subclass that inherits it.
        XCTAssertEqual(class_getInstanceMethod(Document.self, "save"), save)
        XCTAssertEqual(class_getInstanceMethod(Drawing.self, "save"), save)
        let rename = try XCTUnwrap(class_getInstanceMethod(Document.self, "rename:"))
        let export = try XCTUnwrap(class_getInstanceMethod(Drawing.self, "export"))
        XCTAssertEqual(Set([save, rename, export]).count, 3)

        // Nil for a method no class of the line has registered: one its
        // subclass has, a Swift method nothing registered, a class method,
        // and for no class at all.
        XCTAssertNil(class_getInstanceMethod(Document.self, "export"))
        XCTAssertNil(class_getInstanceMethod(Document.self, "unregistered"))
        XCTAssertNil(class_getInstanceMethod(Document.self, "untitled"))
        XCTAssertNil(class_getInstanceMethod(Empty.self, "save"))
        XCTAssertNil(class_getInstanceMethod(nil, "save"))
    }

    func testAClassMethodIsFoundAndResolvedLikeOneThatIsSent() throws {
        let untitled = try XCTUnwrap(class_getClassMethod(Document.self, "untitled"))
        XCTAssertEqual(class_getClassMethod(Drawing.self, "untitled"), untitled)
        XCTAssertNotEqual(class_getInstanceMethod(Document.self, "save"), untitled)
        XCTAssertNil(class_getClassMethod(Document.self, "save"))
        XCTAssertNil(class_getClassMethod(Empty.self, "untitled"))
        XCTAssertNil(class_getClassMethod(nil, "untitled"))

        // A class that registers its class methods when one is looked for.
        XCTAssertEqual(Late.resolved, 0)
        let shared = try XCTUnwrap(class_getClassMethod(Late.self, "shared"))
        XCTAssertEqual(Late.resolved, 1)
        XCTAssertEqual(class_getClassMethod(Late.self, "shared"), shared)
        XCTAssertEqual(Late.resolved, 1)
        XCTAssertEqual(_objcSendClass(Late.self, "shared").value as? String, "shared")
    }

    func testTheSelectorOfAMethodWithoutArgumentsNamedWithoutLabels() {
        // What `objc-lower` writes for `#selector(Panel.center)`, a method
        // of a type its module does not declare. The method unapplied is of
        // the type the function takes only if it has no arguments:
        // `Panel.move` does not compile here. Isolated to the main actor or
        // to none, and from either.
        XCTAssertEqual(_objcSelector("center", (), Panel.center), Selector("center"))
        XCTAssertEqual(_objcSelector("identify", (), Panel.identify), Selector("identify"))
        XCTAssertEqual(_objcSelector("save", (), Document.save), Selector("save"))
        XCTAssertEqual(_objcSelector("export", (), Drawing.export), Selector("export"))
        XCTAssertEqual(_objcSelector("save", (), Drawing.save), Selector("save"))
    }

    @MainActor
    func testTheSameFromTheMainActor() {
        XCTAssertEqual(_objcSelector("center", (), Panel.center), Selector("center"))
        XCTAssertEqual(_objcSelector("unregistered", (), Document.unregistered), Selector("unregistered"))
    }
}
