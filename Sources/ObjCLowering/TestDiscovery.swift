import SwiftSyntax

// XCTest discovery for a test module.
//
// On macOS XCTest finds a module's tests through the Objective-C runtime: every
// class that descends from `XCTestCase`, and in it every instance method whose
// name starts with "test", that takes no arguments and returns nothing. There
// is no such runtime on Windows. SwiftPM stands in with a generated list that
// names each method as an unapplied reference in one array literal per class;
// that literal does not type-check for a class that mixes main-actor and
// non-isolated test methods, which is ordinary Mac code.
//
// So the lowering tool lists the tests itself, as it lists `@objc` members for
// the selector registry: beside each test class it generates the list of that
// class's tests, each entry a closure of one stated type, and the module gets
// one function that returns every test case. A generated entry point passes
// that to `XCTMain`.

/// A class that may turn out to be a test case, and where it was declared.
struct TestClassInfo {
    var name: String
    var superclassName: String?
    /// Index of the file that declares the class.
    var file: Int
    /// Conditions of the `#if` clauses around the declaration.
    var conditions: [String]
    var isMainActor: Bool
    var isGeneric: Bool
    var isLocal: Bool
    var line: Int
    var column: Int
}

struct TestMethodInfo {
    var name: String
    var isAsync: Bool
    var isThrowing: Bool
    /// Whether the method runs on the main actor, by its own attribute or by
    /// the attribute of the class body or extension that declares it. Nil
    /// when neither says, so that the class hierarchy decides.
    var isMainActor: Bool?
    var conditions: [String]
}

struct TestIndex {
    var classes: [String: TestClassInfo] = [:]
    var methods: [String: [TestMethodInfo]] = [:]

    /// Spellings of the root class of every test case.
    static let rootNames: Set<String> = ["XCTestCase", "XCTest.XCTestCase"]

    private func lookup(_ name: String) -> TestClassInfo? {
        classes[name] ?? classes[name.split(separator: ".").last.map(String.init) ?? name]
    }

    /// The module's classes from `name` up to, and not including, the first
    /// class the module does not declare, with that class's name.
    private func chain(from name: String) -> (classes: [TestClassInfo], root: String?) {
        var result: [TestClassInfo] = []
        var seen: Set<String> = []
        var current: String? = name
        while let next = current, let info = lookup(next), seen.insert(info.name).inserted {
            result.append(info)
            current = info.superclassName
        }
        return (result, current)
    }

    func isTestCase(_ name: String) -> Bool {
        chain(from: name).root.map(TestIndex.rootNames.contains) ?? false
    }

    /// The tests of a class: its own and those it inherits from the module's
    /// classes, by name. A subclass's method stands for the one it overrides.
    func tests(of name: String) -> [(method: TestMethodInfo, isMainActor: Bool)] {
        let ancestry = chain(from: name).classes
        var byName: [String: (TestMethodInfo, Bool)] = [:]
        for (depth, info) in ancestry.enumerated() {
            // A class is on the main actor if it or a class above it says so.
            let classIsolated = ancestry[depth...].contains(where: \.isMainActor)
            for method in methods[info.name] ?? [] where byName[method.name] == nil {
                byName[method.name] = (method, method.isMainActor ?? classIsolated)
            }
        }
        return byName.keys.sorted().map { byName[$0]! }
    }
}

/// Collects the classes and the methods that look like tests.
final class TestIndexVisitor: SyntaxVisitor {
    var index = TestIndex()
    private var context = ContextStack()
    private var conditions: [String] = []
    private var isolation: [Bool?] = []
    /// How many enclosing extensions are `private` or `fileprivate`; their
    /// members are not exposed to Objective-C.
    private var hiddenExtensions = 0
    private let file: Int
    private let converter: SourceLocationConverter

    init(file: Int, displayPath: String, tree: SourceFileSyntax) {
        self.file = file
        converter = SourceLocationConverter(fileName: displayPath, tree: tree)
        super.init(viewMode: .sourceAccurate)
    }

    private static func mainActor(_ attributes: AttributeListSyntax) -> Bool {
        Exposure.has("MainActor", in: attributes)
    }

    override func visit(_ node: ClassDeclSyntax) -> SyntaxVisitorContinueKind {
        let isLocal = context.frames.contains(where: \.isLocalScope)
        let isGeneric = node.genericParameterClause != nil || context.enclosingTypeIsGeneric
        context.push(.init(typeName: node.name.text, isClass: true, isGeneric: node.genericParameterClause != nil))
        isolation.append(Self.mainActor(node.attributes) ? true : nil)
        if let name = context.qualifiedTypeName {
            let location = converter.location(for: node.positionAfterSkippingLeadingTrivia)
            index.classes[name] = TestClassInfo(
                name: name, superclassName: node.inheritanceClause?.inheritedTypes.first?.type.trimmedDescription,
                file: file, conditions: conditions, isMainActor: Self.mainActor(node.attributes),
                isGeneric: isGeneric, isLocal: isLocal, line: location.line, column: location.column)
        }
        return .visitChildren
    }
    override func visitPost(_ node: ClassDeclSyntax) { context.pop(); isolation.removeLast() }

    override func visit(_ node: ExtensionDeclSyntax) -> SyntaxVisitorContinueKind {
        context.push(.init(typeName: node.extendedType.trimmedDescription,
                           isConstrainedExtension: node.genericWhereClause != nil))
        isolation.append(Self.mainActor(node.attributes) ? true : nil)
        if Self.isHidden(node) { hiddenExtensions += 1 }
        return .visitChildren
    }
    override func visitPost(_ node: ExtensionDeclSyntax) {
        context.pop()
        isolation.removeLast()
        if Self.isHidden(node) { hiddenExtensions -= 1 }
    }

    private static func isHidden(_ node: ExtensionDeclSyntax) -> Bool {
        node.modifiers.contains { $0.name.text == "private" || $0.name.text == "fileprivate" }
    }

    // Other types only nest classes; their own methods are never tests.
    override func visit(_ node: StructDeclSyntax) -> SyntaxVisitorContinueKind {
        context.push(.init(typeName: node.name.text, isGeneric: node.genericParameterClause != nil))
        isolation.append(nil)
        return .visitChildren
    }
    override func visitPost(_ node: StructDeclSyntax) { context.pop(); isolation.removeLast() }

    override func visit(_ node: EnumDeclSyntax) -> SyntaxVisitorContinueKind {
        context.push(.init(typeName: node.name.text, isGeneric: node.genericParameterClause != nil))
        isolation.append(nil)
        return .visitChildren
    }
    override func visitPost(_ node: EnumDeclSyntax) { context.pop(); isolation.removeLast() }

    override func visit(_ node: ActorDeclSyntax) -> SyntaxVisitorContinueKind {
        context.push(.init(typeName: node.name.text, isGeneric: node.genericParameterClause != nil))
        isolation.append(nil)
        return .visitChildren
    }
    override func visitPost(_ node: ActorDeclSyntax) { context.pop(); isolation.removeLast() }

    override func visit(_ node: ProtocolDeclSyntax) -> SyntaxVisitorContinueKind { .skipChildren }

    override func visit(_ node: IfConfigClauseSyntax) -> SyntaxVisitorContinueKind {
        var parts: [String] = []
        if let clauses = node.parent?.as(IfConfigClauseListSyntax.self) {
            for clause in clauses {
                if clause.id == node.id { break }
                if let condition = clause.condition { parts.append("!(\(condition.trimmedDescription))") }
            }
        }
        if let condition = node.condition { parts.append(condition.trimmedDescription) }
        conditions.append(parts.isEmpty ? "true" : parts.joined(separator: " && "))
        return .visitChildren
    }
    override func visitPost(_ node: IfConfigClauseSyntax) { conditions.removeLast() }

    override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
        if let type = context.qualifiedTypeName, context.frames.last?.typeName != nil,
           context.frames.last?.isConstrainedExtension != true, hiddenExtensions == 0, isTestMethod(node) {
            let modifiers = Set(node.modifiers.map(\.name.text))
            var isMainActor = isolation.last ?? nil
            if Self.mainActor(node.attributes) { isMainActor = true }
            if modifiers.contains("nonisolated") { isMainActor = false }
            index.methods[type, default: []].append(TestMethodInfo(
                name: node.name.text,
                isAsync: node.signature.effectSpecifiers?.asyncSpecifier != nil,
                isThrowing: node.signature.effectSpecifiers?.throwsClause != nil,
                isMainActor: isMainActor, conditions: conditions))
        }
        context.push(.init(isLocalScope: true))
        return .visitChildren
    }
    override func visitPost(_ node: FunctionDeclSyntax) { context.pop() }

    override func visit(_ node: InitializerDeclSyntax) -> SyntaxVisitorContinueKind {
        context.push(.init(isLocalScope: true)); return .visitChildren
    }
    override func visitPost(_ node: InitializerDeclSyntax) { context.pop() }

    override func visit(_ node: ClosureExprSyntax) -> SyntaxVisitorContinueKind {
        context.push(.init(isLocalScope: true)); return .visitChildren
    }
    override func visitPost(_ node: ClosureExprSyntax) { context.pop() }

    override func visit(_ node: AccessorDeclSyntax) -> SyntaxVisitorContinueKind {
        context.push(.init(isLocalScope: true)); return .visitChildren
    }
    override func visitPost(_ node: AccessorDeclSyntax) { context.pop() }

    /// What the Objective-C runtime would offer XCTest as a test: an instance
    /// method that Swift exposes to Objective-C, named "test…", with no
    /// parameters and no result.
    private func isTestMethod(_ node: FunctionDeclSyntax) -> Bool {
        guard node.name.text.hasPrefix("test"), node.signature.parameterClause.parameters.isEmpty,
              node.genericParameterClause == nil else { return false }
        if let result = node.signature.returnClause?.type.trimmedDescription, result != "Void", result != "()" {
            return false
        }
        for modifier in node.modifiers {
            let name = modifier.name.text
            if name == "static" || name == "class" { return false }
            // A private method is not exposed to Objective-C; `private(set)` does not apply to methods.
            if name == "private" || name == "fileprivate" { return false }
        }
        return true
    }
}

enum TestDiscovery {
    static let registryFunction = "__xctestAllCases"

    private static func wrapped(_ text: String, in conditions: [String], indent: String) -> String {
        guard !conditions.isEmpty else { return text }
        let condition = conditions.map { "(\($0))" }.joined(separator: " && ")
        return "\(indent)#if \(condition)\n\(text)\(indent)#endif\n"
    }

    /// The code appended to one lowered file: the tests of each test case the
    /// file declares, and a function returning those test cases.
    static func registration(forFile file: Int, functionName: String, index: TestIndex,
                             diagnostics: inout [LoweringDiagnostic], displayPath: String) -> String? {
        let declared = index.classes.values
            .filter { $0.file == file && !$0.isGeneric && index.isTestCase($0.name) }
            .sorted { $0.name < $1.name }
        var supported: [TestClassInfo] = []
        for info in declared {
            if info.isLocal {
                diagnostics.append(LoweringDiagnostic(
                    path: displayPath, line: info.line, column: info.column,
                    message: "a test case declared inside a function cannot be listed for XCTest yet"))
            } else {
                supported.append(info)
            }
        }
        guard !supported.isEmpty else { return nil }

        var text = "#sourceLocation()\n// Generated by objc-lower: the tests the Objective-C runtime would find. Do not edit.\n"
        for info in supported {
            let listType = "[(String, (\(info.name)) -> () throws -> Void)]"
            var body = "extension \(info.name) {\n"
            body += "    fileprivate nonisolated static func __xctestMethods() -> \(listType) {\n"
            body += "        var tests: \(listType) = []\n"
            for (method, isMainActor) in index.tests(of: info.name) {
                let call = (method.isThrowing ? "try " : "") + (method.isAsync ? "await " : "") + "test.\(method.name)()"
                let closure: String
                if method.isAsync {
                    closure = "asyncTest({ (test: \(info.name)) in { \(call) } })"
                } else if isMainActor {
                    // XCTest calls a test on the main thread, which is where a
                    // main-actor method may run without a hop.
                    closure = "{ (test: \(info.name)) in { \(method.isThrowing ? "try " : "")MainActor.assumeIsolated { \(call) } } }"
                } else {
                    closure = "{ (test: \(info.name)) in { \(call) } }"
                }
                // A method's conditions repeat those around its class, which already wrap all of this.
                let own = method.conditions.starts(with: info.conditions)
                    ? Array(method.conditions.dropFirst(info.conditions.count)) : method.conditions
                body += wrapped("        tests.append((\"\(method.name)\", \(closure)))\n", in: own, indent: "        ")
            }
            body += "        return tests\n    }\n}\n"
            text += wrapped(body, in: info.conditions, indent: "")
        }
        text += "func \(functionName)() -> [XCTestCaseEntry] {\n    var cases: [XCTestCaseEntry] = []\n"
        for info in supported {
            text += wrapped("    cases.append(testCase(\(info.name).__xctestMethods()))\n", in: info.conditions, indent: "    ")
        }
        text += "    return cases\n}\n"
        return text
    }

    /// The module's file that gathers every file's test cases.
    static func registrySource(functions: [String]) -> String {
        var text = """
            // Generated by objc-lower. Do not edit.
            import XCTest

            /// Every test case of this module, as the Objective-C runtime would find them.
            public func \(registryFunction)() -> [XCTestCaseEntry] {
                var cases: [XCTestCaseEntry] = []

            """
        for function in functions { text += "    cases += \(function)()\n" }
        text += "    return cases.sorted { String(describing: $0.testCaseClass) < String(describing: $1.testCaseClass) }\n}\n"
        return text
    }

    /// The test product's entry point: a file outside the test module.
    static func entryPointSource(module: String) -> String {
        """
        // Generated by objc-lower. Do not edit.
        import XCTest
        import \(module)

        XCTMain(\(registryFunction)())

        """
    }
}
