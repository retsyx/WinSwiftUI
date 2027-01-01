import SwiftParser
import SwiftSyntax

// The requirements that Apple declares `optional` in the shim's protocols
// that are Objective-C protocols on Apple's platforms: those that refine
// `NSObjectProtocol`. Here each such requirement has a default
// implementation in an extension of its protocol, which is how the table
// finds them. On a Mac an app calls one as `x.requirement?(...)`, and a
// method with which a class implements one is visible to the Objective-C
// runtime: the tool lowers such calls and registers such methods
// (DESIGN.md section 6.7).
//
// The table is FrameworkProtocolTable.swift, generated from the shim's
// sources by `FrameworkProtocols.extract`. A test in ObjCLoweringTests checks
// that it matches them and prints the file to use when it does not.

enum FrameworkProtocols {
    /// The full Swift names of each protocol's optional method requirements,
    /// such as `windowWillResize(_:to:)`, including those of the protocols it
    /// refines.
    static var requirements: [String: [String]] { frameworkProtocolRequirements }

    /// The full names of every protocol's requirements, by base name.
    static let requirementsByBase: [String: Set<String>] = {
        var result: [String: Set<String>] = [:]
        for names in frameworkProtocolRequirements.values {
            for name in names { result[SwiftName(name).base, default: []].insert(name) }
        }
        return result
    }()

    /// The table that `sources`, the text of the shim's Swift files,
    /// declares: every protocol refining `NSObjectProtocol`, directly or
    /// through another, with the method requirements of it and of the
    /// protocols it refines that an unconstrained extension of the
    /// requirement's protocol implements.
    static func extract(from sources: [String]) -> [String: [String]] {
        var declared: [String: (inherited: [String], methods: [String])] = [:]
        var implemented: [String: Set<String>] = [:]
        for text in sources where mayDeclareProtocol(text) {
            let collector = ProtocolCollector()
            collector.walk(Parser.parse(source: text))
            declared.merge(collector.protocols) { first, _ in first }
            implemented.merge(collector.extensionMethods) { $0.union($1) }
        }

        var objectiveC: Set<String> = []
        var grew = true
        while grew {
            grew = false
            for (name, protocolInfo) in declared where !objectiveC.contains(name) {
                if protocolInfo.inherited.contains(where: { $0 == "NSObjectProtocol" || objectiveC.contains($0) }) {
                    objectiveC.insert(name)
                    grew = true
                }
            }
        }

        func methods(of name: String, seen: inout Set<String>) -> Set<String> {
            guard seen.insert(name).inserted, let protocolInfo = declared[name] else { return [] }
            var result = Set(protocolInfo.methods).intersection(implemented[name] ?? [])
            for parent in protocolInfo.inherited where objectiveC.contains(parent) {
                result.formUnion(methods(of: parent, seen: &seen))
            }
            return result
        }
        var table: [String: [String]] = [:]
        for name in objectiveC {
            var seen: Set<String> = []
            let names = methods(of: name, seen: &seen)
            if !names.isEmpty { table[name] = names.sorted() }
        }
        return table
    }

    /// The text of FrameworkProtocolTable.swift for `table`.
    static func tableSource(_ table: [String: [String]]) -> String {
        var text = """
            // Generated from the shim's sources by `FrameworkProtocols.extract`
            // (FrameworkProtocols.swift). Do not edit: ObjCLoweringTests checks it
            // and prints the new text when the shim's protocols change.

            let frameworkProtocolRequirements: [String: [String]] = [

            """
        for name in table.keys.sorted() {
            text += "    \"\(name)\": [\n"
            for method in table[name] ?? [] { text += "        \"\(method)\",\n" }
            text += "    ],\n"
        }
        text += "]\n"
        return text
    }

    /// Whether a file may declare a protocol or extend one; the rest are not
    /// parsed.
    private static func mayDeclareProtocol(_ text: String) -> Bool {
        text.contains("protocol ") || text.contains("extension ")
    }
}

/// A full Swift method name, `base(label:_:)`, taken apart.
struct SwiftName {
    var base: String
    /// One entry per parameter; `nil` stands for `_`.
    var labels: [String?]

    init(_ fullName: String) {
        guard let open = fullName.firstIndex(of: "(") else {
            base = fullName
            labels = []
            return
        }
        base = String(fullName[..<open])
        labels = fullName[fullName.index(after: open)...].dropLast().split(separator: ":").map {
            $0 == "_" ? nil : String($0)
        }
    }

    init(base: String, labels: [String?]) {
        self.base = base
        self.labels = labels
    }

    var fullName: String {
        base + "(" + labels.map { ($0 ?? "_") + ":" }.joined() + ")"
    }

    var selector: String { ObjCNaming.methodSelector(base: base, labels: labels) }
}

/// Collects the protocols a file declares, with what each inherits and its
/// method requirements, and the methods of the file's unconstrained
/// extensions, by extended type.
private final class ProtocolCollector: SyntaxVisitor {
    var protocols: [String: (inherited: [String], methods: [String])] = [:]
    var extensionMethods: [String: Set<String>] = [:]

    init() { super.init(viewMode: .sourceAccurate) }

    override func visit(_ node: ProtocolDeclSyntax) -> SyntaxVisitorContinueKind {
        let inherited = node.inheritanceClause?.inheritedTypes.map { inheritedTypeName($0.type) } ?? []
        let collector = RequirementCollector()
        collector.walk(node.memberBlock)
        protocols[node.name.text] = (inherited, collector.methods)
        return .skipChildren
    }

    // Protocols are declared at file scope.
    override func visit(_ node: ClassDeclSyntax) -> SyntaxVisitorContinueKind { .skipChildren }
    override func visit(_ node: StructDeclSyntax) -> SyntaxVisitorContinueKind { .skipChildren }
    override func visit(_ node: EnumDeclSyntax) -> SyntaxVisitorContinueKind { .skipChildren }
    override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind { .skipChildren }

    override func visit(_ node: ExtensionDeclSyntax) -> SyntaxVisitorContinueKind {
        guard node.genericWhereClause == nil else { return .skipChildren }
        let collector = RequirementCollector()
        collector.walk(node.memberBlock)
        extensionMethods[inheritedTypeName(node.extendedType), default: []].formUnion(collector.methods)
        return .skipChildren
    }
}

/// The methods in a protocol's or an extension's body, those in `#if`
/// clauses included. A method whose body is only `unimplemented()` stands
/// for a required member not written yet, not for an absent optional one,
/// and is left out.
private final class RequirementCollector: SyntaxVisitor {
    var methods: [String] = []

    init() { super.init(viewMode: .sourceAccurate) }

    override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
        if let body = node.body, body.statements.count == 1,
           body.statements.first?.item.trimmedDescription == "unimplemented()" {
            return .skipChildren
        }
        methods.append(SwiftName(base: ObjCNaming.plain(node.name.text), labels: parameterLabels(node)).fullName)
        return .skipChildren
    }
}

/// The argument labels of a function's parameters; `nil` stands for `_`.
func parameterLabels(_ node: FunctionDeclSyntax) -> [String?] {
    node.signature.parameterClause.parameters.map { parameter in
        let label = ObjCNaming.plain(parameter.firstName.text)
        return label == "_" ? nil : label
    }
}

/// The name of a type in an inheritance clause, without its module or attributes:
/// `@preconcurrency AppKit.NSWindowDelegate` is `NSWindowDelegate`.
func inheritedTypeName(_ type: TypeSyntax) -> String {
    var current = type
    while let attributed = current.as(AttributedTypeSyntax.self) { current = attributed.baseType }
    let text = current.trimmedDescription
    return text.split(separator: ".").last.map(String.init) ?? text
}

/// The names in a type of an inheritance clause or a type alias, each of a
/// composition's by itself: `Codable & Sendable` is two.
func inheritedTypeNames(_ type: TypeSyntax) -> [String] {
    if let attributed = type.as(AttributedTypeSyntax.self) { return inheritedTypeNames(attributed.baseType) }
    if let composition = type.as(CompositionTypeSyntax.self) { return composition.elements.flatMap { inheritedTypeNames($0.type) } }
    if let tuple = type.as(TupleTypeSyntax.self), tuple.elements.count == 1, let only = tuple.elements.first { return inheritedTypeNames(only.type) }
    return [inheritedTypeName(type)]
}
