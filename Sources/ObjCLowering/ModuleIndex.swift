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
    /// Whether a registration can call it: it is not async or throwing,
    /// takes no variadic or inout parameter, and its type is neither local
    /// nor generic, nor extended under constraints.
    var isRegistrable = true

    var fullName: String { SwiftName(base: base, labels: labels).fullName }
}

struct TypeInfo {
    var name: String
    var superclassName: String?
    var methods: [MethodInfo] = []
    /// Whether any body or extension of the type exposes a member to Objective-C.
    var hasExposedMembers = false
    /// Whether the module declares this class, as opposed to only extending it.
    var isClassDeclaredHere = false
    /// The names in the inheritance clauses of its declaration and extensions.
    var inheritedNames: Set<String> = []

    /// Adds what a later file says of the same type: the result is what
    /// indexing this file and then that one gives.
    mutating func merge(_ later: TypeInfo) {
        if superclassName == nil { superclassName = later.superclassName }
        methods += later.methods
        hasExposedMembers = hasExposedMembers || later.hasExposedMembers
        isClassDeclaredHere = isClassDeclaredHere || later.isClassDeclaredHere
        inheritedNames.formUnion(later.inheritedNames)
    }
}

struct ModuleIndex {
    var types: [String: TypeInfo] = [:]
    /// Types with an `override` of a method that Apple declares in a category
    /// on `NSObject`. See `ObjCNaming.objectCategorySelectors`.
    var typesOverridingCategoryMethods: Set<String> = []
    /// The names of the properties that the module's types declare. A call
    /// `x.name?(...)` of one of them calls an optional closure.
    var propertyNames: Set<String> = []

    mutating func add(_ method: MethodInfo, to type: String) {
        types[type, default: TypeInfo(name: type)].methods.append(method)
    }

    mutating func noteExposedMember(in type: String) {
        types[type, default: TypeInfo(name: type)].hasExposedMembers = true
    }

    /// Adds the index of a later file: the result is what indexing this
    /// index's files and then that one gives.
    mutating func merge(_ later: ModuleIndex) {
        for (name, info) in later.types {
            if types[name] == nil { types[name] = info } else { types[name]!.merge(info) }
        }
        typesOverridingCategoryMethods.formUnion(later.typesOverridingCategoryMethods)
        propertyNames.formUnion(later.propertyNames)
    }

    mutating func noteType(_ type: String, superclass: String?) {
        var info = types[type, default: TypeInfo(name: type)]
        if info.superclassName == nil { info.superclassName = superclass }
        info.isClassDeclaredHere = true
        types[type] = info
    }

    /// Marks as exposing members every class that overrides a method of an
    /// `NSObject` category, and every type that implements an optional
    /// requirement of a framework protocol or that the runtime is told it knows.
    /// Called once every file has been indexed, because a superclass or a
    /// conformance may be declared in a later file than the method.
    mutating func resolve() {
        for type in typesOverridingCategoryMethods where inheritsDirectlyFromRootObject(type) {
            noteExposedMember(in: type)
        }
        for (name, info) in types {
            let requirements = frameworkRequirements(of: name)
            if knowsEveryMethod(of: name)
                || info.methods.contains(where: { $0.isRegistrable && requirements.contains($0.fullName) }) {
                noteExposedMember(in: name)
            }
        }
    }

    /// The full Swift names of the optional requirements of the framework
    /// protocols that `type`, or a superclass of it in this module, adopts.
    func frameworkRequirements(of type: String) -> Set<String> {
        var result: Set<String> = []
        var current: String? = type
        var seen: Set<String> = []
        while let name = current, seen.insert(name).inserted, let info = types[name] ?? types[lastComponent(name)] {
            for inherited in info.inheritedNames {
                if let names = FrameworkProtocols.requirements[inherited] { result.formUnion(names) }
            }
            current = info.superclassName
        }
        return result
    }

    /// Whether the runtime can be told that it knows every method with which
    /// `type` implements an optional requirement (`_objcRegisterKnownClass`):
    /// a class of this module that hangs from `NSObject`, adopts a framework
    /// protocol, and implements none of its optional requirements with a
    /// method that cannot be registered. Whether the class itself is generic
    /// or local is the lowering pass's to check.
    func knowsEveryMethod(of type: String) -> Bool {
        guard let info = declaredClass(type), inheritsDirectlyFromRootObject(type) else { return false }
        let requirements = frameworkRequirements(of: type)
        guard !requirements.isEmpty else { return false }
        return info.methods.allSatisfy { $0.isRegistrable || !requirements.contains($0.fullName) }
    }

    /// Whether a superclass of `type` that this module declares has a method
    /// named `fullName`.
    func superclassDeclares(_ fullName: String, above type: String) -> Bool {
        var current = declaredClass(type)?.superclassName
        var seen: Set<String> = []
        while let name = current, seen.insert(name).inserted, let info = declaredClass(name) {
            if info.methods.contains(where: { $0.fullName == fullName }) { return true }
            current = info.superclassName
        }
        return false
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

    /// The selector under which an `override` of a method of `NSObject`
    /// itself that Windows Foundation's `NSObject` lacks is registered, if
    /// `node` is one. See `ObjCNaming.rootObjectMethods`.
    static func rootObjectOverrideSelector(_ node: FunctionDeclSyntax) -> String? {
        guard node.modifiers.contains(where: { $0.name.text == "override" }) else { return nil }
        let name = SwiftName(base: ObjCNaming.plain(node.name.text), labels: parameterLabels(node)).fullName
        return ObjCNaming.rootObjectMethods[name]
    }

    /// Whether a registration can call the method: the runtime passes
    /// arguments one by one and waits for the result.
    static func isRegistrable(_ node: FunctionDeclSyntax) -> Bool {
        if node.signature.effectSpecifiers?.asyncSpecifier != nil || node.signature.effectSpecifiers?.throwsClause != nil {
            return false
        }
        return node.signature.parameterClause.parameters.allSatisfy { parameter in
            parameter.ellipsis == nil && !parameter.type.trimmedDescription.hasPrefix("inout ")
        }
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
                           exposesAllMembers: Exposure.has("objcMembers", in: node.attributes),
                           isGeneric: node.genericParameterClause != nil))
        if let qualified = context.qualifiedTypeName {
            index.noteType(qualified, superclass: superclass)
            noteInheritance(node.inheritanceClause, of: qualified)
        }
        return .visitChildren
    }
    override func visitPost(_ node: ClassDeclSyntax) { context.pop() }

    override func visit(_ node: ActorDeclSyntax) -> SyntaxVisitorContinueKind {
        context.push(.init(typeName: node.name.text, isGeneric: node.genericParameterClause != nil)); return .visitChildren
    }
    override func visitPost(_ node: ActorDeclSyntax) { context.pop() }

    override func visit(_ node: StructDeclSyntax) -> SyntaxVisitorContinueKind {
        context.push(.init(typeName: node.name.text, isGeneric: node.genericParameterClause != nil)); return .visitChildren
    }
    override func visitPost(_ node: StructDeclSyntax) { context.pop() }

    override func visit(_ node: EnumDeclSyntax) -> SyntaxVisitorContinueKind {
        context.push(.init(typeName: node.name.text, isGeneric: node.genericParameterClause != nil)); return .visitChildren
    }
    override func visitPost(_ node: EnumDeclSyntax) { context.pop() }

    private func noteInheritance(_ clause: InheritanceClauseSyntax?, of type: String) {
        guard let clause else { return }
        let names = clause.inheritedTypes.map { inheritedTypeName($0.type) }
        index.types[type, default: TypeInfo(name: type)].inheritedNames.formUnion(names)
    }

    override func visit(_ node: ProtocolDeclSyntax) -> SyntaxVisitorContinueKind {
        context.push(.init(typeName: node.name.text, isProtocol: true)); return .visitChildren
    }
    override func visitPost(_ node: ProtocolDeclSyntax) { context.pop() }

    override func visit(_ node: ExtensionDeclSyntax) -> SyntaxVisitorContinueKind {
        context.push(.init(typeName: node.extendedType.trimmedDescription,
                           exposesAllMembers: Exposure.has("objc", in: node.attributes)
                               || Exposure.has("objcMembers", in: node.attributes),
                           isConstrainedExtension: node.genericWhereClause != nil))
        if let qualified = context.qualifiedTypeName { noteInheritance(node.inheritanceClause, of: qualified) }
        return .visitChildren
    }
    override func visitPost(_ node: ExtensionDeclSyntax) { context.pop() }

    override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
        if let type = context.qualifiedTypeName, context.frames.last?.typeName != nil {
            let isStatic = node.modifiers.contains { $0.name.text == "static" || $0.name.text == "class" }
            var method = MethodInfo(base: ObjCNaming.plain(node.name.text), labels: parameterLabels(node), isStatic: isStatic)
            method.isRegistrable = Exposure.isRegistrable(node) && !context.typeIsLocal && !context.enclosingTypeIsGeneric
                && context.innermostType?.isConstrainedExtension != true
            index.add(method, to: type)
            let exposed = Exposure.isExposed(node.attributes) || context.frames.last?.exposesAllMembers == true
                || Exposure.rootObjectOverrideSelector(node) != nil
            if exposed, context.innermostType?.isProtocol != true { index.noteExposedMember(in: type) }
            if Exposure.overridesObjectCategoryMethod(node) { index.typesOverridingCategoryMethods.insert(type) }
        }
        context.push(.init(isLocalScope: true))
        return .visitChildren
    }
    override func visitPost(_ node: FunctionDeclSyntax) { context.pop() }

    override func visit(_ node: VariableDeclSyntax) -> SyntaxVisitorContinueKind {
        if let type = context.qualifiedTypeName, context.frames.last?.typeName != nil {
            for binding in node.bindings {
                if let pattern = binding.pattern.as(IdentifierPatternSyntax.self) {
                    index.propertyNames.insert(ObjCNaming.plain(pattern.identifier.text))
                }
            }
            if context.innermostType?.isProtocol != true,
               Exposure.isExposed(node.attributes) || context.frames.last?.exposesAllMembers == true {
                index.noteExposedMember(in: type)
            }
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
