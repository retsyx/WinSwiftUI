import ObjCLowering
import XCTest

// The Objective-C-exposed members of a class that is generic, or nested in a
// generic type. Swift on a Mac takes them in the class's body, not in an
// extension of it. The file's registration function has no type arguments to
// name such a class with, so its registrations name it `Self`, and the token
// in its body runs them for each concrete class (Sources/ObjectiveC/Lowering.swift).
final class GenericLoweringTests: XCTestCase {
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

    /// The text of the file's registration function, which the module's
    /// registrations call.
    private func fileFunction(_ module: LoweredModule, _ position: Int = 0) -> String {
        guard let name = module.sources[position].registrationFunction,
              let start = module.sources[position].text.range(of: "func \(name)() {\n") else { return "<none>" }
        return String(module.sources[position].text[start.lowerBound...])
    }

    private let word = "private let __objcTypeInformation: UInt64 = WSUObjectiveC._objcTypeInformation; "
    private let token = "private let __objcToken: WSUObjectiveC._ObjCToken? = WSUObjectiveC._objcEnsure("

    func testAClassNestedInAGenericTypeRegistersWhenAnInstanceIsMade() {
        let (text, module) = lowerOne("""
            private struct SegmentedChoice<Value: Hashable>: NSViewRepresentable {
                @Binding var selection: Value

                final class Coordinator: NSObject {
                    var choice: SegmentedChoice
                    init(_ choice: SegmentedChoice) { self.choice = choice }
                    @objc func choose(_ control: NSSegmentedControl) {}
                }

                func makeNSView(context: Context) -> NSSegmentedControl {
                    NSSegmentedControl(labels: [], trackingMode: .selectOne, target: context.coordinator,
                                       action: #selector(Coordinator.choose(_:)))
                }
            }
            """)
        XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
        // Inside its body the class's bare name is the class with the body's
        // own type arguments.
        XCTAssertTrue(text.contains("    final class Coordinator: NSObject { \(word)\(token)__objcLoweredModule, Coordinator.self, "
            + "Coordinator.__objcLowered_SegmentedChoice_Coordinator);\n        var choice: SegmentedChoice\n"), text)
        XCTAssertTrue(text.contains("""
            extension SegmentedChoice.Coordinator {
                fileprivate nonisolated static func __objcLowered_SegmentedChoice_Coordinator() {
                    WSUObjectiveC._objcRegisterMethod(Self.self, "choose:") { o, a in o.choose(a[0] as NSSegmentedControl) }
                }
            }

            """), text)
        XCTAssertTrue(text.contains(#"action: WSUObjectiveC._objcSelector("choose:", __objcLoweredModule))"#), text)
        // The file's function, which has no type arguments to give, calls nothing.
        XCTAssertEqual(fileFunction(module), "func \(module.sources[0].registrationFunction!)() {\n}\n")
        XCTAssertTrue(module.bootstrapSource.contains(module.sources[0].registrationFunction! + "()"))
        XCTAssertFalse(text.contains("@objc"))
    }

    func testAGenericClassAndItsSubclasses() {
        let (text, module) = lowerOne("""
            class Row<Item>: NSObject, NSWindowDelegate {
                @objc var title = ""
                @objc func pick(_ sender: Any?) {}
                func windowWillClose(_ notification: Notification) {}
                override func responds(to aSelector: Selector!) -> Bool { super.responds(to: aSelector) }
                override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
            }
            final class IntRow: Row<Int> {
                @objc func more() {}
                override func responds(to aSelector: Selector!) -> Bool { super.responds(to: aSelector) }
            }
            class Wide<Item, Other>: Row<Item> {
                @objc func wider() {}
            }
            """)
        XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
        XCTAssertTrue(text.contains("class Row<Item>: NSObject, NSWindowDelegate { \(word)\(token)__objcLoweredModule, Row.self, Row.__objcLowered_Row);\n"), text)
        XCTAssertTrue(text.contains("""
            extension Row {
                fileprivate nonisolated static func __objcLowered_Row() {
                    WSUObjectiveC._objcRegisterKnownClass(Self.self)
                    WSUObjectiveC._objcRegisterMethod(Self.self, "title") { o, a in o.title }
                    WSUObjectiveC._objcRegisterMethod(Self.self, "setTitle:") { o, a in o.title = a[0] }
                    WSUObjectiveC._objcRegisterMethod(Self.self, "pick:") { o, a in o.pick(a[0] as Any?) }
                    WSUObjectiveC._objcRegisterMethod(Self.self, "windowWillClose:") { o, a in o.windowWillClose(a[0] as Notification) }
                    WSUObjectiveC._objcRegisterMethod(Self.self, "respondsToSelector:") { o, a in o.responds(to: a[0] as Selector?) }
                    WSUObjectiveC._objcRegisterMethod(Self.self, "namesOfPromisedFilesDroppedAtDestination:") { o, a in o.namesOfPromisedFilesDropped(atDestination: a[0] as URL) }
                }
            }

            """), text)
        // NSObject's own methods: nothing to override in the generic class,
        // and its own to override in a class below it, whatever arguments
        // that class gives it.
        XCTAssertTrue(text.contains("             func responds(to aSelector: Selector!) -> Bool { WSUObjectiveC._ObjCRootObject(self).responds(to: aSelector) }\n"
            + "             func namesOfPromisedFilesDropped("), text)
        XCTAssertTrue(text.contains("    override func responds(to aSelector: Selector!) -> Bool { super.responds(to: aSelector) }\n}\nclass Wide"), text)
        // A class that is not generic itself is registered with the module,
        // under its name; one that is, when an instance is made.
        XCTAssertTrue(text.contains("final class IntRow: Row<Int> { \(token)__objcLoweredModule);\n"), text)
        XCTAssertTrue(text.contains("        WSUObjectiveC._objcRegisterMethod(IntRow.self, \"more\") { o, a in o.more() }\n"), text)
        XCTAssertTrue(text.contains("        WSUObjectiveC._objcRegisterKnownClass(IntRow.self)\n"), text)
        XCTAssertTrue(text.contains("class Wide<Item, Other>: Row<Item> { \(token)__objcLoweredModule, Wide.self, Wide.__objcLowered_Wide);\n"), text)
        XCTAssertTrue(text.contains("        WSUObjectiveC._objcRegisterMethod(Self.self, \"wider\") { o, a in o.wider() }\n"), text)
        XCTAssertEqual(fileFunction(module), "func \(module.sources[0].registrationFunction!)() {\n    IntRow.__objcLowered_IntRow()\n}\n")
    }

    func testASuperclassIsFoundWhateverArgumentsItIsGiven() {
        let (text, module) = lowerOne("""
            class Row<Item>: NSObject {
                override func responds(to aSelector: Selector!) -> Bool { true }
            }
            final class Callbacks: Row<(Int) -> Void> {
                override func responds(to aSelector: Selector!) -> Bool { super.responds(to: aSelector) }
            }
            final class Tables: Row<[String: Array<Int>]> {
                override func responds(to aSelector: Selector!) -> Bool { super.responds(to: aSelector) }
            }
            """)
        XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
        XCTAssertTrue(text.contains("             func responds(to aSelector: Selector!) -> Bool { true }\n"), text)
        for declaration in ["final class Callbacks: Row<(Int) -> Void>", "final class Tables: Row<[String: Array<Int>]>"] {
            XCTAssertTrue(text.contains("\(declaration) { \(token)__objcLoweredModule);\n"
                + "    override func responds(to aSelector: Selector!) -> Bool { super.responds(to: aSelector) }\n"), text)
        }
    }

    func testAGenericClassInsideAnotherTypeAndAClassInsideIt() {
        let (text, module) = lowerOne("""
            enum Space {
                final class Mid<T>: NSObject {
                    @objc func mid() {}
                    final class Leaf: NSObject {
                        @objc func leaf() {}
                    }
                }
            }
            """)
        XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
        XCTAssertTrue(text.contains("final class Mid<T>: NSObject { \(word)\(token)__objcLoweredModule, Mid.self, Mid.__objcLowered_Space_Mid);\n"), text)
        XCTAssertTrue(text.contains("final class Leaf: NSObject { \(word)\(token)__objcLoweredModule, Leaf.self, Leaf.__objcLowered_Space_Mid_Leaf);\n"), text)
        XCTAssertTrue(text.contains("extension Space.Mid {\n    fileprivate nonisolated static func __objcLowered_Space_Mid() {\n"
            + "        WSUObjectiveC._objcRegisterMethod(Self.self, \"mid\")"), text)
        XCTAssertTrue(text.contains("extension Space.Mid.Leaf {\n    fileprivate nonisolated static func __objcLowered_Space_Mid_Leaf() {\n"
            + "        WSUObjectiveC._objcRegisterMethod(Self.self, \"leaf\")"), text)
    }

    func testAClassInAnExtensionOfAGenericTypeOfAnotherFile() {
        let module = lower([
            "A.swift": "struct Outer<T> {}\nstruct Plain {}\n",
            "B.swift": """
                extension Outer {
                    final class Inner: NSObject { @objc func go() {} }
                }
                extension Plain {
                    final class Inner: NSObject { @objc func go() {} }
                }
                """,
        ])
        XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
        let text = module.sources[1].text
        XCTAssertTrue(text.contains("final class Inner: NSObject { \(word)\(token)__objcLoweredModule, Inner.self, Inner.__objcLowered_Outer_Inner);       func go() {} }\n"), text)
        XCTAssertTrue(text.contains("        WSUObjectiveC._objcRegisterMethod(Self.self, \"go\") { o, a in o.go() }\n"), text)
        XCTAssertTrue(text.contains("final class Inner: NSObject { \(word)\(token)__objcLoweredModule);"), text)
        XCTAssertTrue(text.contains("        WSUObjectiveC._objcRegisterMethod(Plain.Inner.self, \"go\") { o, a in o.go() }\n"), text)
        XCTAssertEqual(fileFunction(module, 1),
                       "func \(module.sources[1].registrationFunction!)() {\n    Plain.Inner.__objcLowered_Plain_Inner()\n}\n")
    }

    func testMembersInConditionalBranches() {
        let (text, module) = lowerOne("""
            struct Picker<Value> {
                final class Coordinator: NSObject {
                    #if os(macOS)
                    @objc func mac(_ sender: Any?) {}
                    #else
                    @objc func other(_ sender: Any?) {}
                    #endif
                }
            }
            """)
        XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
        XCTAssertEqual(text.components(separatedBy: "__objcToken").count, 2, text)
        XCTAssertTrue(text.contains("#if (os(macOS))\n        WSUObjectiveC._objcRegisterMethod(Self.self, \"mac:\")"), text)
        XCTAssertTrue(text.contains("#if (!(os(macOS)))\n        WSUObjectiveC._objcRegisterMethod(Self.self, \"other:\")"), text)
    }

    func testAClassThatIsGenericInOneBranchOnly() {
        // Both declarations' registrations are in the one method, which the
        // file's function cannot call for the generic one: each body calls it.
        let (text, module) = lowerOne("""
            #if os(macOS)
            struct Picker { final class Coordinator: NSObject { @objc func plain() {} } }
            #else
            struct Picker<Value> { final class Coordinator: NSObject { @objc func generic() {} } }
            #endif
            """)
        XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
        let call = "{ \(word)\(token)__objcLoweredModule, Coordinator.self, Coordinator.__objcLowered_Picker_Coordinator);"
        XCTAssertEqual(text.components(separatedBy: call).count, 3, text)
        XCTAssertTrue(text.contains("#if (os(macOS))\n        WSUObjectiveC._objcRegisterMethod(Picker.Coordinator.self, \"plain\")"), text)
        XCTAssertTrue(text.contains("#if (!(os(macOS)))\n        WSUObjectiveC._objcRegisterMethod(Self.self, \"generic\")"), text)
        XCTAssertEqual(fileFunction(module), "func \(module.sources[0].registrationFunction!)() {\n}\n")
    }

    func testAnUnlabelledSelectorNamingAGenericTypeWithItsArguments() {
        let (text, module) = lowerOne("""
            final class Other: NSObject { @objc func pick() {} }
            class Row<Item>: NSObject { @objc func pick(_ sender: Any?) {} }
            struct Choice<Value> { final class Coordinator: NSObject { @objc func choose(_ sender: Any?) {} } }
            final class User {
                func f() {
                    _ = #selector(Row<Int>.pick)
                    _ = #selector(Choice<Int>.Coordinator.choose)
                }
            }
            """)
        XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
        XCTAssertTrue(text.contains(#"_ = WSUObjectiveC._objcSelector("pick:", __objcLoweredModule)"#), text)
        XCTAssertTrue(text.contains(#"_ = WSUObjectiveC._objcSelector("choose:", __objcLoweredModule)"#), text)
    }

    func testAClassThisFileRegistersNothingForHasNoToken() {
        // A requirement implemented in an extension of a generic class is
        // left out, as one that cannot be registered is: the class is not
        // claimed whole, and the method is still called.
        let (text, module) = lowerOne("""
            final class Panel<T>: NSObject, NSWindowDelegate {}
            extension Panel { func windowWillClose(_ notification: Notification) {} }
            @objcMembers final class Hidden<T>: NSObject { private func secret() {} }
            """)
        XCTAssertTrue(module.diagnostics.isEmpty, "\(module.diagnostics)")
        XCTAssertFalse(text.contains("__objcToken"), text)
        XCTAssertFalse(text.contains("_objcRegister"), text)
        XCTAssertNil(module.sources[0].registrationFunction)
    }

    func testWhatAGenericTypeCannotExposeIsAnError() {
        let cases: [(source: [String: String], message: String)] = [
            (["F.swift": "final class G<T>: NSObject { @objc static func make() {} }"], "class member"),
            (["F.swift": "struct S<T> { final class C: NSObject { @objc static var shared: Int { 0 } } }"], "class member"),
            (["F.swift": "@objcMembers final class G<T>: NSObject { func go() {}\n class func make() {} }"], "class member"),
            (["F.swift": "class G<T>: NSObject {}\nextension G { @objc func go() {} }"], "extension of a generic class"),
            (["A.swift": "struct S<T> { final class C: NSObject {} }", "B.swift": "extension S.C { @objc func go() {} }"],
             "extension of a generic class"),
            (["F.swift": "class G<T>: NSObject {}\nextension G<Int> { @objc func go() {} }"], "constrained extension"),
            (["F.swift": "actor A<T> { @objc func go() {} }"], "not a class"),
        ]
        for (source, message) in cases {
            let module = lower(source)
            XCTAssertEqual(module.diagnostics.count, 1, "expected one error for: \(source)\n\(module.diagnostics)")
            XCTAssertTrue(module.diagnostics.first?.message.contains(message) == true, "\(source)\n\(module.diagnostics)")
        }
    }
}
