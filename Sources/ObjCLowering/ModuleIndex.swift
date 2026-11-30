import SwiftSyntax

// A syntactic index of one module: for every named type, the methods it
// declares in its body and in extensions anywhere in the module. The lowering
// pass uses it to resolve a `#selector` that names a method without argument
// labels, and to know which classes have Objective-C-exposed members.

struct MethodInfo: Hashable {
    var base: String
    /// One entry per parameter; `nil` stands for `_`.
    var labels: [String?]
    var isStatic: Bool
}

struct TypeInfo {
    var name: String
    var superclassName: String?
    var methods: [MethodInfo] = []
    /// Whether any body or extension of the type exposes a member to Objective-C.
    var hasExposedMembers = false
    /// Whether the module declares this class, as opposed to only extending it.
    var isClassDeclaredHere = false
}

struct ModuleIndex {
    var types: [String: TypeInfo] = [:]
    /// Types with an `override` of a method that Apple declares in a category
    /// on `NSObject`. See `ObjCNaming.objectCategorySelectors`.
    var typesOverridingCategoryMethods: Set<String> = []

    mutating func add(_ method: MethodInfo, to type: String) {
        types[type, default: TypeInfo(name: type)].methods.append(method)
    }

    mutating func noteExposedMember(in type: String) {
        types[type, default: TypeInfo(name: type)].hasExposedMembers = true
    }

    mutating func noteType(_ type: String, superclass: String?) {
        var info = types[type, default: TypeInfo(name: type)]
        if info.superclassName == nil { info.superclassName = superclass }
        info.isClassDeclaredHere = true
        types[type] = info
    }

    /// Marks as exposing members every class that overrides a method of an
    /// `NSObject` category. Called once every file has been indexed, because
    /// the superclass may be declared in a later file than the override.
    mutating func resolveCategoryOverrides() {
        for type in typesOverridingCategoryMethods where inheritsDirectlyFromRootObject(type) {
            noteExposedMember(in: type)
        }
    }

    /// Label lists of the methods named `base` that `type` or a superclass in
    /// this module declares, nearest first.
    func labelSets(for base: String, in type: String) -> [[String?]] {
        var current: String? = type
        var seen: Set<String> = []
        while let name = current, seen.insert(name).inserted {
            guard let info = types[name] ?? types[lastComponent(name)] else { return [] }
            let found = info.methods.filter { $0.base == base }.map(\.labels)
            if !found.isEmpty { return unique(found) }
            current = info.superclassName
        }
        return []
    }

    /// The first class above `type` that this module does not declare: the
    /// framework class its hierarchy hangs from. Nil when `type` is not a
    /// class of this module or has no superclass. The first inherited type of
    /// a class with no superclass is a protocol, and that is what comes back.
    func frameworkSuperclass(of type: String) -> String? {
        guard var info = declaredClass(type) else { return nil }
        var seen: Set<String> = [info.name]
        while let superclass = info.superclassName {
            guard let next = declaredClass(superclass) else { return superclass }
            guard seen.insert(next.name).inserted else { return nil }
            info = next
        }
        return nil
    }

    /// The entry for a class that this module declares, as opposed to a type
    /// it only extends.
    private func declaredClass(_ name: String) -> TypeInfo? {
        if let info = types[name], info.isClassDeclaredHere { return info }
        if let info = types[lastComponent(name)], info.isClassDeclaredHere { return info }
        return nil
    }

    /// Whether `type` is a class of this module whose hierarchy hangs
    /// directly from `NSObject`, with only this module's classes in between.
    func inheritsDirectlyFromRootObject(_ type: String) -> Bool {
        frameworkSuperclass(of: type).map(ObjCNaming.rootObjectNames.contains) ?? false
    }

    /// Label lists of every method named `base` anywhere in the module.
    func labelSets(forAnyMethodNamed base: String) -> [[String?]] {
        unique(types.values.flatMap { $0.methods.filter { $0.base == base }.map(\.labels) })
    }

    private func lastComponent(_ name: String) -> String {
        name.split(separator: ".").last.map(String.init) ?? name
    }

    private func unique(_ sets: [[String?]]) -> [[String?]] {
        var result: [[String?]] = []
        for set in sets where !result.contains(where: { $0 == set }) { result.append(set) }
        return result
    }
}

/// Which attributes expose a declaration to Objective-C.
enum Exposure {
    static let exposing: Set<String> = ["objc", "IBAction", "IBOutlet", "IBInspectable", "IBSegueAction"]
    /// Attributes that exist only for Objective-C or Interface Builder and are removed.
    static let removed: Set<String> = exposing.union(["objcMembers", "nonobjc", "IBDesignable", "GKInspectable"])
    /// Attributes that need a runtime this layer does not provide.
    static let unsupported: Set<String> = ["NSManaged"]

    static func name(of attribute: AttributeSyntax) -> String {
        attribute.attributeName.trimmedDescription
    }

    static func attributes(_ list: AttributeListSyntax) -> [AttributeSyntax] {
        list.compactMap { element in
            if case .attribute(let attribute) = element { return attribute }
            return nil
        }
    }

    static func isExposed(_ list: AttributeListSyntax) -> Bool {
        attributes(list).contains { exposing.contains(name(of: $0)) }
    }

    static func has(_ attributeName: String, in list: AttributeListSyntax) -> Bool {
        attributes(list).contains { name(of: $0) == attributeName }
    }

    /// Whether `node` is written as an override of a method that Apple
    /// declares in a category on `NSObject`. Whether it really is one depends
    /// on the class's superclass; see `ModuleIndex.inheritsDirectlyFromRootObject`.
    static func overridesObjectCategoryMethod(_ node: FunctionDeclSyntax) -> Bool {
        guard node.modifiers.contains(where: { $0.name.text == "override" }) else { return false }
        let labels = node.signature.parameterClause.parameters.map { parameter -> String? in
            let label = ObjCNaming.plain(parameter.firstName.text)
            return label == "_" ? nil : label
        }
        let selector = ObjCNaming.methodSelector(base: ObjCNaming.plain(node.name.text), labels: labels)
        return ObjCNaming.objectCategorySelectors.contains(selector)
    }

    /// The explicit name in `@objc(name:)`, if one is given.
    static func explicitName(in list: AttributeListSyntax) -> String? {
        for attribute in attributes(list) where name(of: attribute) == "objc" {
            if let arguments = attribute.arguments {
                let text = arguments.trimmedDescription
                if !text.isEmpty { return text }
            }
        }
        return nil
    }
}

/// Tracks the named type a visitor is inside, and whether it is inside a
/// function body, where a type cannot be extended from file scope.
struct ContextStack {
    struct Frame {
        var typeName: String?
        var isClass = false
        /// `@objcMembers` class or `@objc extension`: every member is exposed.
        var exposesAllMembers = false
        var isProtocol = false
        var isLocalScope = false
        var isGeneric = false
        var isConstrainedExtension = false
    }

    private(set) var frames: [Frame] = []

    mutating func push(_ frame: Frame) { frames.append(frame) }
    mutating func pop() { frames.removeLast() }

    var innermostType: Frame? { frames.last(where: { $0.typeName != nil }) }

    /// The dotted name of the innermost type, such as `Outer.Inner`.
    var qualifiedTypeName: String? {
        guard let index = frames.lastIndex(where: { $0.typeName != nil }) else { return nil }
        // An extension names its type in full; stop walking outward at one.
        var parts: [String] = []
        for frame in frames[...index].reversed() {
            guard let name = frame.typeName else { continue }
            parts.insert(name, at: 0)
            if name.contains(".") { break }
        }
        return parts.joined(separator: ".")
    }

    /// Whether the innermost type is declared inside a function or closure.
    var typeIsLocal: Bool {
        guard let index = frames.lastIndex(where: { $0.typeName != nil }) else { return false }
        return frames[..<index].contains(where: \.isLocalScope)
    }

    var enclosingTypeIsGeneric: Bool {
        frames.contains { $0.typeName != nil && $0.isGeneric }
    }
}

/// First pass: collects every type's methods and exposure.
final class IndexVisitor: SyntaxVisitor {
    var index = ModuleIndex()
    private var context = ContextStack()

    init() { super.init(viewMode: .sourceAccurate) }

    override func visit(_ node: ClassDeclSyntax) -> SyntaxVisitorContinueKind {
        let superclass = node.inheritanceClause?.inheritedTypes.first?.type.trimmedDescription
        context.push(.init(typeName: node.name.text, isClass: true,
                           exposesAllMembers: Exposure.has("objcMembers", in: node.attributes)))
        if let qualified = context.qualifiedTypeName { index.noteType(qualified, superclass: superclass) }
        return .visitChildren
    }
    override func visitPost(_ node: ClassDeclSyntax) { context.pop() }

    override func visit(_ node: ActorDeclSyntax) -> SyntaxVisitorContinueKind {
        context.push(.init(typeName: node.name.text)); return .visitChildren
    }
    override func visitPost(_ node: ActorDeclSyntax) { context.pop() }

    override func visit(_ node: StructDeclSyntax) -> SyntaxVisitorContinueKind {
        context.push(.init(typeName: node.name.text)); return .visitChildren
    }
    override func visitPost(_ node: StructDeclSyntax) { context.pop() }

    override func visit(_ node: EnumDeclSyntax) -> SyntaxVisitorContinueKind {
        context.push(.init(typeName: node.name.text)); return .visitChildren
    }
    override func visitPost(_ node: EnumDeclSyntax) { context.pop() }

    override func visit(_ node: ProtocolDeclSyntax) -> SyntaxVisitorContinueKind {
        context.push(.init(typeName: node.name.text, isProtocol: true)); return .visitChildren
    }
    override func visitPost(_ node: ProtocolDeclSyntax) { context.pop() }

    override func visit(_ node: ExtensionDeclSyntax) -> SyntaxVisitorContinueKind {
        context.push(.init(typeName: node.extendedType.trimmedDescription,
                           exposesAllMembers: Exposure.has("objc", in: node.attributes)
                               || Exposure.has("objcMembers", in: node.attributes)))
        return .visitChildren
    }
    override func visitPost(_ node: ExtensionDeclSyntax) { context.pop() }

    override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
        if let type = context.qualifiedTypeName, context.frames.last?.typeName != nil {
            let labels = node.signature.parameterClause.parameters.map { parameter -> String? in
                let label = ObjCNaming.plain(parameter.firstName.text)
                return label == "_" ? nil : label
            }
            let isStatic = node.modifiers.contains { $0.name.text == "static" || $0.name.text == "class" }
            index.add(MethodInfo(base: ObjCNaming.plain(node.name.text), labels: labels, isStatic: isStatic), to: type)
            let exposed = Exposure.isExposed(node.attributes) || context.frames.last?.exposesAllMembers == true
            if exposed, context.innermostType?.isProtocol != true { index.noteExposedMember(in: type) }
            if Exposure.overridesObjectCategoryMethod(node) { index.typesOverridingCategoryMethods.insert(type) }
        }
        context.push(.init(isLocalScope: true))
        return .visitChildren
    }
    override func visitPost(_ node: FunctionDeclSyntax) { context.pop() }

    override func visit(_ node: VariableDeclSyntax) -> SyntaxVisitorContinueKind {
        if let type = context.qualifiedTypeName, context.frames.last?.typeName != nil,
           context.innermostType?.isProtocol != true,
           Exposure.isExposed(node.attributes) || context.frames.last?.exposesAllMembers == true {
            index.noteExposedMember(in: type)
        }
        return .visitChildren
    }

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
}
