import ObjCLowering
import XCTest

final class LoweringTests: XCTestCase {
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

    // MARK: Selector names

    func testSelectorWithLabels() {
        let (text, module) = lowerOne("""
            final class C {
                func setUp() { let s = #selector(clicked(_:)); _ = s }
            }
            """)
        XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
        XCTAssertTrue(text.contains(#"WSUObjectiveC._objcSelector("clicked:", __objcLoweredModule)"#), text)
        XCTAssertFalse(text.contains("#selector"))
    }

    func testSelectorForms() {
        let (text, module) = lowerOne("""
            final class C {
                func f() {
                    _ = #selector(NSResponder.insertNewline(_:))
                    _ = #selector(Coordinator.colorChanged(_:))
                    _ = #selector(presentation.windowChanged(_:))
                    _ = #selector(tableView(_:didSelectRowAt:))
                    _ = #selector(move(to:))
                    _ = #selector(select(item:))
                    _ = #selector(keyDown(with:))
                    _ = #selector(scrollTo(point:))
                    _ = #selector(getter: Model.title)
                    _ = #selector(setter: Model.title)
                    _ = #selector(paste)
                }
            }
            """)
        XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
        for name in ["insertNewline:", "colorChanged:", "windowChanged:", "tableView:didSelectRowAt:",
                     "\"moveTo:\"", "selectWithItem:", "keyDownWith:", "scrollToPoint:",
                     "\"title\"", "setTitle:", "\"paste:\""] {
            XCTAssertTrue(text.contains(name), "missing \(name) in\n\(text)")
        }
    }

    func testUnlabelledSelectorUsesTheDeclaration() {
        let (text, module) = lowerOne("""
            final class C {
                @objc private func ownerClosed() {}
                @objc private func menuView(_ sender: Any?) {}
                func f() {
                    _ = #selector(ownerClosed)
                    _ = #selector(menuView)
                }
            }
            """)
        XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
        XCTAssertTrue(text.contains(#"_objcSelector("ownerClosed", "#), text)
        XCTAssertTrue(text.contains(#"_objcSelector("menuView:", "#), text)
    }

    func testUnlabelledSelectorFoundInAnotherFile() {
        let module = lower([
            "A.swift": "final class A { func f() { _ = #selector(B.refresh) } }",
            "B.swift": "final class B { @objc func refresh(_ sender: Any?) {} }",
        ])
        XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
        XCTAssertTrue(module.sources[0].text.contains(#"_objcSelector("refresh:", "#))
    }

    func testAmbiguousUnlabelledSelectorIsAnError() {
        let (_, module) = lowerOne("""
            final class C {
                @objc func go() {}
                @objc func go(_ sender: Any?) {}
                func f() { _ = #selector(go) }
            }
            """)
        XCTAssertEqual(module.diagnostics.count, 1)
        XCTAssertTrue(module.diagnostics[0].message.contains("ambiguous"))
        XCTAssertEqual(module.diagnostics[0].line, 4)
    }

    func testASubclassAndItsSuperclassRegisterThroughMethodsOfTheirOwn() {
        let (text, module) = lowerOne("""
            class Panel: NSObject {
                @objc func closed() {}
                final class Inner: NSObject { @objc func tapped() {} }
            }
            final class LibraryPanel: Panel {
                @objc func revealed() {}
            }
            """)
        XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
        XCTAssertTrue(text.contains("fileprivate nonisolated static func __objcLowered_Panel()"), text)
        XCTAssertTrue(text.contains("fileprivate nonisolated static func __objcLowered_LibraryPanel()"), text)
        XCTAssertTrue(text.contains("fileprivate nonisolated static func __objcLowered_Panel_Inner()"), text)
        XCTAssertTrue(text.contains("    LibraryPanel.__objcLowered_LibraryPanel()\n"), text)
        XCTAssertTrue(text.contains("    Panel.Inner.__objcLowered_Panel_Inner()\n"), text)
    }

    func testUnknownUnlabelledSelectorIsAnError() {
        // Named by itself, or through an object: nothing says whose it is.
        for selector in ["mystery", "object.mystery", "self.mystery"] {
            let (_, module) = lowerOne("final class C { func f() { _ = #selector(\(selector)) } }")
            XCTAssertEqual(module.diagnostics.count, 1, selector)
        }
    }

    func testAnUnlabelledSelectorOfAnotherModulesTypeIsLeftForTheCompilerToCheck() {
        let (text, module) = lowerOne("""
            final class Mine: NSView { @objc func refresh(_ sender: Any?) {} }
            final class C {
                func f() {
                    _ = #selector(NSTextInputContext.discardMarkedText)
                    _ = #selector(NSTextInputContext.handleEvent(_:))
                    _ = #selector(getter: NSPasteboard.general)
                    _ = #selector(NSResponder.insertNewline)
                    _ = #selector(Mine.refresh)
                    _ = #selector(Mine.displayIfNeeded)
                    _ = #selector(AppKit.NSHostingView<Text>.layout)
                }
            }
            """)
        XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
        // Its name is its selector only if it takes no arguments: the
        // method unapplied is of the type `_objcSelector` takes only then.
        XCTAssertTrue(text.contains(#"_ = WSUObjectiveC._objcSelector("discardMarkedText", __objcLoweredModule, NSTextInputContext.discardMarkedText)\#n"#), text)
        XCTAssertTrue(text.contains(#"_ = WSUObjectiveC._objcSelector("displayIfNeeded", __objcLoweredModule, Mine.displayIfNeeded)\#n"#), text)
        XCTAssertTrue(text.contains(#"_ = WSUObjectiveC._objcSelector("layout", __objcLoweredModule, AppKit.NSHostingView<Text>.layout)\#n"#), text)
        // Labels that are written, a property, an action every responder
        // has, and a method the module declares need no such check.
        XCTAssertTrue(text.contains(#"_ = WSUObjectiveC._objcSelector("handleEvent:", __objcLoweredModule)\#n"#), text)
        XCTAssertTrue(text.contains(#"_ = WSUObjectiveC._objcSelector("general", __objcLoweredModule)\#n"#), text)
        XCTAssertTrue(text.contains(#"_ = WSUObjectiveC._objcSelector("insertNewline:", __objcLoweredModule)\#n"#), text)
        XCTAssertTrue(text.contains(#"_ = WSUObjectiveC._objcSelector("refresh:", __objcLoweredModule)\#n"#), text)
    }

    func testTheBlockConventionGoes() {
        let source = """
            let commit: @convention(block) (AnyObject) -> Void = { _ in }
            typealias Query = @convention(c) (AnyObject) -> Bool
            func take(_ body: @escaping @convention(block) @Sendable (Int) -> Void, _ other: @convention( block ) () -> Void) {}
            let blocks: [@convention(block) () -> Void] = [], thin: @convention(swift) () -> Void = {}

            """
        let (text, module) = lowerOne(source)
        XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
        // In place, so that nothing after it on the line moves. A block is a
        // closure here, escaping or not as its type was; the other
        // conventions and the attributes beside it stay.
        func blank(_ count: Int) -> String { String(repeating: " ", count: count) }
        XCTAssertEqual(text, "import WSUObjectiveC\n#sourceLocation(file: \"/src/File.swift\", line: 1)\n" + """
            let commit: \(blank(18)) (AnyObject) -> Void = { _ in }
            typealias Query = @convention(c) (AnyObject) -> Bool
            func take(_ body: @escaping \(blank(18)) @Sendable (Int) -> Void, _ other: \(blank(20)) () -> Void) {}
            let blocks: [\(blank(18)) () -> Void] = [], thin: @convention(swift) () -> Void = {}

            """)
    }

    // MARK: Registration

    func testMethodRegistration() {
        let (text, module) = lowerOne("""
            private final class Session: NSObject {
                @objc private func clicked(_ sender: NSButton) {}
                @objc func plain() {}
                @objc func resize(to size: CGSize, animated flag: Bool) -> Bool { true }
                @objc(customName:) func renamed(_ value: Int) {}
                @objc static func make() -> Session { Session() }
                func notExposed() {}
            }
            """)
        XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
        XCTAssertTrue(text.contains(#"_objcRegisterMethod(Session.self, "clicked:") { o, a in o.clicked(a[0] as NSButton) }"#), text)
        XCTAssertTrue(text.contains(#"_objcRegisterMethod(Session.self, "plain") { o, a in o.plain() }"#), text)
        XCTAssertTrue(text.contains(#""resizeTo:animated:") { o, a in o.resize(to: a[0] as CGSize, animated: a[1] as Bool) }"#), text)
        XCTAssertTrue(text.contains(#""customName:") { o, a in o.renamed(a[0] as Int) }"#), text)
        XCTAssertTrue(text.contains(#"_objcRegisterClassMethod(Session.self, "make") { c, a in c.make() }"#), text)
        XCTAssertFalse(text.contains("notExposed()\") "))
        XCTAssertTrue(text.contains("extension Session {"))
        XCTAssertTrue(text.contains("fileprivate nonisolated static func __objcLowered_Session()"))
        XCTAssertNotNil(module.sources[0].registrationFunction)
        XCTAssertTrue(module.bootstrapSource.contains(module.sources[0].registrationFunction! + "()"))
        XCTAssertTrue(module.bootstrapSource.contains("let __objcLoweredModule: Void"))
        XCTAssertTrue(module.bootstrapSource.contains("enum __ObjCLoweredModule: WSUObjectiveC._ObjCLoweredModule {"))
        XCTAssertTrue(module.bootstrapSource.hasSuffix("}\n"))
    }

    func testAttributesAreBlankedInPlace() {
        let source = """
            final class C {
                @objc private func a() {}
                @IBAction func b(_ sender: Any?) {}
                @objc(Named) class Inner {}
            }
            """
        let (text, _) = lowerOne(source)
        // The original text follows the two header lines, with the same line count.
        let body = text.components(separatedBy: "\n").dropFirst(2)
        XCTAssertEqual(Array(body.prefix(5))[1], "          private func a() {}")
        XCTAssertFalse(text.contains("@objc"))
        XCTAssertFalse(text.contains("@IBAction"))
        XCTAssertTrue(text.hasPrefix("import WSUObjectiveC\n#sourceLocation(file: \"/src/File.swift\", line: 1)\n"))
    }

    func testTokenIsInjectedIntoClassesWithExposedMembers() {
        let module = lower([
            "A.swift": "final class A {\n    var x = 0\n}\nfinal class Untouched {}\n",
            "B.swift": "extension A { @objc func go() {} }",
        ])
        XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
        let a = module.sources[0].text
        XCTAssertTrue(a.contains("final class A { private let __objcToken: WSUObjectiveC._ObjCToken? = WSUObjectiveC._objcEnsure(__objcLoweredModule);\n    var x = 0"), a)
        XCTAssertTrue(a.contains("final class Untouched {}"))
        XCTAssertNil(module.sources[0].registrationFunction)
        XCTAssertNotNil(module.sources[1].registrationFunction)
    }

    func testNestedTypeIsExtendedByQualifiedName() {
        let (text, module) = lowerOne("""
            struct Well {
                final class Coordinator: NSObject {
                    @objc func colorChanged(_ sender: NSColorWell) {}
                }
            }
            """)
        XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
        XCTAssertTrue(text.contains("extension Well.Coordinator {"), text)
        XCTAssertTrue(text.contains("_objcRegisterMethod(Well.Coordinator.self, \"colorChanged:\")"), text)
    }

    func testProperties() {
        let (text, module) = lowerOne("""
            final class M {
                @objc dynamic var title = ""
                @objc let id = 1
                @objc var computed: Int { 3 }
                @objc private(set) var guarded = 0
            }
            """)
        XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
        XCTAssertTrue(text.contains(#""title") { o, a in o.title }"#), text)
        XCTAssertTrue(text.contains(#""setTitle:") { o, a in o.title = a[0] }"#), text)
        XCTAssertTrue(text.contains(#""id") { o, a in o.id }"#), text)
        XCTAssertFalse(text.contains("setId:"))
        XCTAssertFalse(text.contains("setComputed:"))
        XCTAssertFalse(text.contains("setGuarded:"))
    }

    func testConditionalMembersAreRegisteredUnderTheSameCondition() {
        let (text, module) = lowerOne("""
            final class C {
                #if os(macOS)
                @objc func mac() {}
                #else
                @objc func other() {}
                #endif
            }
            """)
        XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
        XCTAssertTrue(text.contains("#if (os(macOS))\n        WSUObjectiveC._objcRegisterMethod(C.self, \"mac\")"), text)
        XCTAssertTrue(text.contains("#if (!(os(macOS)))\n        WSUObjectiveC._objcRegisterMethod(C.self, \"other\")"), text)
    }

    // MARK: Overrides of NSObject category methods

    func testOverrideOfAnObjectCategoryMethodLosesOverrideAndIsRegistered() {
        let source = """
            @MainActor
            private final class Info: NSObject, NSDraggingInfo {
                func slideDraggedImage(to screenPoint: NSPoint) {}
                nonisolated override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
                override func isEqual(_ object: Any?) -> Bool { false }
            }
            """
        let (text, module) = lowerOne(source)
        XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
        // `override` is blanked in place, so the columns after it do not move.
        XCTAssertTrue(text.contains("    nonisolated          func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }"), text)
        // An override of a real member of NSObject is left alone.
        XCTAssertTrue(text.contains("    override func isEqual(_ object: Any?) -> Bool { false }"), text)
        XCTAssertTrue(text.contains(#"_objcRegisterMethod(Info.self, "namesOfPromisedFilesDroppedAtDestination:") { o, a in o.namesOfPromisedFilesDropped(atDestination: a[0] as URL) }"#), text)
        XCTAssertTrue(text.contains("private final class Info: NSObject, NSDraggingInfo { private let __objcTypeInformation: UInt64 = WSUObjectiveC._objcTypeInformation; private let __objcToken:"), text)
        XCTAssertFalse(text.contains("\"isEqual:\""), text)
    }

    func testCategoryOverrideIsFoundThroughTheModulesOwnSuperclasses() {
        let module = lower([
            "A.swift": """
                final class Leaf: Middle {
                    override func draggingSourceOperationMask(forLocal flag: Bool) -> NSDragOperation { .copy }
                }
                """,
            "B.swift": "class Middle: Base {}\nclass Base: Foundation.NSObject {}\n",
        ])
        XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
        let leaf = module.sources[0].text
        XCTAssertTrue(leaf.contains("             func draggingSourceOperationMask(forLocal flag: Bool)"), leaf)
        XCTAssertTrue(leaf.contains(#""draggingSourceOperationMaskForLocal:") { o, a in o.draggingSourceOperationMask(forLocal: a[0] as Bool) }"#), leaf)
    }

    func testCategoryOverrideUnderAnotherFrameworkClassIsLeftToTheCompiler() {
        // The shim's own class may declare the member, in which case
        // `override` is right; if it does not, the compiler says so.
        for source in [
            "final class V: NSView { override func namesOfPromisedFilesDropped(atDestination d: URL) -> [String]? { nil } }",
            "class Mid: NSView {}\nfinal class V: Mid { override func ignoreModifierKeysWhileDragging() -> Bool { true } }",
            "extension NSObject { func helper() {} }\nfinal class V: NSView { override func ignoreModifierKeysWhileDragging() -> Bool { true } }",
        ] {
            let (text, module) = lowerOne(source)
            XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
            XCTAssertTrue(text.contains("{ override func "), text)
            XCTAssertNil(module.sources[0].registrationFunction, text)
        }
    }

    func testMethodWithACategoryNameButNoOverrideIsLeftAlone() {
        let source = "final class Info: NSObject {\n    func namesOfPromisedFilesDropped(atDestination d: URL) -> [String]? { nil }\n}\n"
        let (text, module) = lowerOne(source)
        XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
        XCTAssertTrue(text.hasSuffix("    func namesOfPromisedFilesDropped(atDestination d: URL) -> [String]? { nil }\n}\n"), text)
        XCTAssertNil(module.sources[0].registrationFunction)
    }

    // MARK: Core Foundation's type word

    func testClassesThatDeriveFromNSObjectBeginWithTheTypeWord() {
        let (text, module) = lowerOne("""
            final class Origin: NSObject {
                let run: Run
            }
            class Base: Foundation.NSObject, Sendable { }
            final class Derived: Base {}
            final class Plain {}
            final class Saved: NSObject, Codable {}
            final class Kept: NSObject {}
            extension Kept: Encodable {}
            final class Keyed: NSObject, Codable { enum CodingKeys: CodingKey { case x } }
            protocol Stored: Named, Codable {}
            protocol Named {}
            typealias Coded = Swift.Codable & Sendable
            final class Refined: NSObject, Stored {}
            final class Both: NSObject, Codable & Sendable {}
            final class Aliased: NSObject, Coded {}
            final class Titled: NSObject, Named {}
            protocol Asked: NSObject {}
            extension Origin: CustomReflectable {}
            func make() {
                final class Local: NSObject { var x = 0 }
            }
            """)
        XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
        let word = "private let __objcTypeInformation: UInt64 = WSUObjectiveC._objcTypeInformation;"
        XCTAssertEqual(text, "import WSUObjectiveC\n#sourceLocation(file: \"/src/File.swift\", line: 1)\n" + """
            final class Origin: NSObject { \(word)
                let run: Run
            }
            class Base: Foundation.NSObject, Sendable { \(word) }
            final class Derived: Base {}
            final class Plain {}
            final class Saved: NSObject, Codable {}
            final class Kept: NSObject {}
            extension Kept: Encodable {}
            final class Keyed: NSObject, Codable { \(word) enum CodingKeys: CodingKey { case x } }
            protocol Stored: Named, Codable {}
            protocol Named {}
            typealias Coded = Swift.Codable & Sendable
            final class Refined: NSObject, Stored {}
            final class Both: NSObject, Codable & Sendable {}
            final class Aliased: NSObject, Coded {}
            final class Titled: NSObject, Named { \(word)}
            protocol Asked: NSObject {}
            extension Origin: CustomReflectable {}
            func make() {
                final class Local: NSObject { \(word) var x = 0 }
            }
            """)
    }

    /// A class of the module's own that is named `NSObject` is not the root.
    func testAModulesOwnNSObjectGetsNoTypeWord() {
        let source = "class NSObject {}\nfinal class Mine: NSObject {}\n"
        XCTAssertFalse(lowerOne(source).text.contains("__objcTypeInformation"))
    }

    // MARK: XCTest discovery

    private func lowerTests(_ files: [String: String]) -> LoweredModule {
        var options = LoweringOptions()
        options.listsTests = true
        let inputs = files.keys.sorted().map {
            SourceInput(relativePath: $0, displayPath: "/src/\($0)", text: files[$0]!)
        }
        return lowerModule(inputs, options: options)
    }

    func testTestsAreListedWithOneClosureTypeWhateverTheirIsolation() {
        let module = lowerTests(["ATests.swift": """
            import XCTest
            final class ATests: XCTestCase {
                func testPlain() {}
                func testThrowing() throws {}
                @MainActor func testOnMain() {}
                @MainActor func testOnMainThrowing() throws {}
                func testAsync() async throws {}
                @MainActor func testAsyncOnMain() async {}
                private func testPython() throws -> String { "" }
                func testWithArgument(_ value: Int) {}
                static func testStatic() {}
                func helper() {}
                func testReturning() -> Int { 1 }
            }
            """])
        XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
        let text = module.sources[0].text
        XCTAssertTrue(text.contains("fileprivate nonisolated static func __xctestMethods() -> [(String, (ATests) -> () throws -> Void)] {"), text)
        XCTAssertTrue(text.contains(#"tests.append(("testPlain", { (test: ATests) in { test.testPlain() } }))"#), text)
        XCTAssertTrue(text.contains(#"tests.append(("testThrowing", { (test: ATests) in { try test.testThrowing() } }))"#), text)
        XCTAssertTrue(text.contains(#"tests.append(("testOnMain", { (test: ATests) in { MainActor.assumeIsolated { test.testOnMain() } } }))"#), text)
        XCTAssertTrue(text.contains(#"("testOnMainThrowing", { (test: ATests) in { try MainActor.assumeIsolated { try test.testOnMainThrowing() } } })"#), text)
        XCTAssertTrue(text.contains(#"tests.append(("testAsync", asyncTest({ (test: ATests) in { try await test.testAsync() } })))"#), text)
        XCTAssertTrue(text.contains(#"tests.append(("testAsyncOnMain", asyncTest({ (test: ATests) in { await test.testAsyncOnMain() } })))"#), text)
        for name in ["testPython", "testWithArgument", "testStatic", "helper", "testReturning"] {
            XCTAssertFalse(text.contains("(\"\(name)\""), "\(name) is not a test")
        }
        XCTAssertTrue(text.contains("cases.append(testCase(ATests.__xctestMethods()))"), text)
        XCTAssertEqual(module.testCount, 6)
        XCTAssertEqual(module.testCaseCount, 1)
        // The original text is untouched and comes first.
        XCTAssertTrue(text.hasPrefix("import WSUObjectiveC\n#sourceLocation(file: \"/src/ATests.swift\", line: 1)\nimport XCTest\nfinal class ATests: XCTestCase {\n"), text)
        // The module's file calls every file's function.
        let registry = module.testRegistrySource ?? ""
        XCTAssertTrue(registry.contains("public func __xctestAllCases() -> [XCTestCaseEntry] {"), registry)
        XCTAssertTrue(registry.contains("cases += __xctestCases_ATests_"), registry)
        XCTAssertTrue(LoweredModule.testEntryPointSource(module: "AppTests").contains("import AppTests\n\nXCTMain(__xctestAllCases())"))
    }

    func testClassLevelIsolationInheritanceAndExtensionsAreFollowed() {
        let module = lowerTests([
            "Base.swift": """
                @MainActor class Base: XCTestCase {
                    func testShared() {}
                    nonisolated func testFree() {}
                }
                class Unrelated { func testNothing() {} }
                struct Value { func testNothing() {} }
                """,
            "Leaf.swift": """
                final class Leaf: Base {
                    func testOwn() throws {}
                    override func testShared() {}
                }
                """,
            "More.swift": "extension Leaf { func testInExtension() {} }\nprivate extension Leaf { func testHidden() {} }\n",
        ])
        XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
        let base = module.sources[0].text, leaf = module.sources[1].text
        XCTAssertTrue(base.contains(#"("testShared", { (test: Base) in { MainActor.assumeIsolated { test.testShared() } } })"#), base)
        XCTAssertTrue(base.contains(#"("testFree", { (test: Base) in { test.testFree() } })"#), base)
        XCTAssertFalse(base.contains("testNothing\""), base)
        // The subclass runs what it inherits, on its own instances, and is
        // on the main actor because its superclass is.
        XCTAssertTrue(leaf.contains(#"("testFree", { (test: Leaf) in { test.testFree() } })"#), leaf)
        XCTAssertTrue(leaf.contains(#"("testOwn", { (test: Leaf) in { try MainActor.assumeIsolated { try test.testOwn() } } })"#), leaf)
        XCTAssertTrue(leaf.contains(#"("testShared", { (test: Leaf) in { MainActor.assumeIsolated { test.testShared() } } })"#), leaf)
        XCTAssertTrue(leaf.contains(#"("testInExtension", { (test: Leaf) in { MainActor.assumeIsolated { test.testInExtension() } } })"#), leaf)
        XCTAssertFalse(leaf.contains("testHidden"), leaf)
        // The file with only an extension declares no test case.
        XCTAssertFalse(module.sources[2].text.contains("__xctest"))
        XCTAssertEqual(module.testCaseCount, 2)
        XCTAssertEqual(module.testCount, 2 + 4)
    }

    func testConditionalTestsKeepTheirConditions() {
        let module = lowerTests(["C.swift": """
            #if os(macOS)
            final class MacOnly: XCTestCase { func testMac() {} }
            #endif
            final class Both: XCTestCase {
                func testAlways() {}
                #if DEBUG
                func testDebug() {}
                #else
                func testRelease() {}
                #endif
            }
            """])
        XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
        let text = module.sources[0].text
        XCTAssertTrue(text.contains("#if (os(macOS))\nextension MacOnly {"), text)
        XCTAssertTrue(text.contains("    #if (os(macOS))\n    cases.append(testCase(MacOnly.__xctestMethods()))\n    #endif\n"), text)
        XCTAssertTrue(text.contains("        #if (DEBUG)\n        tests.append((\"testDebug\""), text)
        XCTAssertTrue(text.contains("        #if (!(DEBUG))\n        tests.append((\"testRelease\""), text)
        XCTAssertTrue(text.contains("        tests.append((\"testAlways\", { (test: Both) in { test.testAlways() } }))\n        #if"), text)
    }

    func testFileWithBothKindsOfRegistrationLeavesTheOriginalLineNumberingOnce() {
        let both = lowerTests(["B.swift": """
            final class BTests: XCTestCase { func testA() {} }
            private final class Info: NSObject {
                override func namesOfPromisedFilesDropped(atDestination d: URL) -> [String]? { nil }
            }
            """]).sources[0].text
        XCTAssertEqual(both.components(separatedBy: "#sourceLocation()").count - 1, 1, both)
        XCTAssertTrue(both.contains("__objcLowered_Info()"), both)
        XCTAssertTrue(both.contains("__xctestMethods()"), both)
        let testsOnly = lowerTests(["T.swift": "final class TTests: XCTestCase { func testA() {} }"]).sources[0].text
        XCTAssertEqual(testsOnly.components(separatedBy: "#sourceLocation()").count - 1, 1, testsOnly)
        XCTAssertTrue(testsOnly.contains("func testA() {} }\n#sourceLocation()\n// Generated by objc-lower"), testsOnly)
    }

    func testModuleWithoutListingIsUnchangedAndLocalTestCasesAreErrors() {
        let source = "final class ATests: XCTestCase { func testA() {} }\n"
        XCTAssertNil(lower(["A.swift": source]).testRegistrySource)
        XCTAssertFalse(lower(["A.swift": source]).sources[0].text.contains("__xctest"))

        let local = lowerTests(["L.swift": "func make() { final class Hidden: XCTestCase { func testA() {} } }\n"])
        XCTAssertEqual(local.diagnostics.count, 1)
        XCTAssertEqual(local.diagnostics.first?.line, 1)
        // A generic class cannot be a test case on macOS either.
        let generic = lowerTests(["G.swift": "class Generic<T>: XCTestCase { func testA() {} }\n"])
        XCTAssertTrue(generic.diagnostics.isEmpty)
        XCTAssertEqual(generic.testCount, 0)
    }

    func testKeyPath() {
        let (text, module) = lowerOne("let a = #keyPath(Person.address.city); let b = #keyPath(name)")
        XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
        XCTAssertTrue(text.contains(#"let a = "address.city"; let b = "name""#), text)
    }

    // MARK: Unsupported forms fail loudly

    func testUnsupportedFormsAreErrors() {
        for source in [
            "final class C { @objc func load() async {} }",
            "final class C { @objc func load() throws {} }",
            "final class G<T> { @objc static func make() {} }",
            "func outer() { final class Local { @objc func go() {} } }",
            "@objc protocol P { @objc optional func maybe() }",
            "final class C { @NSManaged var name: String }",
        ] {
            let (_, module) = lowerOne(source)
            XCTAssertEqual(module.diagnostics.count, 1, "expected one error for: \(source)\n\(module.diagnostics)")
        }
    }

    func testDelegateAdaptorGetsAFactory() {
        let (text, module) = lowerOne("""
            struct A: App {
                @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
                @NSApplicationDelegateAdaptor var other: Other.Delegate
                @NSApplicationDelegateAdaptor(Kept.self, _make: { Kept() }) var kept
            }
            """)
        XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
        XCTAssertTrue(text.contains("@NSApplicationDelegateAdaptor(AppDelegate.self, _make: { AppDelegate() }) private var delegate"), text)
        XCTAssertTrue(text.contains("@NSApplicationDelegateAdaptor(Other.Delegate.self, _make: { Other.Delegate() }) var other: Other.Delegate"), text)
        XCTAssertTrue(text.contains("@NSApplicationDelegateAdaptor(Kept.self, _make: { Kept() }) var kept"), text)
    }

    func testEntriesGetTheirKeys() {
        let (text, module) = lowerOne("""
            extension EnvironmentValues {
                @Entry fileprivate(set) var looksOff = false
                @Entry public var act: @Sendable () -> Void = {
                    print("none")
                }
                @Entry var note: String?
            }
            private extension SwiftUI.FocusedValues {
                @Entry var chosen: Binding<Int>?
            }
            """)
        XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
        func property(_ name: String) -> String {
            "{ get { self[__Key_\(name).self] } set { self[__Key_\(name).self] = newValue } }"
        }
        XCTAssertEqual(Array(text.components(separatedBy: "\n").dropFirst(2)), [
            "extension EnvironmentValues {",
            "           fileprivate(set) var looksOff: __Key_looksOff.Value \(property("looksOff")); struct __Key_looksOff: EnvironmentKey { static let defaultValue = false }",
            "           public var act: @Sendable () -> Void \(property("act")); public struct __Key_act: EnvironmentKey { public static var defaultValue: @Sendable () -> Void  { {",
            #"        print("none")"#,
            "    } } }",
            "           var note: String? \(property("note")); struct __Key_note: EnvironmentKey { static var defaultValue: String? { nil } }",
            "}",
            "private extension SwiftUI.FocusedValues {",
            "           var chosen: Binding<Int>? \(property("chosen")); struct __Key_chosen: FocusedValueKey { typealias Value = Binding<Int> }",
            "}",
        ])
    }

    func testEntriesThatCannotBeLoweredAreReported() {
        let (_, module) = lowerOne("""
            extension ContainerValues { @Entry var a = 1 }
            extension EnvironmentValues { @Entry var b: Int }
            extension FocusedValues { @Entry var c: Int = 1 }
            @Entry var d = 1
            """)
        XCTAssertEqual(module.diagnostics.map(\.line), [1, 2, 3, 4], "\(module.diagnostics)")
    }

    func testEmptyAttributedStringsGetTheirArgument() {
        let source = """
            let a = NSAttributedString()
            let b = NSMutableAttributedString(); let c = NSMutableAttributedString.init()
            let d = NSAttributedString(string: "x"), e = NSMutableAttributedString(attributedString: d)
            let f = Foundation.NSAttributedString(), g = MyAttributedString(), h: NSAttributedString = .init()
            """
        let (text, module) = lowerOne(source)
        XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
        let lines = text.components(separatedBy: "\n").dropFirst(2)
        XCTAssertEqual(Array(lines), [
            #"let a = NSAttributedString(string: "")"#,
            #"let b = NSMutableAttributedString(string: ""); let c = NSMutableAttributedString.init(string: "")"#,
            #"let d = NSAttributedString(string: "x"), e = NSMutableAttributedString(attributedString: d)"#,
            "let f = Foundation.NSAttributedString(), g = MyAttributedString(), h: NSAttributedString = .init()",
        ])
    }

    func testASubclassOfUserDefaultsDerivesFromTheShimsClass() {
        let source = """
            private final class MemoryDefaults: UserDefaults {
                init() { super.init(suiteName: nil)! }
                override func set(_ value: Any?, forKey key: String) {}
            }
            class Logged: Foundation.UserDefaults, Loggable {}
            final class Leaf: Logged {}
            struct Preferences { let defaults: UserDefaults = MemoryDefaults() }
            extension UserDefaults { func flag() -> Bool { bool(forKey: "flag") } }

            """
        let (text, module) = lowerOne(source)
        XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
        // Where it is the superclass, and nowhere else.
        XCTAssertEqual(text, "import WSUObjectiveC\n#sourceLocation(file: \"/src/File.swift\", line: 1)\n" + """
            private final class MemoryDefaults: _WSUUserDefaults {
                init() { super.init(suiteName: nil)! }
                override func set(_ value: Any?, forKey key: String) {}
            }
            class Logged: _WSUUserDefaults, Loggable {}
            final class Leaf: Logged {}
            struct Preferences { let defaults: UserDefaults = MemoryDefaults() }
            extension UserDefaults { func flag() -> Bool { bool(forKey: "flag") } }

            """)

        // A class of that name in the module is the module's.
        let own = "class UserDefaults {}\nfinal class Mine: UserDefaults {}\nlet made = UserDefaults()\n"
        XCTAssertTrue(lowerOne(own).text.hasSuffix(own))
    }

    func testUserDefaultsWithoutArgumentsIsTheInitializerThatIsPinned() {
        let source = """
            let a = UserDefaults(), b = UserDefaults.init(), c = Foundation.UserDefaults()
            let d = UserDefaults().bool(forKey: "flag")
            let e = UserDefaults(suiteName: "group"), f: UserDefaults = .init(), g = UserDefaults.standard

            """
        let (text, module) = lowerOne(source)
        XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
        XCTAssertEqual(text, "import WSUObjectiveC\n#sourceLocation(file: \"/src/File.swift\", line: 1)\n" + """
            let a = UserDefaults(suiteName: nil)!, b = UserDefaults.init(suiteName: nil)!, c = Foundation.UserDefaults(suiteName: nil)!
            let d = UserDefaults(suiteName: nil)!.bool(forKey: "flag")
            let e = UserDefaults(suiteName: "group"), f: UserDefaults = .init(), g = UserDefaults.standard

            """)
    }

    func testAnImportOfAFrameworksSubmoduleImportsTheModule() {
        let source = """
            import IOKit.pwr_mgt
            @preconcurrency import os.log // logs
            @testable import IOKit.hid.keys; import IOKit
            import struct IOKit.IOReturn
            import WinSDK.WinSock2
            import Foundation.NSObject
            import os

            """
        var options = LoweringOptions()
        options.frameworks = ["IOKit", "os", "AppKit"]
        let module = lowerModule([SourceInput(relativePath: "File.swift", displayPath: "/src/File.swift", text: source)],
                                 options: options)
        XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
        // A shim is one Swift module: the rest of the path goes, in place.
        // A declaration that is imported, and a module that is not one of
        // the layer's, are as they were.
        XCTAssertEqual(module.sources[0].text, "import WSUObjectiveC\n#sourceLocation(file: \"/src/File.swift\", line: 1)\n" + """
            import IOKit\(String(repeating: " ", count: 8))
            @preconcurrency import os\(String(repeating: " ", count: 4)) // logs
            @testable import IOKit\(String(repeating: " ", count: 9)); import IOKit
            import struct IOKit.IOReturn
            import WinSDK.WinSock2
            import Foundation.NSObject
            import os

            """)

        // Told of no frameworks, the tool changes no import.
        XCTAssertTrue(lowerOne(source).text.hasSuffix(source))
    }

    func testFileWithNothingToLowerIsOtherwiseUnchanged() {
        let source = "struct Plain {\n    var x = 1\n}\n"
        let (text, module) = lowerOne(source)
        XCTAssertTrue(module.diagnostics.isEmpty)
        XCTAssertEqual(text, "import WSUObjectiveC\n#sourceLocation(file: \"/src/File.swift\", line: 1)\n" + source)
        XCTAssertNil(module.sources[0].registrationFunction)
    }
}
