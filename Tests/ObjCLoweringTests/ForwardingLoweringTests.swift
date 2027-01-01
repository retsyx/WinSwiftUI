import Foundation
@testable import ObjCLowering
import XCTest

/// How the tool lowers what message forwarding and optional protocol
/// requirements are written with (DESIGN.md section 6.7).
final class ForwardingLoweringTests: XCTestCase {
    private func lower(_ files: [String: String]) -> LoweredModule {
        let inputs = files.keys.sorted().map {
            SourceInput(relativePath: $0, displayPath: "/src/\($0)", text: files[$0]!)
        }
        return lowerModule(inputs)
    }

    private func lowerOne(_ text: String) -> (text: String, module: LoweredModule) {
        let module = lower(["File.swift": text])
        return (module.sources[0].text, module)
    }

    // MARK: The framework protocols

    /// The table the tool works from is the one the shim's sources declare.
    /// When they change, this prints the file to put in its place.
    func testFrameworkProtocolTableMatchesTheShimsSources() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources")
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(atPath: root.path))
        var sources: [String] = []
        for case let entry as String in enumerator where entry.hasSuffix(".swift") {
            sources.append(try String(contentsOf: root.appendingPathComponent(entry), encoding: .utf8))
        }
        XCTAssertGreaterThan(sources.count, 100)
        let table = FrameworkProtocols.extract(from: sources)
        XCTAssertEqual(table["NSTextFieldDelegate"], table["NSControlTextEditingDelegate"], "a refinement has its parent's requirements")
        XCTAssertTrue(table["NSWindowDelegate"]?.contains("windowWillResize(_:to:)") == true)
        XCTAssertTrue(table["NSFilePresenter"]?.contains("presentedItemDidChange()") == true)
        XCTAssertNil(table["DropDelegate"], "SwiftUI's protocols are Swift's")
        guard table != FrameworkProtocols.requirements else { return }
        let changed = Set(table.keys).union(FrameworkProtocols.requirements.keys)
            .filter { table[$0] != FrameworkProtocols.requirements[$0] }.sorted()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ObjCLoweringTests-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("FrameworkProtocolTable.swift")
        try FrameworkProtocols.tableSource(table).write(to: file, atomically: true, encoding: .utf8)
        XCTFail("Sources/ObjCLowering/FrameworkProtocolTable.swift is out of date for \(changed); the current text is in \(file.path)")
    }

    func testSwiftNamesAndTheirSelectors() {
        let name = SwiftName("windowWillResize(_:to:)")
        XCTAssertEqual(name.base, "windowWillResize")
        XCTAssertEqual(name.labels, [nil, "to"])
        XCTAssertEqual(name.fullName, "windowWillResize(_:to:)")
        XCTAssertEqual(name.selector, "windowWillResize:to:")
        XCTAssertEqual(SwiftName("presentedItemDidChange()").selector, "presentedItemDidChange")
        XCTAssertEqual(SwiftName("presentedItemDidMove(to:)").selector, "presentedItemDidMoveTo:")
    }

    // MARK: responds(to:) and forwardingTarget(for:)

    func testOverridesOfTheForwardingMethodsBecomeRegisteredMethods() {
        let (text, module) = lowerOne("""
            @MainActor
            final class Wrapper: NSObject, NSWindowDelegate {
                weak var original: NSWindowDelegate?
                override func responds(to aSelector: Selector!) -> Bool {
                    super.responds(to: aSelector) || original?.responds(to: aSelector) == true
                }
                override func forwardingTarget(for aSelector: Selector!) -> Any? {
                    original?.responds(to: aSelector) == true ? original : super.forwardingTarget(for: aSelector)
                }
                override func isEqual(_ object: Any?) -> Bool { super.isEqual(object) }
            }
            """)
        XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
        // `override` is blanked in place.
        XCTAssertTrue(text.contains("             func responds(to aSelector: Selector!) -> Bool {"), text)
        XCTAssertTrue(text.contains("             func forwardingTarget(for aSelector: Selector!) -> Any? {"), text)
        XCTAssertTrue(text.contains("override func isEqual(_ object: Any?) -> Bool { super.isEqual(object) }"), text)
        // `super` stands for NSObject's methods, which Windows Foundation lacks.
        XCTAssertTrue(text.contains("WSUObjectiveC._ObjCRootObject(self).responds(to: aSelector) || original?.responds(to: aSelector) == true"), text)
        XCTAssertTrue(text.contains(": WSUObjectiveC._ObjCRootObject(self).forwardingTarget(for: aSelector)"), text)
        XCTAssertTrue(text.contains(#"_objcRegisterMethod(Wrapper.self, "respondsToSelector:") { o, a in o.responds(to: a[0] as Selector?) }"#), text)
        XCTAssertTrue(text.contains(#"_objcRegisterMethod(Wrapper.self, "forwardingTargetForSelector:") { o, a in o.forwardingTarget(for: a[0] as Selector?) }"#), text)
        XCTAssertTrue(text.contains("final class Wrapper: NSObject, NSWindowDelegate { private let __objcTypeInformation: UInt64 = WSUObjectiveC._objcTypeInformation; private let __objcToken:"), text)
    }

    func testAnOverrideBelowTheModulesOwnDeclarationKeepsOverride() {
        let module = lower([
            "A.swift": """
                class Base: NSView {
                    override func responds(to aSelector: Selector!) -> Bool { super.responds(to: aSelector) }
                }
                """,
            "B.swift": """
                final class Leaf: Base {
                    override func responds(to aSelector: Selector!) -> Bool { super.responds(to: aSelector) }
                }
                """,
        ])
        XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
        let base = module.sources[0].text
        XCTAssertTrue(base.contains("             func responds(to aSelector: Selector!) -> Bool { WSUObjectiveC._ObjCRootObject(self).responds(to: aSelector) }"), base)
        let leaf = module.sources[1].text
        XCTAssertTrue(leaf.contains("override func responds(to aSelector: Selector!) -> Bool { super.responds(to: aSelector) }"), leaf)
        XCTAssertTrue(leaf.contains(#"_objcRegisterMethod(Leaf.self, "respondsToSelector:")"#), leaf)
    }

    func testSuperInAClassThatDoesNotOverrideStillReachesNSObjects() {
        let (text, module) = lowerOne("""
            final class Probe: NSObject {
                func check(_ s: Selector) -> Bool { super.responds(to: s) }
            }
            """)
        XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
        XCTAssertTrue(text.contains("{ WSUObjectiveC._ObjCRootObject(self).responds(to: s) }"), text)
    }

    // MARK: Methods that implement framework requirements

    func testMethodsImplementingFrameworkRequirementsAreRegistered() {
        let module = lower([
            "A.swift": """
                private final class Recording: NSObject, NSWindowDelegate {
                    var resizes = 0
                    func windowShouldClose(_ sender: NSWindow) -> Bool { true }
                    func windowDidResize(_ notification: Notification) { resizes += 1 }
                    func windowDidResize(_ notification: Notification, extra: Int) {}
                    func unrelated(_ notification: Notification) {}
                }
                final class NotADelegate: NSObject {
                    func windowDidResize(_ notification: Notification) {}
                }
                """,
            "B.swift": """
                final class Later: NSObject {}
                extension Later: NSTextFieldDelegate {
                    func controlTextDidChange(_ obj: Notification) {}
                }
                """,
        ])
        XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
        let a = module.sources[0].text
        XCTAssertTrue(a.contains(#"_objcRegisterMethod(Recording.self, "windowShouldClose:") { o, a in o.windowShouldClose(a[0] as NSWindow) }"#), a)
        XCTAssertTrue(a.contains(#"_objcRegisterMethod(Recording.self, "windowDidResize:") { o, a in o.windowDidResize(a[0] as Notification) }"#), a)
        XCTAssertFalse(a.contains("windowDidResize:extra:"), a)
        XCTAssertFalse(a.contains("o.unrelated"), a)
        XCTAssertFalse(a.contains("NotADelegate.self"), a)
        XCTAssertTrue(a.contains("private final class Recording: NSObject, NSWindowDelegate { private let __objcTypeInformation: UInt64 = WSUObjectiveC._objcTypeInformation; private let __objcToken:"), a)
        XCTAssertTrue(a.contains("WSUObjectiveC._objcRegisterKnownClass(Recording.self)"), a)
        let b = module.sources[1].text
        XCTAssertTrue(b.contains(#"_objcRegisterMethod(Later.self, "controlTextDidChange:")"#), b)
        // The conformance is declared in another file from the class.
        XCTAssertTrue(a.contains("WSUObjectiveC._objcRegisterKnownClass(Later.self)") || b.contains("_objcRegisterKnownClass(Later.self)"),
                      a + b)
    }

    func testAMethodThatCannotBeRegisteredLeavesTheClassUnclaimedAndIsNotAnError() {
        for source in [
            "final class D: NSObject, NSApplicationDelegate { func applicationDidFinishLaunching(_ n: Notification) async {} }",
            "final class G<T>: NSObject, NSWindowDelegate {}\nextension G { func windowDidResize(_ n: Notification) {} }",
            "func make() { final class L: NSObject, NSWindowDelegate { func windowDidResize(_ n: Notification) {} } }",
        ] {
            let (text, module) = lowerOne(source)
            XCTAssertTrue(module.diagnostics.isEmpty, "\(source)\n\(module.diagnostics)")
            XCTAssertFalse(text.contains("_objcRegisterKnownClass"), text)
            XCTAssertFalse(text.contains("windowDidResize:"), text)
        }
    }

    func testAClassBelowAFrameworkClassIsNotClaimedWhole() {
        let (text, module) = lowerOne("""
            final class Controller: NSViewController, NSTextFieldDelegate {
                func controlTextDidChange(_ obj: Notification) {}
            }
            """)
        XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
        XCTAssertTrue(text.contains(#"_objcRegisterMethod(Controller.self, "controlTextDidChange:")"#), text)
        XCTAssertFalse(text.contains("_objcRegisterKnownClass"), text)
    }

    // MARK: Calls of optional requirements

    func testOptionalRequirementCalls() {
        let (text, module) = lowerOne("""
            final class Wrapper: NSObject, NSWindowDelegate {
                weak var original: NSWindowDelegate?
                func windowShouldClose(_ window: NSWindow) -> Bool {
                    original?.windowShouldClose?(window) ?? true
                }
                func size(_ window: NSWindow, _ d: NSWindowDelegate) -> NSSize {
                    d.windowWillResize?(window, to: .zero) ?? .zero
                }
                func chain(_ w: NSWindow) -> Int? {
                    w.delegate?.windowWillReturnUndoManager?(w)?.levelsOfUndo
                }
            }
            """)
        XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
        XCTAssertTrue(text.contains(#"WSUObjectiveC._objcOptional(original, "windowShouldClose:")?.windowShouldClose(window) ?? true"#), text)
        XCTAssertTrue(text.contains(#"WSUObjectiveC._objcOptional(d, "windowWillResize:to:")?.windowWillResize(window, to: .zero) ?? .zero"#), text)
        XCTAssertTrue(text.contains(#"WSUObjectiveC._objcOptional(w.delegate, "windowWillReturnUndoManager:")?.windowWillReturnUndoManager(w)?.levelsOfUndo"#), text)
    }

    func testNestedOptionalRequirementCalls() {
        let (text, module) = lowerOne("let r = a.windowWillReturnUndoManager?(w)?.delegateOf.windowShouldClose?(w)\n")
        XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
        XCTAssertTrue(text.contains(#"let r = WSUObjectiveC._objcOptional(WSUObjectiveC._objcOptional(a, "windowWillReturnUndoManager:")?.windowWillReturnUndoManager(w)?.delegateOf, "windowShouldClose:")?.windowShouldClose(w)"#), text)
    }

    func testCallsOfOptionalClosuresAreLeftAlone() {
        let source = """
            final class Model {
                var windowDidResize: ((Notification) -> Void)?
                var onChange: ((Int) -> Void)?
                func fire(_ n: Notification) {
                    self.windowDidResize?(n)
                    self.onChange?(1)
                    other.windowDidResize?(n)
                    handler?(n)
                    d.windowShouldClose?(w, extra: 1)
                }
            }
            """
        let (text, module) = lowerOne(source)
        XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
        XCTAssertTrue(text.hasSuffix(source), text)
    }

    func testTrailingClosureCallsMatchTheRequirementsLabels() {
        let (text, module) = lowerOne("""
            func save(_ p: NSFilePresenter) {
                p.savePresentedItemChanges? { error in _ = error }
                p.relinquishPresentedItem?(toReader: { reacquirer in reacquirer?() })
            }
            """)
        XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
        XCTAssertTrue(text.contains(#"WSUObjectiveC._objcOptional(p, "savePresentedItemChangesWithCompletionHandler:")?.savePresentedItemChanges { error in _ = error }"#), text)
        XCTAssertTrue(text.contains(#"WSUObjectiveC._objcOptional(p, "relinquishPresentedItemToReader:")?.relinquishPresentedItem(toReader:"#), text)
    }
}
