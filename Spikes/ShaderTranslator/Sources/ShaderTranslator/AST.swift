// The syntax tree. The parser builds it; the type checker fills in `type`,
// `isLValue` and the resolved references, and wraps operands in `CastExpr`
// wherever Metal converts implicitly.

struct Attribute: Equatable {
    var name: String
    var arguments: [String]
    var location: SourceLocation

    var intArgument: Int? { arguments.count == 1 ? Int(arguments[0]) : nil }
}

/// A type as written: `float4`, `CADMaskOut`, `texture2d<float, access::read>`.
struct TypeSyntax {
    var name: String
    var templateArguments: [String]
    var location: SourceLocation
}

// MARK: Expressions

class Expr {
    let location: SourceLocation
    var type: MSLType = .void
    var isLValue = false

    init(location: SourceLocation) { self.location = location }
}

final class IntLiteralExpr: Expr {
    let value: UInt64
    let isUnsigned: Bool
    let text: String

    init(value: UInt64, isUnsigned: Bool, text: String, location: SourceLocation) {
        self.value = value
        self.isUnsigned = isUnsigned
        self.text = text
        super.init(location: location)
    }
}

final class FloatLiteralExpr: Expr {
    let text: String

    init(text: String, location: SourceLocation) {
        self.text = text
        super.init(location: location)
    }
}

final class BoolLiteralExpr: Expr {
    let value: Bool

    init(value: Bool, location: SourceLocation) {
        self.value = value
        super.init(location: location)
    }
}

final class IdentifierExpr: Expr {
    let name: String
    var symbol: Symbol?

    init(name: String, location: SourceLocation) {
        self.name = name
        super.init(location: location)
    }
}

final class UnaryExpr: Expr {
    let op: String
    var operand: Expr
    let isPostfix: Bool

    init(op: String, operand: Expr, isPostfix: Bool, location: SourceLocation) {
        self.op = op
        self.operand = operand
        self.isPostfix = isPostfix
        super.init(location: location)
    }
}

final class BinaryExpr: Expr {
    let op: String
    var lhs: Expr
    var rhs: Expr

    init(op: String, lhs: Expr, rhs: Expr, location: SourceLocation) {
        self.op = op
        self.lhs = lhs
        self.rhs = rhs
        super.init(location: location)
    }
}

/// `target = value`, or a compound assignment such as `target *= value`.
final class AssignExpr: Expr {
    let op: String
    var target: Expr
    var value: Expr
    /// Set for a compound assignment that HLSL's own compound operator would
    /// not reproduce (a matrix product, or a conversion on the way): the
    /// whole right-hand side of the equivalent `target = target op value`.
    var expandedValue: Expr?

    init(op: String, target: Expr, value: Expr, location: SourceLocation) {
        self.op = op
        self.target = target
        self.value = value
        super.init(location: location)
    }
}

final class TernaryExpr: Expr {
    var condition: Expr
    var thenValue: Expr
    var elseValue: Expr

    init(condition: Expr, thenValue: Expr, elseValue: Expr, location: SourceLocation) {
        self.condition = condition
        self.thenValue = thenValue
        self.elseValue = elseValue
        super.init(location: location)
    }
}

final class CommaExpr: Expr {
    var lhs: Expr
    var rhs: Expr

    init(lhs: Expr, rhs: Expr, location: SourceLocation) {
        self.lhs = lhs
        self.rhs = rhs
        super.init(location: location)
    }
}

/// A call by name: a user function or an intrinsic.
final class CallExpr: Expr {
    let callee: String
    var arguments: [Expr]
    var function: FunctionDecl?
    var intrinsic: Intrinsic?

    init(callee: String, arguments: [Expr], location: SourceLocation) {
        self.callee = callee
        self.arguments = arguments
        super.init(location: location)
    }
}

/// `float4(...)`, `int2(0)`, or a C-style cast `(float)x`.
final class ConstructExpr: Expr {
    enum Form {
        case conversion      // one argument of the same shape
        case splat           // one scalar filling a vector
        case components      // arguments concatenated
        case diagonal        // one scalar on a matrix diagonal
        case columns         // matrix from column vectors, or from scalars in column order
    }

    let typeSyntax: TypeSyntax
    var arguments: [Expr]
    var form = Form.components

    init(typeSyntax: TypeSyntax, arguments: [Expr], location: SourceLocation) {
        self.typeSyntax = typeSyntax
        self.arguments = arguments
        super.init(location: location)
    }
}

final class MemberExpr: Expr {
    var base: Expr
    let name: String
    /// Set for a vector swizzle: component indices. Nil for a struct field.
    var swizzle: [Int]?

    init(base: Expr, name: String, location: SourceLocation) {
        self.base = base
        self.name = name
        super.init(location: location)
    }
}

final class IndexExpr: Expr {
    var base: Expr
    var index: Expr

    init(base: Expr, index: Expr, location: SourceLocation) {
        self.base = base
        self.index = index
        super.init(location: location)
    }
}

/// `texture.read(...)` and the other texture member functions.
final class MethodCallExpr: Expr {
    var base: Expr
    let method: String
    var arguments: [Expr]

    init(base: Expr, method: String, arguments: [Expr], location: SourceLocation) {
        self.base = base
        self.method = method
        self.arguments = arguments
        super.init(location: location)
    }
}

/// A conversion Metal performs implicitly, made explicit by the type checker.
final class CastExpr: Expr {
    var operand: Expr

    init(operand: Expr, to type: MSLType) {
        self.operand = operand
        super.init(location: operand.location)
        self.type = type
    }
}

/// `{ a, b, c }` initialising an array or a struct.
final class InitListExpr: Expr {
    var elements: [Expr]

    init(elements: [Expr], location: SourceLocation) {
        self.elements = elements
        super.init(location: location)
    }
}

// MARK: Statements

class Stmt {
    let location: SourceLocation
    init(location: SourceLocation) { self.location = location }
}

final class BlockStmt: Stmt {
    var statements: [Stmt]

    init(statements: [Stmt], location: SourceLocation) {
        self.statements = statements
        super.init(location: location)
    }
}

final class VarDecl {
    let name: String
    let typeSyntax: TypeSyntax
    let arraySizes: [Expr]
    var initializer: Expr?
    let isConst: Bool
    let location: SourceLocation
    var type: MSLType = .void
    var symbol: Symbol?

    init(name: String, typeSyntax: TypeSyntax, arraySizes: [Expr], initializer: Expr?, isConst: Bool,
         location: SourceLocation) {
        self.name = name
        self.typeSyntax = typeSyntax
        self.arraySizes = arraySizes
        self.initializer = initializer
        self.isConst = isConst
        self.location = location
    }
}

final class DeclStmt: Stmt {
    let declarations: [VarDecl]

    init(declarations: [VarDecl], location: SourceLocation) {
        self.declarations = declarations
        super.init(location: location)
    }
}

final class ExprStmt: Stmt {
    var expression: Expr

    init(expression: Expr) {
        self.expression = expression
        super.init(location: expression.location)
    }
}

final class IfStmt: Stmt {
    var condition: Expr
    let thenBranch: Stmt
    let elseBranch: Stmt?

    init(condition: Expr, thenBranch: Stmt, elseBranch: Stmt?, location: SourceLocation) {
        self.condition = condition
        self.thenBranch = thenBranch
        self.elseBranch = elseBranch
        super.init(location: location)
    }
}

final class ForStmt: Stmt {
    let initializer: Stmt?
    var condition: Expr?
    var step: Expr?
    let body: Stmt

    init(initializer: Stmt?, condition: Expr?, step: Expr?, body: Stmt, location: SourceLocation) {
        self.initializer = initializer
        self.condition = condition
        self.step = step
        self.body = body
        super.init(location: location)
    }
}

final class WhileStmt: Stmt {
    var condition: Expr
    let body: Stmt
    let isDoWhile: Bool

    init(condition: Expr, body: Stmt, isDoWhile: Bool, location: SourceLocation) {
        self.condition = condition
        self.body = body
        self.isDoWhile = isDoWhile
        super.init(location: location)
    }
}

final class ReturnStmt: Stmt {
    var value: Expr?

    init(value: Expr?, location: SourceLocation) {
        self.value = value
        super.init(location: location)
    }
}

final class JumpStmt: Stmt {
    enum Kind: String { case `break`, `continue` }
    let kind: Kind

    init(kind: Kind, location: SourceLocation) {
        self.kind = kind
        super.init(location: location)
    }
}

final class EmptyStmt: Stmt {}

// MARK: Declarations

final class MemberDecl {
    let name: String
    let typeSyntax: TypeSyntax
    let arraySizes: [Expr]
    let attributes: [Attribute]
    let location: SourceLocation

    init(name: String, typeSyntax: TypeSyntax, arraySizes: [Expr], attributes: [Attribute], location: SourceLocation) {
        self.name = name
        self.typeSyntax = typeSyntax
        self.arraySizes = arraySizes
        self.attributes = attributes
        self.location = location
    }
}

final class StructDecl {
    let name: String
    let members: [MemberDecl]
    let location: SourceLocation

    init(name: String, members: [MemberDecl], location: SourceLocation) {
        self.name = name
        self.members = members
        self.location = location
    }
}

/// How an argument reaches a function.
enum ParameterPassing: Equatable {
    case value
    /// `constant T &` or `const T &`: read-only, so HLSL passes it by value.
    case constantReference
    /// `thread T &` or a plain `T &`: HLSL `inout`.
    case mutableReference
    /// `const device T *`: a buffer indexed in the shader.
    case devicePointer
}

final class ParamDecl {
    let name: String
    let typeSyntax: TypeSyntax
    let qualifiers: [String]
    let isPointer: Bool
    let isReference: Bool
    let attributes: [Attribute]
    let location: SourceLocation
    var type: MSLType = .void
    var passing = ParameterPassing.value
    var symbol: Symbol?

    init(name: String, typeSyntax: TypeSyntax, qualifiers: [String], isPointer: Bool, isReference: Bool,
         attributes: [Attribute], location: SourceLocation) {
        self.name = name
        self.typeSyntax = typeSyntax
        self.qualifiers = qualifiers
        self.isPointer = isPointer
        self.isReference = isReference
        self.attributes = attributes
        self.location = location
    }
}

public enum ShaderStage: String, Sendable, Hashable {
    case vertex, fragment
}

final class FunctionDecl {
    let name: String
    let stage: ShaderStage?
    let returnTypeSyntax: TypeSyntax
    let parameters: [ParamDecl]
    var body: BlockStmt?
    let attributes: [Attribute]
    let location: SourceLocation

    var returnType: MSLType = .void
    /// User functions this one calls directly, in first-call order.
    var callees: [FunctionDecl] = []
    var usedGlobals: [VarDecl] = []
    var usedStructs: [String] = []
    /// A fragment-only intrinsic used here or in a callee, and where.
    var fragmentOnlyUse: (name: String, location: SourceLocation)?
    /// True when the function, or one it calls, can discard the fragment or
    /// writes through a reference parameter.
    var hasSideEffects = false

    init(name: String, stage: ShaderStage?, returnTypeSyntax: TypeSyntax, parameters: [ParamDecl], body: BlockStmt?,
         attributes: [Attribute], location: SourceLocation) {
        self.name = name
        self.stage = stage
        self.returnTypeSyntax = returnTypeSyntax
        self.parameters = parameters
        self.body = body
        self.attributes = attributes
        self.location = location
    }
}

/// A named variable: a local, a parameter or a global constant.
final class Symbol {
    enum Kind: Equatable {
        case local
        case parameter(ParameterPassing)
        case global
    }

    let name: String
    let type: MSLType
    let kind: Kind
    let isConst: Bool
    /// For a global constant: its declaration, so that constant expressions can be folded.
    var declaration: VarDecl?

    init(name: String, type: MSLType, kind: Kind, isConst: Bool) {
        self.name = name
        self.type = type
        self.kind = kind
        self.isConst = isConst
    }
}

enum TopLevelDecl {
    case structure(StructDecl)
    case global(VarDecl)
    case function(FunctionDecl)
}

/// A parsed source file: its declarations in source order.
struct TranslationUnit {
    var declarations: [TopLevelDecl] = []

    var structs: [StructDecl] {
        declarations.compactMap { if case .structure(let decl) = $0 { return decl } else { return nil } }
    }

    var globals: [VarDecl] {
        declarations.compactMap { if case .global(let decl) = $0 { return decl } else { return nil } }
    }

    var functions: [FunctionDecl] {
        declarations.compactMap { if case .function(let decl) = $0 { return decl } else { return nil } }
    }
}
