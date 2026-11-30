/// Writes one entry point, and everything it reaches, as a complete HLSL shader.
///
/// Conventions (see Docs/shader-translator-spike.md):
/// - A Metal matrix is represented by its transpose, so `M * v` is written
///   `mul(v, M)` and `M[i]` stays `M[i]`.
/// - The Metal function keeps its body as a plain HLSL function named
///   `mtl_<name>`. A generated wrapper with the Metal name does the stage
///   plumbing: semantics, constant buffers, resources.
final class HLSLEmitter {
    private let sema: Sema
    private let entry: FunctionDecl
    private let sourceIdentifiers: Set<String>

    private var localNames: [String: String] = [:]
    private var globalNames: [String: String] = [:]
    private var helpers: [(key: String, text: String)] = []
    private var lines: [String] = []
    private var indent = 0

    init(sema: Sema, entry: FunctionDecl, sourceIdentifiers: Set<String>) {
        self.sema = sema
        self.entry = entry
        self.sourceIdentifiers = sourceIdentifiers
    }

    // MARK: Names

    /// Words fxc will not accept as an identifier, plus HLSL's type names.
    static let keywords: Set<String> = [
        "point", "line", "triangle", "lineadj", "triangleadj", "texture", "in", "out", "inout", "pass", "vector", "matrix",
        "linear", "string", "shared", "interface", "register", "technique", "technique10", "technique11", "compile",
        "snorm", "unorm", "centroid", "uniform", "extern", "volatile", "inline", "typedef", "export", "unsigned", "signed",
        "auto", "catch", "class", "namespace", "template", "try", "goto", "new", "delete", "operator", "public",
        "private", "protected", "friend", "enum", "union", "sizeof", "switch", "case", "default", "mutable", "explicit",
        "virtual", "asm", "asm_fragment", "cbuffer", "tbuffer", "column_major", "row_major", "packoffset",
        "nointerpolation", "noperspective", "stateblock", "stateblock_state", "static_cast", "reinterpret_cast",
        "dynamic_cast", "const_cast", "typename", "using", "throw", "fxgroup", "pixelfragment", "vertexfragment",
        "compile_fragment", "sampler", "sampler1D", "sampler2D", "sampler3D", "samplerCUBE", "sampler_state",
        "SamplerState", "SamplerComparisonState", "Texture1D", "Texture2D", "Texture3D", "TextureCube", "Texture2DMS",
        "Texture2DArray", "texture2D", "Buffer", "RWBuffer", "StructuredBuffer", "RWStructuredBuffer",
        "AppendStructuredBuffer", "ConsumeStructuredBuffer", "ByteAddressBuffer", "RWByteAddressBuffer", "RWTexture2D",
        "InputPatch", "OutputPatch", "PointStream", "LineStream", "TriangleStream", "groupshared", "discard", "NULL",
        "BlendState", "RasterizerState", "DepthStencilState", "DepthStencilView", "RenderTargetView", "PixelShader",
        "VertexShader", "DomainShader", "HullShader", "GeometryShader", "ComputeShader", "decl", "void", "struct",
        "return", "if", "else", "for", "while", "do", "break", "continue", "const", "static", "true", "false",
        // Accepted by fxc as identifiers in some positions, but not worth the risk.
        "sample", "pixel", "half", "double", "dword", "float", "int", "uint", "bool", "precise", "long", "short", "char",
        "this", "min16float", "min10float", "min16int", "min12int", "min16uint", "main",
    ]

    /// HLSL intrinsics. A user function, struct or global with one of these
    /// names would collide with the built-in overloads.
    static let hlslIntrinsics: Set<String> = [
        "abort", "abs", "acos", "all", "any", "asdouble", "asfloat", "asin", "asint", "asuint", "atan", "atan2", "ceil",
        "clamp", "clip", "cos", "cosh", "countbits", "cross", "ddx", "ddx_coarse", "ddx_fine", "ddy", "ddy_coarse",
        "ddy_fine", "degrees", "determinant", "distance", "dot", "dst", "errorf", "exp", "exp2", "f16tof32", "f32tof16",
        "faceforward", "firstbithigh", "firstbitlow", "floor", "fma", "fmod", "frac", "frexp", "fwidth", "isfinite",
        "isinf", "isnan", "ldexp", "length", "lerp", "lit", "log", "log10", "log2", "mad", "max", "min", "modf", "msad4",
        "mul", "noise", "normalize", "pow", "printf", "radians", "rcp", "reflect", "refract", "reversebits", "round",
        "rsqrt", "saturate", "sign", "sin", "sincos", "sinh", "smoothstep", "sqrt", "step", "tan", "tanh", "transpose",
        "trunc",
    ]

    /// Intrinsics the emitter writes under a name Metal does not use. A
    /// Metal local with such a name would hide the call.
    static let emittedOnlyInHLSL: Set<String> = ["mul", "lerp", "frac", "ddx", "ddy", "asfloat", "asuint"]

    private func isHLSLTypeName(_ name: String) -> Bool {
        // `float4`, `int2x2`, `bool3`, ... are types in HLSL even where Metal has no such type.
        var rest = Substring(name)
        for prefix in ["float", "int", "uint", "bool", "half", "double", "dword", "min16float", "min16int", "min16uint"]
            where rest.hasPrefix(prefix) {
            rest = rest.dropFirst(prefix.count)
            return rest.allSatisfy { $0.isNumber || $0 == "x" }
        }
        return false
    }

    private func unique(_ candidate: String) -> String {
        var result = candidate
        while sourceIdentifiers.contains(result) || HLSLEmitter.keywords.contains(result)
            || HLSLEmitter.hlslIntrinsics.contains(result) {
            result += "_"
        }
        return result
    }

    /// The HLSL name of a local, parameter or struct member.
    private func local(_ identifier: String) -> String {
        if let cached = localNames[identifier] { return cached }
        var result = identifier
        if identifier.hasPrefix("mtl_") {
            result = unique("user_" + identifier)
        } else if HLSLEmitter.keywords.contains(identifier) || HLSLEmitter.emittedOnlyInHLSL.contains(identifier)
            || isHLSLTypeName(identifier) {
            result = unique(identifier + "_")
        }
        localNames[identifier] = result
        return result
    }

    /// The HLSL name of a function, struct or global constant.
    private func global(_ identifier: String) -> String {
        if let cached = globalNames[identifier] { return cached }
        var result = local(identifier)
        if result == identifier && HLSLEmitter.hlslIntrinsics.contains(identifier) {
            result = unique(identifier + "_")
        }
        globalNames[identifier] = result
        return result
    }

    private func name(of symbol: Symbol) -> String {
        symbol.kind == .global ? global(symbol.name) : local(symbol.name)
    }

    // MARK: Types

    /// What a buffer element is declared as. A three-component vector takes
    /// 16 bytes in Metal, so it is read as four components.
    private func storageType(_ pointee: MSLType) -> MSLType {
        if case .vector(let kind, 3, packed: false) = pointee { return .vector(kind, 4) }
        return pointee
    }

    private func typeName(_ type: MSLType) -> String {
        switch type {
        case .void: return "void"
        case .scalar(let kind): return kind.rawValue
        case .vector(let kind, let count, _): return "\(kind.rawValue)\(count)"
        case .matrix(let columns, let rows): return "float\(columns)x\(rows)"
        case .array(let element, _): return typeName(element)
        case .structure(let name): return global(name)
        case .texture2D(let kind, _): return "Texture2D<\(kind.rawValue)4>"
        case .sampler: return "SamplerState"
        case .pointer(let pointee): return "StructuredBuffer<\(typeName(storageType(pointee)))>"
        }
    }

    private func arraySuffix(_ type: MSLType) -> String {
        if case .array(let element, let count) = type { return "[\(count)]" + arraySuffix(element) }
        return ""
    }

    private func declarator(_ type: MSLType, _ name: String) -> String {
        "\(typeName(type)) \(name)\(arraySuffix(type))"
    }

    private func zero(_ type: MSLType) -> String {
        switch type {
        case .scalar(.bool): return "false"
        case .scalar(.int): return "0"
        case .scalar(.uint): return "0u"
        case .scalar(.float): return "0.0"
        case .array(let element, let count):
            return "{ " + Array(repeating: zero(element), count: count).joined(separator: ", ") + " }"
        default: return "(\(typeName(type)))0"
        }
    }

    // MARK: Expressions

    private enum Precedence {
        static let comma = 0, assignment = 1, ternary = 2
        static let unary = 13, postfix = 14
        static let binary: [String: Int] = [
            "||": 3, "&&": 4, "|": 5, "^": 6, "&": 7, "==": 8, "!=": 8,
            "<": 9, ">": 9, "<=": 9, ">=": 9, "<<": 10, ">>": 10, "+": 11, "-": 11, "*": 12, "/": 12, "%": 12,
        ]
    }

    private func emit(_ expr: Expr, _ minimum: Int = Precedence.assignment) throws -> String {
        let (text, precedence) = try render(expr)
        return precedence < minimum ? "(\(text))" : text
    }

    private func arguments(_ list: [Expr]) throws -> String {
        try list.map { try emit($0) }.joined(separator: ", ")
    }

    private func render(_ expr: Expr) throws -> (String, Int) {
        switch expr {
        case let literal as IntLiteralExpr:
            return (literal.text + (literal.isUnsigned ? "u" : ""), Precedence.postfix)
        case let literal as FloatLiteralExpr:
            return (literal.text, Precedence.postfix)
        case let literal as BoolLiteralExpr:
            return (literal.value ? "true" : "false", Precedence.postfix)
        case let identifier as IdentifierExpr:
            return (name(of: identifier.symbol!), Precedence.postfix)
        case let unary as UnaryExpr:
            if unary.isPostfix {
                return (try emit(unary.operand, Precedence.postfix) + unary.op, Precedence.postfix)
            }
            var operand = try emit(unary.operand, Precedence.unary)
            // `- -x` must not become `--x`.
            if let first = operand.first, unary.op.last == first { operand = "(\(operand))" }
            return (unary.op + operand, Precedence.unary)
        case let binary as BinaryExpr:
            return try render(binary)
        case let assign as AssignExpr:
            let target = try emit(assign.target, Precedence.unary)
            if let expanded = assign.expandedValue {
                return ("\(target) = \(try emit(expanded))", Precedence.assignment)
            }
            return ("\(target) \(assign.op) \(try emit(assign.value))", Precedence.assignment)
        case let ternary as TernaryExpr:
            let condition = try emit(ternary.condition, Precedence.ternary + 1)
            return ("\(condition) ? \(try emit(ternary.thenValue)) : \(try emit(ternary.elseValue))", Precedence.ternary)
        case let comma as CommaExpr:
            return ("\(try emit(comma.lhs)), \(try emit(comma.rhs))", Precedence.comma)
        case let call as CallExpr:
            return (try render(call), Precedence.postfix)
        case let construct as ConstructExpr:
            return try render(construct)
        case let member as MemberExpr:
            let base = try emit(member.base, Precedence.postfix)
            return ("\(base).\(member.swizzle == nil ? local(member.name) : member.name)", Precedence.postfix)
        case let index as IndexExpr:
            let text = "\(try emit(index.base, Precedence.postfix))[\(try emit(index.index, Precedence.comma))]"
            if case .pointer(let pointee) = index.base.type, storageType(pointee) != pointee {
                return (text + ".xyz", Precedence.postfix)
            }
            return (text, Precedence.postfix)
        case let call as MethodCallExpr:
            return (try render(call), Precedence.postfix)
        case let cast as CastExpr:
            return try render(cast)
        default:
            throw TranslationError("unsupported expression", at: expr.location)
        }
    }

    private func render(_ binary: BinaryExpr) throws -> (String, Int) {
        let left = binary.lhs.type
        let right = binary.rhs.type
        if binary.op == "*", left.isMatrix || right.isMatrix, !left.isScalar, !right.isScalar {
            // Both sides are stored transposed, and (A B)^T = B^T A^T, so the
            // linear-algebra product takes its operands in reverse.
            return ("mul(\(try emit(binary.rhs)), \(try emit(binary.lhs)))", Precedence.postfix)
        }
        let precedence = Precedence.binary[binary.op]!
        // `a && b || c` is correct without parentheses, but nobody reads it that way.
        func operand(_ expr: Expr, _ minimum: Int) throws -> String {
            if binary.op == "||", let inner = expr as? BinaryExpr, inner.op == "&&" { return "(\(try emit(expr)))" }
            return try emit(expr, minimum)
        }
        let lhs = try operand(binary.lhs, precedence)
        let rhs = try operand(binary.rhs, precedence + 1)
        return ("\(lhs) \(binary.op) \(rhs)", precedence)
    }

    private func render(_ call: CallExpr) throws -> String {
        if let function = call.function {
            return "\(functionName(function))(\(try arguments(call.arguments)))"
        }
        let intrinsic = call.intrinsic!
        if case .discard = intrinsic.shape {
            throw TranslationError("'discard_fragment()' must be a statement of its own", at: call.location)
        }
        if intrinsic.needsHelper {
            addHelper(for: intrinsic, type: call.type)
        }
        let text = "\(intrinsic.hlslName)(\(try arguments(call.arguments)))"
        return intrinsic.castsResult ? "\(typeName(call.type))(\(text))" : text
    }

    private func render(_ construct: ConstructExpr) throws -> (String, Int) {
        let type = typeName(construct.type)
        switch construct.form {
        case .conversion:
            if construct.type.isMatrix { return try render(construct.arguments[0]) }
            return ("\(type)(\(try emit(construct.arguments[0])))", Precedence.postfix)
        case .splat:
            // HLSL constructors need every component; a cast replicates a scalar.
            return ("(\(type))\(try emit(construct.arguments[0], Precedence.unary))", Precedence.unary)
        case .components, .columns:
            return ("\(type)(\(try arguments(construct.arguments)))", Precedence.postfix)
        case .diagonal:
            guard case .matrix(let columns, let rows) = construct.type else { fatalError("diagonal of a non-matrix") }
            let helper = "mtl_diagonal_\(type)"
            var cells: [String] = []
            for column in 0..<columns {
                for row in 0..<rows { cells.append(column == row ? "s" : "0.0") }
            }
            addHelper(key: helper, text: "\(type) \(helper)(float s) { return \(type)(\(cells.joined(separator: ", "))); }")
            return ("\(helper)(\(try emit(construct.arguments[0])))", Precedence.postfix)
        }
    }

    private func render(_ call: MethodCallExpr) throws -> String {
        let base = try emit(call.base, Precedence.postfix)
        guard case .texture2D(let kind, _) = call.base.type, let method = TextureMethod(rawValue: call.method) else {
            throw TranslationError("unsupported member function '\(call.method)'", at: call.location)
        }
        switch method {
        case .read:
            let level = call.arguments.count > 1 ? try emit(call.arguments[1]) : "0"
            return "\(base).Load(int3(\(try emit(call.arguments[0])), \(level)))"
        case .sample:
            return "\(base).Sample(\(try emit(call.arguments[0])), \(try emit(call.arguments[1])))"
        case .getWidth, .getHeight:
            let helper = "mtl_\(call.method)_\(kind.rawValue)"
            let result = method == .getWidth ? "width" : "height"
            addHelper(key: helper, text: """
                uint \(helper)(\(typeName(call.base.type)) t, uint level) {
                    uint width; uint height; uint levels;
                    t.GetDimensions(level, width, height, levels);
                    return \(result);
                }
                """)
            let level = call.arguments.isEmpty ? "0u" : try emit(call.arguments[0])
            return "\(helper)(\(base), \(level))"
        }
    }

    /// An implicit Metal conversion, written out.
    private func render(_ cast: CastExpr) throws -> (String, Int) {
        let source = cast.operand.type
        let target = cast.type
        if source.unpacked == target.unpacked { return try render(cast.operand) }
        if case .scalar(let kind) = target {
            if let literal = cast.operand as? IntLiteralExpr, !literal.text.hasPrefix("0x") {
                switch kind {
                case .float: return (literal.text + ".0", Precedence.postfix)
                case .uint: return (literal.text + "u", Precedence.postfix)
                case .int: return (literal.text, Precedence.postfix)
                case .bool: break
                }
            }
            return ("\(kind.rawValue)(\(try emit(cast.operand)))", Precedence.postfix)
        }
        // A scalar widened to a vector.
        return ("(\(typeName(target)))\(try emit(cast.operand, Precedence.unary))", Precedence.unary)
    }

    // MARK: Helpers

    private func addHelper(key: String, text: String) {
        if !helpers.contains(where: { $0.key == key }) { helpers.append((key, text)) }
    }

    private func addHelper(for intrinsic: Intrinsic, type: MSLType) {
        switch intrinsic.name {
        case "copysign":
            // The magnitude of x with the sign bit of y, exact for zeros and infinities.
            let name = typeName(type)
            addHelper(key: "copysign_\(name)", text: """
                \(name) mtl_copysign(\(name) x, \(name) y) {
                    return asfloat((asuint(x) & 0x7fffffffu) | (asuint(y) & 0x80000000u));
                }
                """)
        default:
            fatalError("no helper for \(intrinsic.name)")
        }
    }

    // MARK: Statements

    private func line(_ text: String) {
        lines.append(String(repeating: "    ", count: indent) + text)
    }

    private func isDiscard(_ expr: Expr) -> Bool {
        if let call = expr as? CallExpr, let intrinsic = call.intrinsic, case .discard = intrinsic.shape { return true }
        return false
    }

    private func declaration(_ decl: VarDecl) throws -> String {
        var text = (decl.isConst ? "const " : "") + declarator(decl.type, name(of: decl.symbol!))
        if let initializer = decl.initializer { text += " = " + (try initializerText(initializer)) }
        return text
    }

    private func initializerText(_ expr: Expr) throws -> String {
        guard let list = expr as? InitListExpr else { return try emit(expr) }
        var parts = try list.elements.map { try initializerText($0) }
        // C++ zero-fills the elements an array initializer leaves out; HLSL wants them all.
        if case .array(let element, let count) = list.type {
            while parts.count < count { parts.append(zero(element)) }
        }
        return "{ " + parts.joined(separator: ", ") + " }"
    }

    /// The statements of a body, without its braces.
    private func emitBody(_ statement: Stmt) throws {
        indent += 1
        defer { indent -= 1 }
        if let block = statement as? BlockStmt {
            try emit(block.statements[...])
        } else {
            try emit(statement)
        }
    }

    /// True when control never runs past the statement because every path returns.
    private func alwaysReturns(_ statement: Stmt) -> Bool {
        switch statement {
        case is ReturnStmt:
            return true
        case let block as BlockStmt:
            return block.statements.contains(where: alwaysReturns)
        case let branch as IfStmt:
            guard let elseBranch = branch.elseBranch else { return false }
            return alwaysReturns(branch.thenBranch) && alwaysReturns(elseBranch)
        default:
            return false
        }
    }

    /// A run of statements. An `if` that returns, with more statements after
    /// it, is written as `if … else { the rest }`. It means the same, and it
    /// spares fxc a false "potentially uninitialized variable" warning
    /// (X4000) that it raises when an early return follows a call with `out`
    /// parameters, such as the texture-size query.
    private func emit(_ statements: ArraySlice<Stmt>) throws {
        var index = statements.startIndex
        while index < statements.endIndex {
            let statement = statements[index]
            let rest = statements[(index + 1)...]
            if let branch = statement as? IfStmt, branch.elseBranch == nil, alwaysReturns(branch.thenBranch),
               rest.contains(where: { !($0 is EmptyStmt) }) {
                try emitIf(branch, prefix: "", rest: rest)
                return
            }
            try emit(statement)
            index += 1
        }
    }

    private func emit(_ statement: Stmt) throws {
        switch statement {
        case let block as BlockStmt:
            line("{")
            try emitBody(block)
            line("}")
        case let decl as DeclStmt:
            for variable in decl.declarations { line(try declaration(variable) + ";") }
        case let expr as ExprStmt:
            if isDiscard(expr.expression) {
                line("discard;")
            } else {
                line(try emit(expr.expression, Precedence.comma) + ";")
            }
        case let branch as IfStmt:
            try emitIf(branch, prefix: "", rest: [])
        case let loop as ForStmt:
            // fxc gives a `for` variable the scope of the enclosing block; the
            // extra braces restore C++ scoping.
            let scoped = loop.initializer is DeclStmt
            if scoped {
                line("{")
                indent += 1
            }
            var initializer = ""
            if let decl = loop.initializer as? DeclStmt {
                let first = try declaration(decl.declarations[0])
                let rest = try decl.declarations.dropFirst().map { variable -> String in
                    guard variable.type == decl.declarations[0].type, !variable.isConst else {
                        throw TranslationError("unsupported mixed declaration in 'for'", at: variable.location)
                    }
                    let value = try variable.initializer.map { " = " + (try initializerText($0)) } ?? ""
                    return name(of: variable.symbol!) + value
                }
                initializer = ([first] + rest).joined(separator: ", ")
            } else if let expr = loop.initializer as? ExprStmt {
                initializer = try emit(expr.expression, Precedence.comma)
            }
            let condition = try loop.condition.map { try emit($0, Precedence.comma) } ?? ""
            let step = try loop.step.map { try emit($0, Precedence.comma) } ?? ""
            line("for (\(initializer); \(condition); \(step)) {")
            try emitBody(loop.body)
            line("}")
            if scoped {
                indent -= 1
                line("}")
            }
        case let loop as WhileStmt:
            let condition = try emit(loop.condition, Precedence.comma)
            if loop.isDoWhile {
                line("do {")
                try emitBody(loop.body)
                line("} while (\(condition));")
            } else {
                line("while (\(condition)) {")
                try emitBody(loop.body)
                line("}")
            }
        case let ret as ReturnStmt:
            if let value = ret.value {
                line("return \(try emit(value, Precedence.comma));")
            } else {
                line("return;")
            }
        case let jump as JumpStmt:
            line("\(jump.kind.rawValue);")
        case is EmptyStmt:
            break
        default:
            throw TranslationError("unsupported statement", at: statement.location)
        }
    }

    /// `rest` is non-empty only for an `if` without `else` whose body returns:
    /// the statements that follow it, which become its `else`.
    private func emitIf(_ branch: IfStmt, prefix: String, rest: ArraySlice<Stmt>) throws {
        line("\(prefix)if (\(try emit(branch.condition, Precedence.comma))) {")
        try emitBody(branch.thenBranch)
        if let nested = branch.elseBranch as? IfStmt {
            try emitIf(nested, prefix: "} else ", rest: [])
        } else if let elseBranch = branch.elseBranch {
            line("} else {")
            try emitBody(elseBranch)
            line("}")
        } else if let next = rest.first as? IfStmt,
                  rest.count == 1 || (next.elseBranch == nil && alwaysReturns(next.thenBranch)) {
            // A run of early returns reads best as an `else if` chain.
            try emitIf(next, prefix: "} else ", rest: rest.dropFirst())
        } else if !rest.isEmpty {
            line("} else {")
            indent += 1
            try emit(rest)
            indent -= 1
            line("}")
        } else {
            line("}")
        }
    }

    // MARK: Functions

    private func functionName(_ function: FunctionDecl) -> String {
        function.stage != nil ? "mtl_" + function.name : global(function.name)
    }

    private func emit(_ function: FunctionDecl) throws {
        let parameters = function.parameters.map { parameter -> String in
            let text = declarator(parameter.type, local(parameter.name))
            return parameter.passing == .mutableReference ? "inout " + text : text
        }
        line("\(typeName(function.returnType)) \(functionName(function))(\(parameters.joined(separator: ", "))) {")
        try emitBody(function.body!)
        line("}")
        line("")
    }

    // MARK: Entry point

    func translate() throws -> TranslatedEntryPoint {
        let stage = entry.stage!
        if stage == .vertex, let use = entry.fragmentOnlyUse {
            throw TranslationError("'\(use.name)' is only available in a fragment function, but vertex function '\(entry.name)' reaches it",
                                   at: use.location)
        }

        // Everything the entry point reaches, in definition order (callees first).
        var reached = Set<ObjectIdentifier>()
        func visit(_ function: FunctionDecl) {
            guard reached.insert(ObjectIdentifier(function)).inserted else { return }
            function.callees.forEach(visit)
        }
        visit(entry)
        let functions = sema.functions.filter { reached.contains(ObjectIdentifier($0)) }

        var usedStructs = Set<String>()
        func use(_ type: MSLType) {
            switch type {
            case .structure(let name):
                guard usedStructs.insert(name).inserted else { return }
                sema.structs[name]!.fields.forEach { use($0.type) }
            case .array(let element, _), .pointer(let element):
                use(element)
            default:
                break
            }
        }
        for function in functions { function.usedStructs.forEach { use(.structure($0)) } }

        // Structs.
        for info in sema.structOrder where usedStructs.contains(info.name) {
            line("struct \(global(info.name)) {")
            for field in info.fields { line("    \(declarator(field.type, local(field.name)));") }
            line("};")
            line("")
        }
        // Global constants. All of them: one may be defined in terms of another.
        for decl in sema.globals {
            line("static const \(declarator(decl.type, global(decl.name))) = \(try emit(decl.initializer!));")
        }
        if !sema.globals.isEmpty { line("") }
        for function in functions { try emit(function) }

        let plumbing = try EntryPlumbing(emitter: self, stage: stage)
        lines.append(contentsOf: plumbing.lines)

        var text = [
            "// Translated from Metal Shading Language. \(stage == .vertex ? "Vertex" : "Fragment") function '\(entry.name)'.",
            "// Matrices are the transposes of Metal's: M * v is written mul(v, M).",
            "#pragma pack_matrix(row_major)",
            "",
        ]
        for helper in helpers {
            text.append(contentsOf: helper.text.sourceLines)
            text.append("")
        }
        text.append(contentsOf: lines)
        return TranslatedEntryPoint(name: entry.name, stage: stage, hlslEntryPoint: plumbing.entryName,
                                    hlsl: text.joined(separator: "\n") + "\n", bindings: plumbing.bindings,
                                    inputs: plumbing.inputs, outputs: plumbing.outputs,
                                    pointSizeMember: plumbing.pointSizeMember, pointExpansion: plumbing.pointExpansion,
                                    usesDrawParameters: plumbing.usesDrawParameters)
    }

    // MARK: Stage plumbing

    /// Builds the wrapper that adapts the Metal function's signature to
    /// Direct3D: semantics on inputs and outputs, constant buffers with
    /// Metal's layout, and resources at their registers.
    private struct EntryPlumbing {
        var lines: [String] = []
        var bindings: [ShaderBinding] = []
        var inputs: [StageField] = []
        var outputs: [StageField] = []
        var pointSizeMember: String?
        var pointExpansion: String?
        var usesDrawParameters = false
        var entryName = ""

        private let emitter: HLSLEmitter
        private let stage: ShaderStage
        private var wrapperParameters: [String] = []
        private var prologue: [String] = []
        private var callArguments: [String] = []
        private var usedRegisters = Set<String>()

        private var entry: FunctionDecl { emitter.entry }
        private var sema: Sema { emitter.sema }

        init(emitter: HLSLEmitter, stage: ShaderStage) throws {
            self.emitter = emitter
            self.stage = stage
            entryName = emitter.global(emitter.entry.name)
            for parameter in entry.parameters { try bind(parameter) }
            try finish()
        }

        private func error(_ message: String, at location: SourceLocation) -> TranslationError {
            TranslationError(message, at: location)
        }

        private mutating func claim(register: String, for parameter: ParamDecl) throws {
            guard usedRegisters.insert(register).inserted else {
                throw error("parameter '\(parameter.name)' reuses a binding index already taken in '\(entry.name)'", at: parameter.location)
            }
        }

        private mutating func bind(_ parameter: ParamDecl) throws {
            guard let attribute = parameter.attributes.first else {
                throw error("parameter '\(parameter.name)' of \(stage.rawValue) function '\(entry.name)' has no attribute",
                            at: parameter.location)
            }
            guard parameter.attributes.count == 1 else {
                throw error("parameter '\(parameter.name)' has more than one attribute", at: parameter.attributes[1].location)
            }
            func index() throws -> Int {
                guard let value = attribute.intArgument, value >= 0 else {
                    throw error("attribute '\(attribute.name)' needs one non-negative index", at: attribute.location)
                }
                return value
            }
            let localName = emitter.local(parameter.name)
            switch attribute.name {
            case "stage_in":
                guard case .structure(let structName) = parameter.type, parameter.passing == .value else {
                    throw error("[[stage_in]] parameter '\(parameter.name)' must be a struct passed by value", at: parameter.location)
                }
                try stageInput(parameter, structName: structName)
                callArguments.append(localName)
            case "buffer":
                let slot = try index()
                switch parameter.passing {
                case .constantReference:
                    try constantBuffer(parameter, slot: slot)
                case .devicePointer:
                    try structuredBuffer(parameter, slot: slot)
                default:
                    throw error("[[buffer]] parameter '\(parameter.name)' must be 'constant T &' or 'const device T *'",
                                at: parameter.location)
                }
            case "texture":
                let slot = try index()
                guard case .texture2D(let kind, _) = parameter.type else {
                    throw error("[[texture]] parameter '\(parameter.name)' must be a texture", at: parameter.location)
                }
                guard slot < ShaderTranslator.bufferResourceRegisterBase else {
                    throw error("texture index \(slot) is out of range", at: attribute.location)
                }
                let register = "t\(slot)"
                try claim(register: register, for: parameter)
                let globalName = "mtl_texture\(slot)"
                lines.append("\(emitter.typeName(parameter.type)) \(globalName) : register(\(register));")
                lines.append("")
                bindings.append(ShaderBinding(name: parameter.name, kind: .texture2D(elementType: kind.rawValue),
                                              metalIndex: slot, register: register))
                callArguments.append(globalName)
            case "sampler":
                let slot = try index()
                guard parameter.type == .sampler, parameter.passing == .value else {
                    throw error("[[sampler]] parameter '\(parameter.name)' must be a sampler", at: parameter.location)
                }
                guard slot < ShaderTranslator.samplerSlotCount else {
                    throw error("sampler index \(slot) exceeds Direct3D 11's \(ShaderTranslator.samplerSlotCount) sampler slots",
                                at: attribute.location)
                }
                let register = "s\(slot)"
                try claim(register: register, for: parameter)
                let globalName = "mtl_sampler\(slot)"
                lines.append("SamplerState \(globalName) : register(\(register));")
                lines.append("")
                bindings.append(ShaderBinding(name: parameter.name, kind: .sampler, metalIndex: slot, register: register))
                callArguments.append(globalName)
            case "vertex_id", "instance_id":
                guard stage == .vertex else {
                    throw error("[[\(attribute.name)]] is only valid in a vertex function", at: attribute.location)
                }
                guard parameter.type == .uint || parameter.type == .int, parameter.passing == .value else {
                    throw error("[[\(attribute.name)]] parameter '\(parameter.name)' must be an integer", at: parameter.location)
                }
                let semantic = attribute.name == "vertex_id" ? "SV_VertexID" : "SV_InstanceID"
                let wrapperName = "mtl_\(attribute.name)"
                wrapperParameters.append("uint \(wrapperName) : \(semantic)")
                var value = wrapperName
                if attribute.name == "vertex_id" {
                    // Metal counts vertex ids from the draw's first vertex;
                    // Direct3D's SV_VertexID counts from 0. The Metal layer
                    // binds the first vertex here when it is not 0. An
                    // unbound resource reads as 0.
                    usesDrawParameters = true
                    lines.append("// The draw's first vertex, which Metal's vertex ids count from.")
                    lines.append("ByteAddressBuffer mtl_draw_parameters : register(t\(ShaderTranslator.drawParametersRegister));")
                    lines.append("")
                    value = "(\(wrapperName) + mtl_draw_parameters.Load(0))"
                }
                callArguments.append(parameter.type == .uint ? value : "int(\(value))")
                inputs.append(StageField(name: parameter.name, type: parameter.type.description, semantic: semantic))
            case "front_facing":
                guard stage == .fragment, parameter.type == .bool, parameter.passing == .value else {
                    throw error("[[front_facing]] must be a bool parameter of a fragment function", at: attribute.location)
                }
                wrapperParameters.append("bool mtl_front_facing : SV_IsFrontFace")
                callArguments.append("mtl_front_facing")
                inputs.append(StageField(name: parameter.name, type: "bool", semantic: "SV_IsFrontFace"))
            default:
                throw error("unsupported attribute '\(attribute.name)' on parameter '\(parameter.name)'", at: attribute.location)
            }
        }

        /// A geometry shader that turns each point into a square of its
        /// `[[point_size]]` in pixels, centred on the point, carrying every
        /// varying. `vertexOutput` is the vertex function's output struct,
        /// `varyings` the same without the point size.
        static func pointExpansionShader(vertexOutput: [String], varyings: [String], position: String) -> String {
            func memberName(_ declaration: String) -> String {
                let beforeSemantic = declaration.split(separator: ":")[0]
                return String(beforeSemantic.split(separator: " ").last!)
            }
            var text = [
                "// Expands points to squares of their [[point_size]] in pixels, for the Metal layer.",
                "struct mtl_point_in {",
            ]
            text += vertexOutput.map { "    " + $0 }
            text += ["};", "", "struct mtl_point_out {"]
            text += varyings.map { "    " + $0 }
            text += [
                "};",
                "",
                "cbuffer mtl_point_viewport : register(b0) {",
                "    // One pixel of the viewport in normalized device coordinates.",
                "    float2 mtl_pixel_extent : packoffset(c0);",
                "};",
                "",
                "[maxvertexcount(4)]",
                "void \(ShaderTranslator.pointExpansionEntryPoint)(point mtl_point_in mtl_in[1], inout TriangleStream<mtl_point_out> mtl_stream) {",
                "    mtl_point_out mtl_vertex;",
            ]
            for declaration in varyings {
                let name = memberName(declaration)
                text.append("    mtl_vertex.\(name) = mtl_in[0].\(name);")
            }
            text += [
                "    float4 mtl_center = mtl_in[0].\(position);",
                "    float2 mtl_half = 0.5 * mtl_in[0].mtl_point_size * mtl_pixel_extent * mtl_center.w;",
            ]
            for (x, y) in [("-", ""), ("", ""), ("-", "-"), ("", "-")] {
                text.append("    mtl_vertex.\(position) = mtl_center + float4(\(x)mtl_half.x, \(y)mtl_half.y, 0.0, 0.0);")
                text.append("    mtl_stream.Append(mtl_vertex);")
            }
            text.append("}")
            return text.joined(separator: "\n") + "\n"
        }

        private func requireVarying(_ field: StructField) throws {
            guard field.type.isScalar || field.type.isVector, field.type.scalarKind != .bool else {
                throw error("member '\(field.name)' of type '\(field.type)' cannot cross a stage boundary", at: field.location)
            }
        }

        private func interpolation(_ field: StructField) -> String {
            field.attribute("flat") != nil || field.type.scalarKind != .float ? "nointerpolation " : ""
        }

        private mutating func stageInput(_ parameter: ParamDecl, structName: String) throws {
            let info = sema.structs[structName]!
            let localName = emitter.local(parameter.name)
            let stageStruct = "mtl_\(entry.name)_in"
            var members: [String] = []
            var position: String?
            var texcoord = 0
            prologue.append("\(emitter.global(structName)) \(localName);")
            for field in info.fields {
                let fieldName = emitter.local(field.name)
                if stage == .vertex {
                    guard let attribute = field.attribute("attribute"), let slot = attribute.intArgument, slot >= 0 else {
                        throw error("member '\(field.name)' of vertex input '\(structName)' needs [[attribute(n)]]", at: field.location)
                    }
                    try requireVarying(field)
                    let semantic = "ATTRIBUTE\(slot)"
                    members.append("\(emitter.declarator(field.type, fieldName)) : \(semantic);")
                    prologue.append("\(localName).\(fieldName) = mtl_in.\(fieldName);")
                    inputs.append(StageField(name: field.name, type: field.type.description, semantic: semantic))
                    continue
                }
                for attribute in field.attributes where attribute.name == "attribute" || attribute.name == "color" {
                    throw error("attribute '\(attribute.name)' is not valid on fragment input member '\(field.name)'", at: attribute.location)
                }
                if field.attribute("position") != nil {
                    guard field.type == .vector(.float, 4) else {
                        throw error("[[position]] member '\(field.name)' must be float4", at: field.location)
                    }
                    position = "float4 \(fieldName) : SV_Position;"
                    // Metal hands a fragment 1/w in position.w; Direct3D hands it w.
                    prologue.append("\(localName).\(fieldName) = float4(mtl_in.\(fieldName).xyz, 1.0 / mtl_in.\(fieldName).w);")
                    inputs.append(StageField(name: field.name, type: "float4", semantic: "SV_Position"))
                } else if field.attribute("point_size") != nil {
                    // Not an input: Metal does not pass the point size on.
                    prologue.append("\(localName).\(fieldName) = \(emitter.zero(field.type));")
                } else {
                    try requireVarying(field)
                    let semantic = "TEXCOORD\(texcoord)"
                    texcoord += 1
                    members.append("\(interpolation(field))\(emitter.declarator(field.type, fieldName)) : \(semantic);")
                    prologue.append("\(localName).\(fieldName) = mtl_in.\(fieldName);")
                    inputs.append(StageField(name: field.name, type: field.type.description, semantic: semantic))
                }
            }
            // SV_Position goes last in both stages, so that a fragment input
            // which leaves members out still lines up register for register.
            if let position { members.append(position) }
            lines.append("struct \(stageStruct) {")
            lines.append(contentsOf: members.map { "    " + $0 })
            lines.append("};")
            lines.append("")
            wrapperParameters.append("\(stageStruct) mtl_in")
        }

        /// `constant T &` with `[[buffer(n)]]`: a cbuffer whose members sit at Metal's offsets.
        private mutating func constantBuffer(_ parameter: ParamDecl, slot: Int) throws {
            guard slot < ShaderTranslator.constantBufferSlotCount else {
                throw error("buffer index \(slot) exceeds Direct3D 11's \(ShaderTranslator.constantBufferSlotCount) constant-buffer slots",
                            at: parameter.location)
            }
            let register = "b\(slot)"
            try claim(register: register, for: parameter)
            let layout = try sema.layouts.layout(of: parameter.type, at: parameter.location)
            let localName = emitter.local(parameter.name)
            var leaves: [(path: [String], type: MSLType, offset: Int)] = []

            func collect(_ type: MSLType, path: [String], offset: Int, at location: SourceLocation) throws {
                let label = path.isEmpty ? parameter.name : path.joined(separator: ".")
                func unsupported(_ why: String) -> TranslationError {
                    error("'\(label)' of type '\(type)' cannot be placed in a Direct3D constant buffer: \(why)", at: location)
                }
                switch type {
                case .structure(let name):
                    let structLayout = try sema.layouts.layout(ofStruct: name, at: location)
                    for (field, member) in zip(sema.structs[name]!.fields, structLayout.members) {
                        try collect(field.type, path: path + [field.name], offset: offset + member.offset, at: field.location)
                    }
                    return
                case .scalar(let kind):
                    if kind == .bool { throw unsupported("a Metal bool is one byte, an HLSL bool is four") }
                case .vector(let kind, let count, _):
                    if kind == .bool { throw unsupported("a Metal bool is one byte, an HLSL bool is four") }
                    if offset % 16 + 4 * count > 16 { throw unsupported("it would straddle a 16-byte row") }
                case .matrix(_, let rows):
                    if rows == 2 { throw unsupported("its columns are 8 bytes apart in Metal and 16 in HLSL") }
                case .array(let element, _):
                    let inner = try sema.layouts.sizeAndAlignment(of: element, at: location)
                    switch element {
                    case .vector(let kind, _, _) where kind != .bool && inner.size % 16 == 0: break
                    case .matrix(_, let rows) where rows > 2: break
                    default: throw unsupported("HLSL starts every array element on a 16-byte row")
                    }
                default:
                    throw unsupported("unsupported member type")
                }
                if offset % 4 != 0 { throw unsupported("it is not aligned to four bytes") }
                leaves.append((path, type, offset))
            }
            try collect(parameter.type, path: [], offset: 0, at: parameter.location)

            var usedNames = Set<String>()
            var members: [String] = []
            var assignments: [String] = []
            for (number, leaf) in leaves.enumerated() {
                var memberName = "mtl_b\(slot)_" + (leaf.path.isEmpty ? parameter.name : leaf.path.joined(separator: "_"))
                if !usedNames.insert(memberName).inserted {
                    memberName += "_\(number)"
                    usedNames.insert(memberName)
                }
                let component = ["", ".y", ".z", ".w"][leaf.offset % 16 / 4]
                let isMatrix: Bool
                if case .array(let element, _) = leaf.type { isMatrix = element.isMatrix } else { isMatrix = leaf.type.isMatrix }
                members.append("\(isMatrix ? "row_major " : "")\(emitter.declarator(leaf.type, memberName)) : packoffset(c\(leaf.offset / 16)\(component));")
                if leaf.path.isEmpty {
                    callArguments.append(memberName)
                } else {
                    assignments.append("\(localName).\(leaf.path.map { emitter.local($0) }.joined(separator: ".")) = \(memberName);")
                }
            }
            if case .structure(let name) = parameter.type {
                prologue.append("\(emitter.global(name)) \(localName);")
                prologue.append(contentsOf: assignments)
                callArguments.append(localName)
            }
            lines.append("// Metal buffer(\(slot)) '\(parameter.name)': \(layout.typeName), \(layout.size) bytes.")
            lines.append("cbuffer mtl_cbuffer\(slot) : register(\(register)) {")
            lines.append(contentsOf: members.map { "    " + $0 })
            lines.append("};")
            lines.append("")
            bindings.append(ShaderBinding(name: parameter.name, kind: .constantBuffer(layout), metalIndex: slot, register: register))
        }

        /// `const device T *` with `[[buffer(n)]]`: indexed by the shader, so a shader resource.
        private mutating func structuredBuffer(_ parameter: ParamDecl, slot: Int) throws {
            guard case .pointer(let pointee) = parameter.type else { fatalError("device pointer without a pointee") }
            let registerNumber = ShaderTranslator.bufferResourceRegisterBase + slot
            guard registerNumber < 128 else {
                throw error("buffer index \(slot) is out of range for a shader resource", at: parameter.location)
            }
            switch pointee {
            case .scalar(let kind) where kind != .bool: break
            case .vector(let kind, _, _) where kind != .bool: break
            default:
                throw error("unsupported element type '\(pointee)' for buffer '\(parameter.name)'; only numeric scalars and vectors can be read through a pointer",
                            at: parameter.location)
            }
            let register = "t\(registerNumber)"
            try claim(register: register, for: parameter)
            let layout = try sema.layouts.layout(of: pointee, at: parameter.location)
            let globalName = "mtl_buffer\(slot)"
            lines.append("// Metal buffer(\(slot)) '\(parameter.name)': \(pointee) elements, \(layout.size) bytes each.")
            lines.append("\(emitter.typeName(parameter.type)) \(globalName) : register(\(register));")
            lines.append("")
            bindings.append(ShaderBinding(name: parameter.name,
                                          kind: .structuredBuffer(elementType: pointee.description, stride: layout.size),
                                          metalIndex: slot, register: register))
            callArguments.append(globalName)
        }

        private mutating func finish() throws {
            let call = "\(emitter.functionName(entry))(\(callArguments.joined(separator: ", ")))"
            let parameters = wrapperParameters.joined(separator: ", ")
            var body = prologue
            var signature: String

            switch (stage, entry.returnType) {
            case (.vertex, .structure(let structName)):
                let info = sema.structs[structName]!
                let stageStruct = "mtl_\(entry.name)_out"
                var members: [String] = []
                var position: String?
                var positionField = ""
                var copies: [String] = []
                var texcoord = 0
                for field in info.fields {
                    let fieldName = emitter.local(field.name)
                    for attribute in field.attributes where attribute.name == "attribute" || attribute.name == "color" {
                        throw error("attribute '\(attribute.name)' is not valid on vertex output member '\(field.name)'", at: attribute.location)
                    }
                    if field.attribute("position") != nil {
                        guard field.type == .vector(.float, 4), position == nil else {
                            throw error("a vertex output needs exactly one float4 [[position]] member", at: field.location)
                        }
                        position = "float4 \(fieldName) : SV_Position;"
                        positionField = fieldName
                        outputs.append(StageField(name: field.name, type: "float4", semantic: "SV_Position"))
                    } else if field.attribute("point_size") != nil {
                        // Direct3D 11 has no point size. It travels after the
                        // position, where no fragment input reaches it, to the
                        // geometry shader that expands points to squares.
                        guard field.type == .float, pointSizeMember == nil else {
                            throw error("a vertex output may have one float [[point_size]] member", at: field.location)
                        }
                        pointSizeMember = field.name
                        copies.append("mtl_out.mtl_point_size = mtl_result.\(fieldName);")
                        continue
                    } else {
                        try requireVarying(field)
                        let semantic = "TEXCOORD\(texcoord)"
                        texcoord += 1
                        members.append("\(interpolation(field))\(emitter.declarator(field.type, fieldName)) : \(semantic);")
                        outputs.append(StageField(name: field.name, type: field.type.description, semantic: semantic))
                    }
                    copies.append("mtl_out.\(fieldName) = mtl_result.\(fieldName);")
                }
                guard let position else {
                    throw error("vertex function '\(entry.name)' returns '\(structName)', which has no [[position]] member", at: entry.location)
                }
                members.append(position)
                let varyings = members
                if pointSizeMember != nil { members.append("float mtl_point_size : PSIZE;") }
                lines.append("struct \(stageStruct) {")
                lines.append(contentsOf: members.map { "    " + $0 })
                lines.append("};")
                lines.append("")
                if pointSizeMember != nil {
                    pointExpansion = Self.pointExpansionShader(vertexOutput: members, varyings: varyings, position: positionField)
                }
                signature = "\(stageStruct) \(entryName)(\(parameters))"
                body.append("\(emitter.global(structName)) mtl_result = \(call);")
                body.append("\(stageStruct) mtl_out;")
                body.append(contentsOf: copies)
                body.append("return mtl_out;")
            case (.vertex, _):
                throw error("vertex function '\(entry.name)' must return a struct with a [[position]] member", at: entry.location)
            case (.fragment, .void):
                signature = "void \(entryName)(\(parameters))"
                body.append("\(call);")
            case (.fragment, .structure(let structName)):
                let info = sema.structs[structName]!
                let stageStruct = "mtl_\(entry.name)_out"
                var members: [String] = []
                var copies: [String] = []
                for field in info.fields {
                    guard let attribute = field.attribute("color"), let slot = attribute.intArgument, (0..<8).contains(slot) else {
                        throw error("member '\(field.name)' of fragment output '\(structName)' needs [[color(n)]]", at: field.location)
                    }
                    try requireVarying(field)
                    let fieldName = emitter.local(field.name)
                    members.append("\(emitter.declarator(field.type, fieldName)) : SV_Target\(slot);")
                    outputs.append(StageField(name: field.name, type: field.type.description, semantic: "SV_Target\(slot)"))
                    copies.append("mtl_out.\(fieldName) = mtl_result.\(fieldName);")
                }
                lines.append("struct \(stageStruct) {")
                lines.append(contentsOf: members.map { "    " + $0 })
                lines.append("};")
                lines.append("")
                signature = "\(stageStruct) \(entryName)(\(parameters))"
                body.append("\(emitter.global(structName)) mtl_result = \(call);")
                body.append("\(stageStruct) mtl_out;")
                body.append(contentsOf: copies)
                body.append("return mtl_out;")
            case (.fragment, let type):
                guard type.isScalar || type.isVector, type.scalarKind != .bool else {
                    throw error("fragment function '\(entry.name)' cannot return '\(type)'", at: entry.location)
                }
                signature = "\(emitter.typeName(type)) \(entryName)(\(parameters)) : SV_Target0"
                outputs.append(StageField(name: "", type: type.description, semantic: "SV_Target0"))
                body.append("return \(call);")
            }
            lines.append(signature + " {")
            lines.append(contentsOf: body.map { "    " + $0 })
            lines.append("}")
        }
    }
}
