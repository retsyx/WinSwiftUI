/// Recursive-descent parser for the C-like subset of Metal Shading Language.
struct Parser {
    private let tokens: [Token]
    private var position = 0
    /// Struct names seen so far; with the built-in names they decide whether
    /// a statement starts a declaration.
    private var structNames: Set<String> = []

    init(tokens: [Token]) {
        self.tokens = tokens
    }

    static func parse(_ source: String) throws -> TranslationUnit {
        var parser = Parser(tokens: try Lexer.tokenize(source))
        return try parser.translationUnit()
    }

    // MARK: Token helpers

    private var token: Token { tokens[position] }

    private func peek(_ offset: Int = 1) -> Token {
        tokens[min(position + offset, tokens.count - 1)]
    }

    private mutating func advance() {
        if position < tokens.count - 1 { position += 1 }
    }

    private func isPunctuator(_ text: String, at offset: Int = 0) -> Bool {
        peek(offset).kind == .punctuator(text)
    }

    private func isIdentifier(_ text: String, at offset: Int = 0) -> Bool {
        peek(offset).kind == .identifier(text)
    }

    private mutating func accept(_ punctuator: String) -> Bool {
        if isPunctuator(punctuator) {
            advance()
            return true
        }
        return false
    }

    private mutating func expect(_ punctuator: String) throws {
        guard accept(punctuator) else {
            throw TranslationError("expected '\(punctuator)' but found '\(token.text)'", at: token.location)
        }
    }

    private mutating func identifier(_ what: String) throws -> (String, SourceLocation) {
        guard case .identifier(let name) = token.kind else {
            throw TranslationError("expected \(what) but found '\(token.text)'", at: token.location)
        }
        if Parser.reservedWords.contains(name) {
            throw TranslationError("expected \(what) but found keyword '\(name)'", at: token.location)
        }
        let location = token.location
        advance()
        return (name, location)
    }

    private static let reservedWords: Set<String> = [
        "struct", "if", "else", "for", "while", "do", "return", "break", "continue", "const", "constant", "static",
        "true", "false", "using", "namespace", "typedef", "enum", "class", "switch", "case", "default", "goto",
    ]

    private static let unsupportedStatements: Set<String> = ["switch", "goto", "typedef", "enum", "class", "union", "template"]

    private func isTypeName(_ name: String) -> Bool {
        structNames.contains(name) || MSLType.builtin(named: name) != nil || name == "texture2d"
    }

    /// True for `half4`, `double`, `texture3d` and the like: Metal type names
    /// outside the subset, as opposed to an unknown function.
    private func isKnownUnsupportedTypeName(_ name: String) -> Bool {
        var base = Substring(name)
        while let last = base.last, last.isNumber || last == "x" { base = base.dropLast() }
        return MSLType.knownUnsupportedNames.contains(String(base)) || MSLType.knownUnsupportedNames.contains(name)
    }

    // MARK: Top level

    mutating func translationUnit() throws -> TranslationUnit {
        var unit = TranslationUnit()
        while token.kind != .endOfFile {
            if accept(";") { continue }
            if isIdentifier("using") {
                try usingDirective()
            } else if isIdentifier("struct") {
                unit.declarations.append(.structure(try structDeclaration()))
            } else {
                try functionOrGlobal(into: &unit)
            }
        }
        return unit
    }

    private mutating func usingDirective() throws {
        let start = token.location
        advance()
        guard isIdentifier("namespace"), isIdentifier("metal", at: 1) else {
            throw TranslationError("unsupported using declaration; only 'using namespace metal;' is accepted", at: start)
        }
        advance()
        advance()
        try expect(";")
    }

    private mutating func structDeclaration() throws -> StructDecl {
        let start = token.location
        advance()
        let (name, nameLocation) = try identifier("a struct name")
        if isTypeName(name) { throw TranslationError("redefinition of type '\(name)'", at: nameLocation) }
        try expect("{")
        var members: [MemberDecl] = []
        while !isPunctuator("}") {
            if token.kind == .endOfFile { throw TranslationError("unterminated struct '\(name)'", at: start) }
            let type = try typeSyntax()
            repeat {
                let (memberName, memberLocation) = try identifier("a member name")
                let sizes = try arraySizes()
                let attributes = try self.attributes()
                members.append(MemberDecl(name: memberName, typeSyntax: type, arraySizes: sizes, attributes: attributes,
                                          location: memberLocation))
            } while accept(",")
            try expect(";")
        }
        try expect("}")
        try expect(";")
        structNames.insert(name)
        return StructDecl(name: name, members: members, location: start)
    }

    private mutating func functionOrGlobal(into unit: inout TranslationUnit) throws {
        let start = token.location
        var stage: ShaderStage?
        var isConstant = false
        qualifiers: while case .identifier(let word) = token.kind {
            switch word {
            case "vertex": stage = .vertex
            case "fragment": stage = .fragment
            case "kernel": throw TranslationError("unsupported function kind 'kernel'", at: token.location)
            case "static", "inline": break
            case "constant", "const", "constexpr": isConstant = true
            default: break qualifiers
            }
            advance()
        }
        let type = try typeSyntax()
        let (name, nameLocation) = try identifier("a name")

        if isPunctuator("(") {
            if isConstant { throw TranslationError("unexpected 'const' on function '\(name)'", at: start) }
            advance()
            var parameters: [ParamDecl] = []
            if !isPunctuator(")") {
                repeat { parameters.append(try parameter()) } while accept(",")
            }
            try expect(")")
            let attributes = try self.attributes()
            var body: BlockStmt?
            if !accept(";") { body = try block() }
            unit.declarations.append(.function(FunctionDecl(name: name, stage: stage, returnTypeSyntax: type,
                                                            parameters: parameters, body: body, attributes: attributes,
                                                            location: nameLocation)))
            return
        }

        guard stage == nil else {
            throw TranslationError("'\(stage!.rawValue)' applies only to functions", at: start)
        }
        guard isConstant else {
            throw TranslationError("global variable '\(name)' must be declared 'constant' or 'const'", at: nameLocation)
        }
        var declarators = [try declarator(type: type, name: name, location: nameLocation, isConst: true)]
        while accept(",") {
            let (next, nextLocation) = try identifier("a name")
            declarators.append(try declarator(type: type, name: next, location: nextLocation, isConst: true))
        }
        try expect(";")
        unit.declarations.append(contentsOf: declarators.map { .global($0) })
    }

    private mutating func parameter() throws -> ParamDecl {
        var qualifiers: [String] = []
        func isQualifier(_ word: String) -> Bool { ["const", "constant", "device", "thread"].contains(word) }
        while case .identifier(let word) = token.kind, isQualifier(word) {
            qualifiers.append(word)
            advance()
        }
        let type = try typeSyntax()
        while case .identifier(let word) = token.kind, isQualifier(word) {
            qualifiers.append(word)
            advance()
        }
        var isPointer = false
        var isReference = false
        if accept("*") { isPointer = true } else if accept("&") { isReference = true }
        let (name, location) = try identifier("a parameter name")
        if isPunctuator("["), !isPunctuator("[", at: 1) {
            throw TranslationError("unsupported array parameter '\(name)'", at: location)
        }
        let attributes = try self.attributes()
        return ParamDecl(name: name, typeSyntax: type, qualifiers: qualifiers, isPointer: isPointer,
                         isReference: isReference, attributes: attributes, location: location)
    }

    /// A type name, with template arguments for textures.
    private mutating func typeSyntax() throws -> TypeSyntax {
        guard case .identifier(let name) = token.kind else {
            throw TranslationError("expected a type but found '\(token.text)'", at: token.location)
        }
        let location = token.location
        guard isTypeName(name) else {
            throw TranslationError("unknown type '\(name)'", at: location)
        }
        advance()
        var arguments: [String] = []
        if name == "texture2d" {
            try expect("<")
            var current = ""
            while !isPunctuator(">") {
                if token.kind == .endOfFile { throw TranslationError("unterminated template argument list", at: location) }
                if accept(",") {
                    arguments.append(current)
                    current = ""
                } else {
                    current += token.text
                    advance()
                }
            }
            arguments.append(current)
            try expect(">")
        }
        return TypeSyntax(name: name, templateArguments: arguments, location: location)
    }

    private mutating func arraySizes() throws -> [Expr] {
        var sizes: [Expr] = []
        while isPunctuator("["), !isPunctuator("[", at: 1) {
            advance()
            sizes.append(try expression())
            try expect("]")
        }
        return sizes
    }

    /// Zero or more `[[name]]`, `[[name(arguments)]]` groups.
    private mutating func attributes() throws -> [Attribute] {
        var result: [Attribute] = []
        while isPunctuator("["), isPunctuator("[", at: 1) {
            advance()
            advance()
            repeat {
                let location = token.location
                guard case .identifier(let name) = token.kind else {
                    throw TranslationError("expected an attribute name but found '\(token.text)'", at: location)
                }
                advance()
                var arguments: [String] = []
                if accept("(") {
                    while !isPunctuator(")") {
                        if token.kind == .endOfFile { throw TranslationError("unterminated attribute", at: location) }
                        if !accept(",") {
                            arguments.append(token.text)
                            advance()
                        }
                    }
                    try expect(")")
                }
                result.append(Attribute(name: name, arguments: arguments, location: location))
            } while accept(",")
            try expect("]")
            try expect("]")
        }
        return result
    }

    private mutating func declarator(type: TypeSyntax, name: String, location: SourceLocation, isConst: Bool) throws -> VarDecl {
        let sizes = try arraySizes()
        var initializer: Expr?
        if accept("=") {
            initializer = isPunctuator("{") ? try initializerList() : try assignment()
        }
        return VarDecl(name: name, typeSyntax: type, arraySizes: sizes, initializer: initializer, isConst: isConst,
                       location: location)
    }

    private mutating func initializerList() throws -> Expr {
        let start = token.location
        try expect("{")
        var elements: [Expr] = []
        while !isPunctuator("}") {
            elements.append(isPunctuator("{") ? try initializerList() : try assignment())
            if !accept(",") { break }
        }
        try expect("}")
        return InitListExpr(elements: elements, location: start)
    }

    // MARK: Statements

    private mutating func block() throws -> BlockStmt {
        let start = token.location
        try expect("{")
        var statements: [Stmt] = []
        while !isPunctuator("}") {
            if token.kind == .endOfFile { throw TranslationError("unterminated block", at: start) }
            statements.append(try statement())
        }
        try expect("}")
        return BlockStmt(statements: statements, location: start)
    }

    private func startsDeclaration() -> Bool {
        guard case .identifier(let name) = token.kind else { return false }
        if name == "const" || name == "constant" || name == "static" { return true }
        if Parser.reservedWords.contains(name) { return false }
        switch peek().kind {
        case .identifier:
            // `Type name`: a declaration whether or not the type is known. An
            // unknown one is reported as such by `typeSyntax()`.
            return true
        case .punctuator("&"), .punctuator("*"):
            // `float &r`: a declaration this subset refuses. `a * b` with `a`
            // not a type stays an expression.
            return isTypeName(name)
        default:
            return false
        }
    }

    private mutating func statement() throws -> Stmt {
        let start = token.location
        if isPunctuator("{") { return try block() }
        if accept(";") { return EmptyStmt(location: start) }

        if case .identifier(let word) = token.kind {
            switch word {
            case "if":
                advance()
                try expect("(")
                let condition = try expression()
                try expect(")")
                let thenBranch = try statement()
                var elseBranch: Stmt?
                if isIdentifier("else") {
                    advance()
                    elseBranch = try statement()
                }
                return IfStmt(condition: condition, thenBranch: thenBranch, elseBranch: elseBranch, location: start)
            case "for":
                advance()
                try expect("(")
                var initializer: Stmt?
                if !accept(";") {
                    if startsDeclaration() {
                        initializer = try declarationStatement()
                    } else {
                        initializer = ExprStmt(expression: try expression())
                        try expect(";")
                    }
                }
                var condition: Expr?
                if !isPunctuator(";") { condition = try expression() }
                try expect(";")
                var step: Expr?
                if !isPunctuator(")") { step = try expression() }
                try expect(")")
                let body = try statement()
                return ForStmt(initializer: initializer, condition: condition, step: step, body: body, location: start)
            case "while":
                advance()
                try expect("(")
                let condition = try expression()
                try expect(")")
                let body = try statement()
                return WhileStmt(condition: condition, body: body, isDoWhile: false, location: start)
            case "do":
                advance()
                let body = try statement()
                guard isIdentifier("while") else {
                    throw TranslationError("expected 'while' after 'do' body", at: token.location)
                }
                advance()
                try expect("(")
                let condition = try expression()
                try expect(")")
                try expect(";")
                return WhileStmt(condition: condition, body: body, isDoWhile: true, location: start)
            case "return":
                advance()
                var value: Expr?
                if !isPunctuator(";") { value = try expression() }
                try expect(";")
                return ReturnStmt(value: value, location: start)
            case "break", "continue":
                advance()
                try expect(";")
                return JumpStmt(kind: word == "break" ? .break : .continue, location: start)
            default:
                if Parser.unsupportedStatements.contains(word) {
                    throw TranslationError("unsupported statement '\(word)'", at: start)
                }
            }
        }
        if startsDeclaration() { return try declarationStatement() }
        let value = try expression()
        try expect(";")
        return ExprStmt(expression: value)
    }

    private mutating func declarationStatement() throws -> Stmt {
        let start = token.location
        var isConst = false
        while case .identifier(let word) = token.kind, ["const", "constant", "static"].contains(word) {
            if word == "static" { throw TranslationError("unsupported 'static' local variable", at: token.location) }
            isConst = true
            advance()
        }
        let type = try typeSyntax()
        if isPunctuator("&") || isPunctuator("*") {
            throw TranslationError("unsupported local reference or pointer declaration", at: token.location)
        }
        var declarations: [VarDecl] = []
        repeat {
            let (name, location) = try identifier("a variable name")
            declarations.append(try declarator(type: type, name: name, location: location, isConst: isConst))
        } while accept(",")
        try expect(";")
        return DeclStmt(declarations: declarations, location: start)
    }

    // MARK: Expressions

    /// A full expression, including the comma operator.
    mutating func expression() throws -> Expr {
        var result = try assignment()
        while isPunctuator(",") {
            let location = token.location
            advance()
            result = CommaExpr(lhs: result, rhs: try assignment(), location: location)
        }
        return result
    }

    private static let assignmentOperators: Set<String> = ["=", "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "<<=", ">>="]

    private mutating func assignment() throws -> Expr {
        let target = try ternary()
        if case .punctuator(let op) = token.kind, Parser.assignmentOperators.contains(op) {
            let location = token.location
            advance()
            let value = try assignment()
            return AssignExpr(op: op, target: target, value: value, location: location)
        }
        return target
    }

    private mutating func ternary() throws -> Expr {
        let condition = try binary(minimumPrecedence: 1)
        guard isPunctuator("?") else { return condition }
        let location = token.location
        advance()
        let thenValue = try assignment()
        try expect(":")
        let elseValue = try assignment()
        return TernaryExpr(condition: condition, thenValue: thenValue, elseValue: elseValue, location: location)
    }

    private static let precedence: [String: Int] = [
        "||": 1, "&&": 2, "|": 3, "^": 4, "&": 5, "==": 6, "!=": 6,
        "<": 7, ">": 7, "<=": 7, ">=": 7, "<<": 8, ">>": 8, "+": 9, "-": 9, "*": 10, "/": 10, "%": 10,
    ]

    private mutating func binary(minimumPrecedence: Int) throws -> Expr {
        var lhs = try unary()
        while case .punctuator(let op) = token.kind, let level = Parser.precedence[op], level >= minimumPrecedence {
            let location = token.location
            advance()
            let rhs = try binary(minimumPrecedence: level + 1)
            lhs = BinaryExpr(op: op, lhs: lhs, rhs: rhs, location: location)
        }
        return lhs
    }

    private mutating func unary() throws -> Expr {
        let location = token.location
        if case .punctuator(let op) = token.kind {
            switch op {
            case "+", "-", "!", "~", "++", "--":
                advance()
                return UnaryExpr(op: op, operand: try unary(), isPostfix: false, location: location)
            case "*", "&":
                throw TranslationError("unsupported pointer operator '\(op)'", at: location)
            case "(":
                // A C-style cast: `(float)x`.
                if case .identifier(let name) = peek().kind, isTypeName(name), isPunctuator(")", at: 2) {
                    advance()
                    let type = try typeSyntax()
                    try expect(")")
                    return ConstructExpr(typeSyntax: type, arguments: [try unary()], location: location)
                }
            default:
                break
            }
        }
        return try postfix()
    }

    private mutating func postfix() throws -> Expr {
        var result = try primary()
        while true {
            let location = token.location
            if accept("[") {
                let index = try expression()
                try expect("]")
                result = IndexExpr(base: result, index: index, location: location)
            } else if accept(".") {
                guard case .identifier(let name) = token.kind else {
                    throw TranslationError("expected a member name but found '\(token.text)'", at: token.location)
                }
                advance()
                if isPunctuator("(") {
                    result = MethodCallExpr(base: result, method: name, arguments: try callArguments(), location: location)
                } else {
                    result = MemberExpr(base: result, name: name, location: location)
                }
            } else if isPunctuator("++") || isPunctuator("--") {
                let op = token.text
                advance()
                result = UnaryExpr(op: op, operand: result, isPostfix: true, location: location)
            } else if isPunctuator("->") {
                throw TranslationError("unsupported pointer operator '->'", at: location)
            } else {
                return result
            }
        }
    }

    private mutating func callArguments() throws -> [Expr] {
        try expect("(")
        var arguments: [Expr] = []
        if !isPunctuator(")") {
            repeat { arguments.append(try assignment()) } while accept(",")
        }
        try expect(")")
        return arguments
    }

    private mutating func primary() throws -> Expr {
        let location = token.location
        switch token.kind {
        case .intLiteral(let value, let isUnsigned, let text):
            advance()
            return IntLiteralExpr(value: value, isUnsigned: isUnsigned, text: text, location: location)
        case .floatLiteral(let text):
            advance()
            return FloatLiteralExpr(text: text, location: location)
        case .punctuator("("):
            advance()
            let inner = try expression()
            try expect(")")
            return inner
        case .identifier(let name):
            if name == "true" || name == "false" {
                advance()
                return BoolLiteralExpr(value: name == "true", location: location)
            }
            if isTypeName(name) {
                let type = try typeSyntax()
                guard isPunctuator("(") else {
                    throw TranslationError("expected '(' after type '\(name)' in an expression", at: token.location)
                }
                return ConstructExpr(typeSyntax: type, arguments: try callArguments(), location: location)
            }
            if Parser.reservedWords.contains(name) {
                throw TranslationError("unexpected keyword '\(name)' in an expression", at: location)
            }
            advance()
            if isPunctuator("(") {
                if isKnownUnsupportedTypeName(name) {
                    throw TranslationError("unknown type '\(name)'", at: location)
                }
                return CallExpr(callee: name, arguments: try callArguments(), location: location)
            }
            if isPunctuator("::") {
                throw TranslationError("unsupported qualified name '\(name)::'", at: location)
            }
            return IdentifierExpr(name: name, location: location)
        default:
            throw TranslationError("unexpected '\(token.text)' in an expression", at: location)
        }
    }
}
