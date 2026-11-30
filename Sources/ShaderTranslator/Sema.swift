/// The type checker. It resolves every name, gives every expression a type,
/// and makes Metal's implicit conversions explicit as `CastExpr` nodes, so
/// that the emitter never has to guess what HLSL would infer.
final class Sema {
    private(set) var structs: [String: StructInfo] = [:]
    private(set) var structOrder: [StructInfo] = []
    private(set) var globals: [VarDecl] = []
    private(set) var functions: [FunctionDecl] = []

    private var functionsByName: [String: FunctionDecl] = [:]
    private var globalSymbols: [String: Symbol] = [:]
    private var scopes: [[String: Symbol]] = []
    private var currentFunction: FunctionDecl?
    private var loopDepth = 0

    static let parameterAttributes: Set<String> = ["buffer", "texture", "sampler", "vertex_id", "instance_id", "stage_in",
                                                   "front_facing"]
    static let memberAttributes: Set<String> = ["position", "point_size", "attribute", "flat", "color"]

    static func analyze(_ unit: TranslationUnit) throws -> Sema {
        let sema = Sema()
        for declaration in unit.declarations {
            switch declaration {
            case .structure(let decl): try sema.declare(decl)
            case .global(let decl): try sema.declare(global: decl)
            case .function(let decl): try sema.declare(decl)
            }
        }
        return sema
    }

    var layouts: LayoutCalculator { LayoutCalculator(structs: structs) }

    func function(named name: String) -> FunctionDecl? { functionsByName[name] }

    // MARK: Declarations

    private func declare(_ decl: StructDecl) throws {
        var fields: [StructField] = []
        for member in decl.members {
            if fields.contains(where: { $0.name == member.name }) {
                throw TranslationError("duplicate member '\(member.name)' in struct '\(decl.name)'", at: member.location)
            }
            for attribute in member.attributes where !Sema.memberAttributes.contains(attribute.name) {
                throw TranslationError("unknown attribute '\(attribute.name)' on member '\(member.name)'", at: attribute.location)
            }
            let type = try resolve(member.typeSyntax, arraySizes: member.arraySizes)
            if type == .void || type.isResource {
                throw TranslationError("member '\(member.name)' cannot have type '\(type)'", at: member.location)
            }
            fields.append(StructField(name: member.name, type: type, attributes: member.attributes, location: member.location))
        }
        if fields.isEmpty { throw TranslationError("struct '\(decl.name)' has no members", at: decl.location) }
        let info = StructInfo(name: decl.name, fields: fields, location: decl.location)
        structs[decl.name] = info
        structOrder.append(info)
    }

    private func declare(global decl: VarDecl) throws {
        if globalSymbols[decl.name] != nil || functionsByName[decl.name] != nil {
            throw TranslationError("redefinition of '\(decl.name)'", at: decl.location)
        }
        let type = try resolve(decl.typeSyntax, arraySizes: decl.arraySizes)
        guard type.isNumeric else {
            throw TranslationError("unsupported type '\(type)' for global constant '\(decl.name)'", at: decl.location)
        }
        guard let initializer = decl.initializer else {
            throw TranslationError("global constant '\(decl.name)' has no value", at: decl.location)
        }
        decl.type = type
        decl.initializer = try coerce(try check(initializer), to: type, "to initialise '\(decl.name)'")
        let symbol = Symbol(name: decl.name, type: type, kind: .global, isConst: true)
        symbol.declaration = decl
        decl.symbol = symbol
        globalSymbols[decl.name] = symbol
        globals.append(decl)
    }

    private func declare(_ decl: FunctionDecl) throws {
        if functionsByName[decl.name] != nil {
            throw TranslationError("redefinition of function '\(decl.name)'; overloads are not supported", at: decl.location)
        }
        if globalSymbols[decl.name] != nil {
            throw TranslationError("redefinition of '\(decl.name)'", at: decl.location)
        }
        guard let body = decl.body else {
            throw TranslationError("function prototypes are not supported; define '\(decl.name)' before its first use",
                                   at: decl.location)
        }
        for attribute in decl.attributes {
            throw TranslationError("unknown attribute '\(attribute.name)' on function '\(decl.name)'", at: attribute.location)
        }
        currentFunction = decl
        defer { currentFunction = nil }
        decl.returnType = try resolve(decl.returnTypeSyntax)
        if decl.returnType.isResource {
            throw TranslationError("function '\(decl.name)' cannot return '\(decl.returnType)'", at: decl.location)
        }

        scopes = [[:]]
        for parameter in decl.parameters {
            for attribute in parameter.attributes where !Sema.parameterAttributes.contains(attribute.name) {
                throw TranslationError("unknown attribute '\(attribute.name)' on parameter '\(parameter.name)'",
                                       at: attribute.location)
            }
            let base = try resolve(parameter.typeSyntax)
            if base == .void { throw TranslationError("parameter '\(parameter.name)' cannot be void", at: parameter.location) }
            let qualifiers = Set(parameter.qualifiers)
            if parameter.isPointer {
                guard qualifiers.contains("const"), qualifiers.contains("device"), !base.isResource else {
                    throw TranslationError("unsupported pointer parameter '\(parameter.name)'; only 'const device T *' is supported",
                                           at: parameter.location)
                }
                parameter.type = .pointer(base)
                parameter.passing = .devicePointer
            } else if parameter.isReference {
                if base.isResource || qualifiers.contains("device") {
                    throw TranslationError("unsupported reference parameter '\(parameter.name)'", at: parameter.location)
                }
                parameter.type = base
                let readOnly = qualifiers.contains("constant") || qualifiers.contains("const")
                parameter.passing = readOnly ? .constantReference : .mutableReference
                if !readOnly { decl.hasSideEffects = true }
            } else {
                if qualifiers.contains("device") || qualifiers.contains("constant") || qualifiers.contains("thread") {
                    throw TranslationError("address-space qualifier on by-value parameter '\(parameter.name)'", at: parameter.location)
                }
                parameter.type = base
                parameter.passing = .value
            }
            let isConst = parameter.passing == .constantReference || parameter.passing == .devicePointer
                || qualifiers.contains("const")
            let symbol = Symbol(name: parameter.name, type: parameter.type, kind: .parameter(parameter.passing), isConst: isConst)
            parameter.symbol = symbol
            try define(symbol, at: parameter.location)
        }
        // Registered before the body so that a recursive call is found and refused below.
        functionsByName[decl.name] = decl
        // The body shares the parameters' scope, as in C++.
        try checkBlock(body, newScope: false)
        scopes = []
        functions.append(decl)
    }

    // MARK: Types

    func resolve(_ syntax: TypeSyntax, arraySizes: [Expr] = []) throws -> MSLType {
        var type: MSLType
        if syntax.name == "texture2d" {
            type = try resolveTexture(syntax)
        } else if let builtin = MSLType.builtin(named: syntax.name) {
            type = builtin
        } else if structs[syntax.name] != nil {
            type = .structure(syntax.name)
            noteStructUse(syntax.name)
        } else {
            throw TranslationError("unknown type '\(syntax.name)'", at: syntax.location)
        }
        for sizeExpr in arraySizes.reversed() {
            let checked = try check(sizeExpr)
            let size = try constantInt(checked)
            guard size > 0 else { throw TranslationError("array size must be positive", at: sizeExpr.location) }
            if type == .void || type.isResource {
                throw TranslationError("unsupported array of '\(type)'", at: syntax.location)
            }
            type = .array(type, size)
        }
        return type
    }

    private func resolveTexture(_ syntax: TypeSyntax) throws -> MSLType {
        let arguments = syntax.templateArguments
        guard (1...2).contains(arguments.count) else {
            throw TranslationError("malformed texture type", at: syntax.location)
        }
        guard let kind = ScalarKind(rawValue: arguments[0]), kind != .bool else {
            throw TranslationError("unsupported texture element type '\(arguments[0])'", at: syntax.location)
        }
        var access = TextureAccess.sample
        if arguments.count == 2 {
            switch arguments[1] {
            case "access::read": access = .read
            case "access::sample": access = .sample
            default: throw TranslationError("unsupported texture access '\(arguments[1])'", at: syntax.location)
            }
        }
        return .texture2D(kind, access)
    }

    private func noteStructUse(_ name: String) {
        guard let function = currentFunction, !function.usedStructs.contains(name) else { return }
        function.usedStructs.append(name)
    }

    /// Folds an integer constant expression: literals, global constants and arithmetic.
    func constantInt(_ expr: Expr) throws -> Int {
        switch expr {
        case let literal as IntLiteralExpr:
            return Int(literal.value)
        case let cast as CastExpr where cast.type.scalarKind?.isInteger == true && cast.type.isScalar:
            return try constantInt(cast.operand)
        case let identifier as IdentifierExpr:
            if let decl = identifier.symbol?.declaration, let initializer = decl.initializer,
               decl.type == .int || decl.type == .uint {
                return try constantInt(initializer)
            }
        case let unary as UnaryExpr where unary.op == "-" || unary.op == "+":
            let value = try constantInt(unary.operand)
            return unary.op == "-" ? -value : value
        case let binary as BinaryExpr:
            let lhs = try constantInt(binary.lhs)
            let rhs = try constantInt(binary.rhs)
            switch binary.op {
            case "+": return lhs + rhs
            case "-": return lhs - rhs
            case "*": return lhs * rhs
            case "/" where rhs != 0: return lhs / rhs
            case "%" where rhs != 0: return lhs % rhs
            default: break
            }
        default:
            break
        }
        throw TranslationError("expected an integer constant expression", at: expr.location)
    }

    // MARK: Scopes

    private func define(_ symbol: Symbol, at location: SourceLocation) throws {
        if scopes[scopes.count - 1][symbol.name] != nil {
            throw TranslationError("redefinition of '\(symbol.name)'", at: location)
        }
        scopes[scopes.count - 1][symbol.name] = symbol
    }

    private func lookup(_ name: String) -> Symbol? {
        for scope in scopes.reversed() {
            if let symbol = scope[name] { return symbol }
        }
        return globalSymbols[name]
    }

    // MARK: Statements

    private func checkBlock(_ block: BlockStmt, newScope: Bool) throws {
        if newScope { scopes.append([:]) }
        defer { if newScope { scopes.removeLast() } }
        for statement in block.statements { try check(statement) }
    }

    private func check(_ statement: Stmt) throws {
        guard let function = currentFunction else { return }
        switch statement {
        case let block as BlockStmt:
            try checkBlock(block, newScope: true)
        case let decl as DeclStmt:
            for variable in decl.declarations { try check(local: variable) }
        case let expr as ExprStmt:
            expr.expression = try check(expr.expression)
        case let branch as IfStmt:
            branch.condition = try condition(branch.condition)
            try checkScoped(branch.thenBranch)
            if let elseBranch = branch.elseBranch { try checkScoped(elseBranch) }
        case let loop as ForStmt:
            scopes.append([:])
            defer { scopes.removeLast() }
            if let initializer = loop.initializer { try check(initializer) }
            if let cond = loop.condition { loop.condition = try condition(cond) }
            if let step = loop.step { loop.step = try check(step) }
            loopDepth += 1
            defer { loopDepth -= 1 }
            try checkScoped(loop.body)
        case let loop as WhileStmt:
            loop.condition = try condition(loop.condition)
            loopDepth += 1
            defer { loopDepth -= 1 }
            try checkScoped(loop.body)
        case let ret as ReturnStmt:
            if let value = ret.value {
                if function.returnType == .void {
                    throw TranslationError("void function '\(function.name)' returns a value", at: ret.location)
                }
                ret.value = try coerce(try check(value), to: function.returnType, "in return")
            } else if function.returnType != .void {
                throw TranslationError("function '\(function.name)' must return a value", at: ret.location)
            }
        case let jump as JumpStmt:
            if loopDepth == 0 { throw TranslationError("'\(jump.kind.rawValue)' outside a loop", at: jump.location) }
        case is EmptyStmt:
            break
        default:
            throw TranslationError("unsupported statement", at: statement.location)
        }
    }

    /// A branch or loop body that is not a block still gets its own scope.
    private func checkScoped(_ statement: Stmt) throws {
        if let block = statement as? BlockStmt {
            try checkBlock(block, newScope: true)
        } else {
            scopes.append([:])
            defer { scopes.removeLast() }
            try check(statement)
        }
    }

    private func condition(_ expr: Expr) throws -> Expr {
        let checked = try check(expr)
        guard checked.type.isScalar else {
            throw TranslationError("condition has type '\(checked.type)', expected a scalar", at: expr.location)
        }
        return try coerce(checked, to: .bool, "in condition")
    }

    private func check(local decl: VarDecl) throws {
        let type = try resolve(decl.typeSyntax, arraySizes: decl.arraySizes)
        if type == .void || type.isResource {
            throw TranslationError("local variable '\(decl.name)' cannot have type '\(type)'", at: decl.location)
        }
        decl.type = type
        if let initializer = decl.initializer {
            if let list = initializer as? InitListExpr {
                try check(list, as: type)
            } else {
                decl.initializer = try coerce(try check(initializer), to: type, "to initialise '\(decl.name)'")
            }
        } else if decl.isConst {
            throw TranslationError("constant '\(decl.name)' has no value", at: decl.location)
        }
        let symbol = Symbol(name: decl.name, type: type, kind: .local, isConst: decl.isConst)
        decl.symbol = symbol
        try define(symbol, at: decl.location)
    }

    /// `{ ... }` for an array (missing trailing elements are zero, as in C++) or a struct.
    private func check(_ list: InitListExpr, as type: MSLType) throws {
        list.type = type
        func element(_ index: Int, as elementType: MSLType) throws {
            if let nested = list.elements[index] as? InitListExpr {
                try check(nested, as: elementType)
            } else {
                list.elements[index] = try coerce(try check(list.elements[index]), to: elementType, "in initializer list")
            }
        }
        switch type {
        case .array(let elementType, let count):
            guard list.elements.count <= count else {
                throw TranslationError("too many initializers for '\(type)'", at: list.location)
            }
            for index in list.elements.indices { try element(index, as: elementType) }
        case .structure(let name):
            let fields = structs[name]!.fields
            guard list.elements.count == fields.count else {
                throw TranslationError("initializer list for '\(name)' must have \(fields.count) elements", at: list.location)
            }
            for index in list.elements.indices { try element(index, as: fields[index].type) }
        default:
            throw TranslationError("initializer list cannot initialise '\(type)'", at: list.location)
        }
    }

    // MARK: Conversions

    /// Applies one of Metal's implicit conversions, or fails.
    func coerce(_ expr: Expr, to target: MSLType, _ context: String) throws -> Expr {
        let source = expr.type
        if source == target { return expr }
        if source.unpacked == target.unpacked { return CastExpr(operand: expr, to: target) }
        switch (source, target) {
        case (.scalar, .scalar):
            return CastExpr(operand: expr, to: target)
        case (.scalar, .vector):
            return CastExpr(operand: expr, to: target)
        default:
            throw TranslationError("cannot convert '\(source)' to '\(target)' \(context)", at: expr.location)
        }
    }

    // MARK: Expressions

    func check(_ expr: Expr) throws -> Expr {
        switch expr {
        case let literal as IntLiteralExpr:
            literal.type = literal.isUnsigned ? .uint : .int
        case let literal as FloatLiteralExpr:
            literal.type = .float
        case let literal as BoolLiteralExpr:
            literal.type = .bool
        case let identifier as IdentifierExpr:
            try check(identifier)
        case let unary as UnaryExpr:
            try check(unary)
        case let binary as BinaryExpr:
            binary.lhs = try check(binary.lhs)
            binary.rhs = try check(binary.rhs)
            if binary.op == "&&" || binary.op == "||" {
                try requireNoSideEffects(binary.rhs, "the right-hand side of '\(binary.op)'")
            }
            binary.type = try binaryType(op: binary.op, lhs: &binary.lhs, rhs: &binary.rhs, at: binary.location)
        case let assign as AssignExpr:
            try check(assign)
        case let ternary as TernaryExpr:
            try check(ternary)
        case let comma as CommaExpr:
            comma.lhs = try check(comma.lhs)
            comma.rhs = try check(comma.rhs)
            comma.type = comma.rhs.type
        case let call as CallExpr:
            try check(call)
        case let construct as ConstructExpr:
            try check(construct)
        case let member as MemberExpr:
            try check(member)
        case let index as IndexExpr:
            try check(index)
        case let call as MethodCallExpr:
            try check(call)
        case is CastExpr:
            break
        case is InitListExpr:
            throw TranslationError("initializer list is only supported in a declaration", at: expr.location)
        default:
            throw TranslationError("unsupported expression", at: expr.location)
        }
        return expr
    }

    private func check(_ identifier: IdentifierExpr) throws {
        guard let symbol = lookup(identifier.name) else {
            if functionsByName[identifier.name] != nil || Intrinsic.table[identifier.name] != nil {
                throw TranslationError("function '\(identifier.name)' used as a value", at: identifier.location)
            }
            throw TranslationError("unknown identifier '\(identifier.name)'", at: identifier.location)
        }
        identifier.symbol = symbol
        identifier.type = symbol.type
        identifier.isLValue = !symbol.type.isResource
    }

    private func check(_ unary: UnaryExpr) throws {
        unary.operand = try check(unary.operand)
        let type = unary.operand.type.unpacked
        func fail() -> TranslationError {
            TranslationError("operator '\(unary.op)' cannot be applied to '\(type)'", at: unary.location)
        }
        switch unary.op {
        case "-", "+":
            guard type.isNumeric else { throw fail() }
            if type == .bool {
                unary.operand = try coerce(unary.operand, to: .int, "for '\(unary.op)'")
                unary.type = .int
            } else if type.scalarKind == .bool {
                throw fail()
            } else {
                unary.type = type
            }
        case "!":
            if case .vector(.bool, _, _) = type {
                unary.type = type
            } else {
                guard type.isScalar else { throw fail() }
                unary.operand = try coerce(unary.operand, to: .bool, "for '!'")
                unary.type = .bool
            }
        case "~":
            guard type.scalarKind?.isInteger == true, !type.isMatrix else { throw fail() }
            unary.type = type
        case "++", "--":
            guard unary.operand.isLValue, type.isScalar || type.isVector, type.scalarKind != .bool else { throw fail() }
            try requireMutable(unary.operand)
            unary.type = type
        default:
            throw fail()
        }
    }

    /// Types a binary operator, converting the operands in place.
    private func binaryType(op: String, lhs: inout Expr, rhs: inout Expr, at location: SourceLocation) throws -> MSLType {
        let left = lhs.type.unpacked
        let right = rhs.type.unpacked
        func fail() -> TranslationError {
            TranslationError("operator '\(op)' cannot be applied to '\(left)' and '\(right)'", at: location)
        }
        guard left.isNumeric, right.isNumeric else { throw fail() }

        switch op {
        case "&&", "||":
            guard left.isScalar, right.isScalar else { throw fail() }
            lhs = try coerce(lhs, to: .bool, "for '\(op)'")
            rhs = try coerce(rhs, to: .bool, "for '\(op)'")
            return .bool
        case "==", "!=", "<", ">", "<=", ">=":
            guard !left.isMatrix, !right.isMatrix else { throw fail() }
            let common = try commonType(&lhs, &rhs, promoteBool: false, fail: fail)
            let count = common.componentCount ?? 1
            return count == 1 ? .bool : .vector(.bool, count)
        case "+", "-", "*", "/":
            if left.isMatrix || right.isMatrix {
                return try matrixType(op: op, lhs: &lhs, rhs: &rhs, fail: fail)
            }
            return try commonType(&lhs, &rhs, promoteBool: true, fail: fail)
        case "%", "&", "|", "^":
            guard !left.isMatrix, !right.isMatrix else { throw fail() }
            let common = try commonType(&lhs, &rhs, promoteBool: true, fail: fail)
            guard common.scalarKind?.isInteger == true else { throw fail() }
            return common
        case "<<", ">>":
            guard left.scalarKind?.isInteger == true, right.scalarKind?.isInteger == true, !left.isMatrix, !right.isMatrix,
                  right.isScalar || right.componentCount == left.componentCount else { throw fail() }
            return left
        default:
            throw fail()
        }
    }

    /// The usual arithmetic conversions, extended to vectors: two vectors must
    /// already agree, and a scalar beside a vector takes the vector's element type.
    private func commonType(_ lhs: inout Expr, _ rhs: inout Expr, promoteBool: Bool,
                            fail: () -> TranslationError) throws -> MSLType {
        let left = lhs.type.unpacked
        let right = rhs.type.unpacked
        switch (left, right) {
        case (.scalar(let a), .scalar(let b)):
            var kind = a.rank >= b.rank ? a : b
            if promoteBool && kind == .bool { kind = .int }
            lhs = try coerce(lhs, to: .scalar(kind), "in arithmetic")
            rhs = try coerce(rhs, to: .scalar(kind), "in arithmetic")
            return .scalar(kind)
        case (.vector(let a, let n, _), .vector(let b, let m, _)):
            guard a == b, n == m, !(promoteBool && a == .bool) else { throw fail() }
            return left
        case (.vector(let kind, _, _), .scalar):
            guard !(promoteBool && kind == .bool) else { throw fail() }
            rhs = try coerce(rhs, to: .scalar(kind), "in arithmetic")
            return left
        case (.scalar, .vector(let kind, _, _)):
            guard !(promoteBool && kind == .bool) else { throw fail() }
            lhs = try coerce(lhs, to: .scalar(kind), "in arithmetic")
            return right
        default:
            throw fail()
        }
    }

    /// Operators with a matrix on either side. `*` is the linear-algebra
    /// product whenever both sides are matrices or vectors.
    private func matrixType(op: String, lhs: inout Expr, rhs: inout Expr, fail: () -> TranslationError) throws -> MSLType {
        let left = lhs.type.unpacked
        let right = rhs.type.unpacked
        switch (op, left, right) {
        case ("*", .matrix(let c1, let r1), .matrix(let c2, let r2)):
            guard c1 == r2 else { throw fail() }
            return .matrix(columns: c2, rows: r1)
        case ("*", .matrix(let columns, let rows), .vector(.float, let count, _)):
            guard count == columns else { throw fail() }
            return .vector(.float, rows)
        case ("*", .vector(.float, let count, _), .matrix(let columns, let rows)):
            guard count == rows else { throw fail() }
            return .vector(.float, columns)
        case ("*", .matrix, .scalar), ("/", .matrix, .scalar):
            rhs = try coerce(rhs, to: .float, "in arithmetic")
            return left
        case ("*", .scalar, .matrix):
            lhs = try coerce(lhs, to: .float, "in arithmetic")
            return right
        case ("+", .matrix, .matrix), ("-", .matrix, .matrix):
            guard left == right else { throw fail() }
            return left
        default:
            throw fail()
        }
    }

    private func check(_ assign: AssignExpr) throws {
        assign.target = try check(assign.target)
        guard assign.target.isLValue else {
            throw TranslationError("left side of '\(assign.op)' is not assignable", at: assign.location)
        }
        try requireMutable(assign.target)
        let targetType = assign.target.type
        assign.type = targetType
        assign.value = try check(assign.value)
        if assign.op == "=" {
            assign.value = try coerce(assign.value, to: targetType, "in assignment")
            return
        }
        // `a op= b` is `a = a op b`: type the operation, then convert back.
        let op = String(assign.op.dropLast())
        var lhs: Expr = assign.target
        var rhs: Expr = assign.value
        let operationType = try binaryType(op: op, lhs: &lhs, rhs: &rhs, at: assign.location)
        guard operationType.unpacked == targetType.unpacked
            || (operationType.isScalar && targetType.isScalar) else {
            throw TranslationError("cannot convert '\(operationType)' to '\(targetType)' in assignment", at: assign.location)
        }
        assign.value = rhs
        let involvesMatrix = targetType.isMatrix || rhs.type.isMatrix
        let needsExpansion = lhs !== assign.target || operationType.unpacked != targetType.unpacked
            || (op == "*" && involvesMatrix && !rhs.type.isScalar)
        if needsExpansion {
            // The target is written twice in the expansion, so it must be free of side effects.
            try requireNoSideEffects(assign.target, "the target of '\(assign.op)'")
            let operation = BinaryExpr(op: op, lhs: lhs, rhs: rhs, location: assign.location)
            operation.type = operationType
            assign.expandedValue = try coerce(operation, to: targetType, "in assignment")
        }
    }

    private func check(_ ternary: TernaryExpr) throws {
        ternary.condition = try condition(ternary.condition)
        ternary.thenValue = try check(ternary.thenValue)
        ternary.elseValue = try check(ternary.elseValue)
        try requireNoSideEffects(ternary.thenValue, "a branch of '?:'")
        try requireNoSideEffects(ternary.elseValue, "a branch of '?:'")
        let a = ternary.thenValue.type.unpacked
        let b = ternary.elseValue.type.unpacked
        if a == b {
            guard a != .void, !a.isResource else {
                throw TranslationError("'?:' cannot select between values of type '\(a)'", at: ternary.location)
            }
            ternary.type = a
            return
        }
        guard a.isScalar || a.isVector, b.isScalar || b.isVector else {
            throw TranslationError("'?:' branches have different types '\(a)' and '\(b)'", at: ternary.location)
        }
        let fail = { TranslationError("'?:' branches have different types '\(a)' and '\(b)'", at: ternary.location) }
        let common = try commonType(&ternary.thenValue, &ternary.elseValue, promoteBool: false, fail: fail)
        // Unlike an arithmetic operand, a scalar branch must really become the vector.
        ternary.thenValue = try coerce(ternary.thenValue, to: common, "in '?:'")
        ternary.elseValue = try coerce(ternary.elseValue, to: common, "in '?:'")
        ternary.type = common
    }

    private func check(_ call: CallExpr) throws {
        for index in call.arguments.indices { call.arguments[index] = try check(call.arguments[index]) }
        guard let current = currentFunction else {
            throw TranslationError("function call in a constant initializer is not supported", at: call.location)
        }
        if let function = functionsByName[call.callee] {
            if function === current {
                throw TranslationError("recursive call to '\(function.name)'", at: call.location)
            }
            guard call.arguments.count == function.parameters.count else {
                throw TranslationError("'\(function.name)' takes \(function.parameters.count) arguments but \(call.arguments.count) were given",
                                       at: call.location)
            }
            for (index, parameter) in function.parameters.enumerated() {
                let argument = call.arguments[index]
                switch parameter.passing {
                case .value, .constantReference:
                    if parameter.type.isResource {
                        guard argument.type == parameter.type else {
                            throw TranslationError("cannot pass '\(argument.type)' as '\(parameter.type)'", at: argument.location)
                        }
                    } else {
                        call.arguments[index] = try coerce(argument, to: parameter.type, "for parameter '\(parameter.name)'")
                    }
                case .mutableReference:
                    guard argument.isLValue, argument.type.unpacked == parameter.type.unpacked else {
                        throw TranslationError("argument for reference parameter '\(parameter.name)' must be an assignable '\(parameter.type)'",
                                               at: argument.location)
                    }
                    try requireMutable(argument)
                case .devicePointer:
                    guard argument.type == parameter.type else {
                        throw TranslationError("cannot pass '\(argument.type)' as '\(parameter.type)'", at: argument.location)
                    }
                }
            }
            call.function = function
            call.type = function.returnType
            if !current.callees.contains(where: { $0 === function }) { current.callees.append(function) }
            if function.hasSideEffects { current.hasSideEffects = true }
            if current.fragmentOnlyUse == nil { current.fragmentOnlyUse = function.fragmentOnlyUse }
            return
        }
        guard let intrinsic = Intrinsic.table[call.callee] else {
            throw TranslationError("unknown function '\(call.callee)'", at: call.location)
        }
        let signature = try intrinsic.signature(for: call.arguments.map(\.type), at: call.location)
        for index in call.arguments.indices {
            call.arguments[index] = try coerce(call.arguments[index], to: signature.parameters[index], "for '\(intrinsic.name)'")
        }
        call.intrinsic = intrinsic
        call.type = signature.result
        if intrinsic.fragmentOnly && current.fragmentOnlyUse == nil {
            current.fragmentOnlyUse = (intrinsic.name, call.location)
        }
        if case .discard = intrinsic.shape { current.hasSideEffects = true }
    }

    private func check(_ construct: ConstructExpr) throws {
        let target = try resolve(construct.typeSyntax)
        for index in construct.arguments.indices { construct.arguments[index] = try check(construct.arguments[index]) }
        let arguments = construct.arguments.map(\.type)
        func fail() -> TranslationError {
            let list = arguments.map(\.description).joined(separator: ", ")
            return TranslationError("'\(target)' cannot be constructed from (\(list))", at: construct.location)
        }
        construct.type = target
        switch target {
        case .scalar:
            guard arguments.count == 1, arguments[0].isScalar else { throw fail() }
            construct.form = .conversion
        case .vector(_, let count, _):
            if arguments.count == 1, arguments[0].isScalar {
                construct.form = .splat
            } else if arguments.count == 1, arguments[0].componentCount == count {
                construct.form = .conversion
            } else {
                var total = 0
                for argument in arguments {
                    guard let components = argument.componentCount else { throw fail() }
                    total += components
                }
                guard total == count, arguments.count > 1 else { throw fail() }
                construct.form = .components
            }
        case .matrix(let columns, let rows):
            if arguments.count == 1, arguments[0].isScalar {
                construct.arguments[0] = try coerce(construct.arguments[0], to: .float, "for '\(target)'")
                construct.form = .diagonal
            } else if arguments.count == 1, arguments[0] == target {
                construct.form = .conversion
            } else if arguments.count == columns, arguments.allSatisfy({ $0.unpacked == .vector(.float, rows) }) {
                construct.form = .columns
            } else if arguments.count == columns * rows, arguments.allSatisfy({ $0.isScalar }) {
                construct.form = .columns
            } else {
                throw fail()
            }
        default:
            throw TranslationError("unsupported constructor for type '\(target)'", at: construct.location)
        }
    }

    private func check(_ member: MemberExpr) throws {
        member.base = try check(member.base)
        let baseType = member.base.type
        switch baseType {
        case .structure(let name):
            guard let field = structs[name]?.field(named: member.name) else {
                throw TranslationError("no member '\(member.name)' in '\(name)'", at: member.location)
            }
            member.type = field.type
            member.isLValue = member.base.isLValue
        case .vector(let kind, let count, _):
            let sets = ["xyzw", "rgba"]
            var indices: [Int] = []
            let name = member.name
            guard let set = sets.first(where: { set in name.allSatisfy { set.contains($0) } }), (1...4).contains(name.count) else {
                throw TranslationError("invalid swizzle '\(member.name)' on '\(baseType)'", at: member.location)
            }
            for character in name {
                let index = set.distance(from: set.startIndex, to: set.firstIndex(of: character)!)
                guard index < count else {
                    throw TranslationError("swizzle '\(member.name)' is out of range for '\(baseType)'", at: member.location)
                }
                indices.append(index)
            }
            member.swizzle = indices
            member.type = indices.count == 1 ? .scalar(kind) : .vector(kind, indices.count)
            member.isLValue = member.base.isLValue && Set(indices).count == indices.count
        default:
            throw TranslationError("no member '\(member.name)' in type '\(baseType)'", at: member.location)
        }
    }

    private func check(_ index: IndexExpr) throws {
        index.base = try check(index.base)
        index.index = try check(index.index)
        guard index.index.type == .int || index.index.type == .uint else {
            throw TranslationError("index has type '\(index.index.type)', expected an integer", at: index.index.location)
        }
        var bound: Int?
        switch index.base.type {
        case .array(let element, let count):
            index.type = element
            index.isLValue = index.base.isLValue
            bound = count
        case .vector(let kind, let count, _):
            index.type = .scalar(kind)
            index.isLValue = index.base.isLValue
            bound = count
        case .matrix(let columns, let rows):
            index.type = .vector(.float, rows)
            index.isLValue = index.base.isLValue
            bound = columns
        case .pointer(let pointee):
            index.type = pointee
            index.isLValue = false
        default:
            throw TranslationError("type '\(index.base.type)' cannot be indexed", at: index.location)
        }
        if let bound, let literal = index.index as? IntLiteralExpr, literal.value >= UInt64(bound) {
            throw TranslationError("index \(literal.value) is out of range for '\(index.base.type)'", at: index.index.location)
        }
    }

    private func check(_ call: MethodCallExpr) throws {
        call.base = try check(call.base)
        for index in call.arguments.indices { call.arguments[index] = try check(call.arguments[index]) }
        guard case .texture2D(let kind, _) = call.base.type else {
            throw TranslationError("no member function '\(call.method)' on type '\(call.base.type)'", at: call.location)
        }
        guard let method = TextureMethod(rawValue: call.method) else {
            throw TranslationError("unknown texture function '\(call.method)'", at: call.location)
        }
        func optionalLevel(at position: Int) throws {
            guard call.arguments.count <= position + 1 else {
                throw TranslationError("too many arguments to '\(call.method)'", at: call.location)
            }
            if call.arguments.count == position + 1 {
                guard call.arguments[position].type.scalarKind?.isInteger == true, call.arguments[position].type.isScalar else {
                    throw TranslationError("level of detail must be an integer", at: call.arguments[position].location)
                }
                call.arguments[position] = try coerce(call.arguments[position], to: .uint, "for '\(call.method)'")
            }
        }
        switch method {
        case .read:
            guard let coordinate = call.arguments.first, coordinate.type.unpacked == .vector(.uint, 2) else {
                throw TranslationError("'read' takes a uint2 coordinate", at: call.location)
            }
            try optionalLevel(at: 1)
            call.type = .vector(kind, 4)
        case .sample:
            guard case .texture2D(_, .sample) = call.base.type else {
                throw TranslationError("'sample' needs a texture with access::sample", at: call.location)
            }
            guard kind == .float else {
                throw TranslationError("'sample' needs a texture of float", at: call.location)
            }
            guard call.arguments.count == 2, call.arguments[0].type == .sampler else {
                throw TranslationError("'sample' takes a sampler and a float2 coordinate; options are not supported", at: call.location)
            }
            guard call.arguments[1].type.unpacked == .vector(.float, 2) else {
                throw TranslationError("'sample' takes a float2 coordinate", at: call.arguments[1].location)
            }
            // Its level of detail comes from derivatives, which only fragments have.
            if let current = currentFunction, current.fragmentOnlyUse == nil {
                current.fragmentOnlyUse = ("sample", call.location)
            }
            call.type = .vector(kind, 4)
        case .getWidth, .getHeight:
            try optionalLevel(at: 0)
            call.type = .uint
        }
    }

    // MARK: Side effects and constness

    /// HLSL evaluates both sides of `&&`, `||` and `?:`. That only matches
    /// Metal's short-circuit evaluation when the skipped side does nothing.
    private func requireNoSideEffects(_ expr: Expr, _ what: String) throws {
        if let location = sideEffect(in: expr) {
            throw TranslationError("\(what) has a side effect, which HLSL would always evaluate; rewrite it with 'if'", at: location)
        }
    }

    private func sideEffect(in expr: Expr) -> SourceLocation? {
        switch expr {
        case let assign as AssignExpr:
            return assign.location
        case let unary as UnaryExpr:
            if unary.op == "++" || unary.op == "--" { return unary.location }
            return sideEffect(in: unary.operand)
        case let binary as BinaryExpr:
            return sideEffect(in: binary.lhs) ?? sideEffect(in: binary.rhs)
        case let ternary as TernaryExpr:
            return sideEffect(in: ternary.condition) ?? sideEffect(in: ternary.thenValue) ?? sideEffect(in: ternary.elseValue)
        case let comma as CommaExpr:
            return sideEffect(in: comma.lhs) ?? sideEffect(in: comma.rhs)
        case let call as CallExpr:
            if call.function?.hasSideEffects == true { return call.location }
            if let intrinsic = call.intrinsic, case .discard = intrinsic.shape { return call.location }
            return call.arguments.lazy.compactMap { self.sideEffect(in: $0) }.first
        case let construct as ConstructExpr:
            return construct.arguments.lazy.compactMap { self.sideEffect(in: $0) }.first
        case let member as MemberExpr:
            return sideEffect(in: member.base)
        case let index as IndexExpr:
            return sideEffect(in: index.base) ?? sideEffect(in: index.index)
        case let call as MethodCallExpr:
            return sideEffect(in: call.base) ?? call.arguments.lazy.compactMap { self.sideEffect(in: $0) }.first
        case let cast as CastExpr:
            return sideEffect(in: cast.operand)
        default:
            return nil
        }
    }

    private func requireMutable(_ expr: Expr) throws {
        var root = expr
        while true {
            if let member = root as? MemberExpr {
                root = member.base
            } else if let index = root as? IndexExpr {
                root = index.base
            } else {
                break
            }
        }
        if let identifier = root as? IdentifierExpr, let symbol = identifier.symbol, symbol.isConst {
            throw TranslationError("cannot modify constant '\(symbol.name)'", at: expr.location)
        }
    }
}
