/// Tokens of the C-like subset of Metal Shading Language.
enum TokenKind: Equatable {
    case identifier(String)
    /// `text` is the literal as written, without a `u` suffix.
    case intLiteral(value: UInt64, isUnsigned: Bool, text: String)
    /// `text` is the literal as written, without an `f` suffix.
    case floatLiteral(text: String)
    case punctuator(String)
    case endOfFile
}

struct Token: Equatable {
    var kind: TokenKind
    var location: SourceLocation

    var text: String {
        switch kind {
        case .identifier(let name): return name
        case .intLiteral(_, _, let text): return text
        case .floatLiteral(let text): return text
        case .punctuator(let text): return text
        case .endOfFile: return "end of file"
        }
    }
}

struct Lexer {
    private let characters: [Character]
    private var index = 0
    private var line = 1
    private var column = 1
    private var atLineStart = true

    init(_ source: String) {
        // Normalise line endings so that a CRLF fixture reports the same lines.
        characters = Array(source.replacingOccurrences(of: "\r\n", with: "\n"))
    }

    static func tokenize(_ source: String) throws -> [Token] {
        var lexer = Lexer(source)
        var tokens: [Token] = []
        while true {
            let token = try lexer.next()
            tokens.append(token)
            if token.kind == .endOfFile { return tokens }
        }
    }

    // Longest first.
    private static let punctuators: [String] = [
        "<<=", ">>=",
        "++", "--", "<<", ">>", "<=", ">=", "==", "!=", "&&", "||",
        "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "::", "->",
        "{", "}", "(", ")", "[", "]", ";", ",", ".", ":", "?",
        "+", "-", "*", "/", "%", "<", ">", "=", "!", "~", "&", "|", "^",
    ]

    private var current: Character? { index < characters.count ? characters[index] : nil }

    private func peek(_ offset: Int) -> Character? {
        index + offset < characters.count ? characters[index + offset] : nil
    }

    private var location: SourceLocation { SourceLocation(line: line, column: column) }

    private mutating func advance() {
        if characters[index] == "\n" {
            line += 1
            column = 1
            atLineStart = true
        } else {
            column += 1
        }
        index += 1
    }

    private mutating func skipTrivia() throws {
        while let character = current {
            if character == " " || character == "\t" || character == "\n" || character == "\r" {
                advance()
            } else if character == "/" && peek(1) == "/" {
                while let c = current, c != "\n" { _ = c; advance() }
            } else if character == "/" && peek(1) == "*" {
                let start = location
                advance()
                advance()
                while true {
                    guard let c = current else { throw TranslationError("unterminated comment", at: start) }
                    if c == "*" && peek(1) == "/" {
                        advance()
                        advance()
                        break
                    }
                    advance()
                }
            } else if character == "#" && atLineStart {
                try directive()
            } else {
                return
            }
        }
    }

    /// The only preprocessor line accepted is `#include <metal_stdlib>`.
    private mutating func directive() throws {
        let start = location
        var text = ""
        while let c = current, c != "\n" {
            text.append(c)
            advance()
        }
        let words = text.dropFirst().split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        if words.first == "include", words.count == 2, words[1] == "<metal_stdlib>" { return }
        let name = words.first.map { "#" + $0 } ?? "#"
        if name == "#include" {
            throw TranslationError("unsupported include '\(words.dropFirst().joined(separator: " "))'", at: start)
        }
        throw TranslationError("unsupported preprocessor directive '\(name)'", at: start)
    }

    mutating func next() throws -> Token {
        try skipTrivia()
        let start = location
        guard let character = current else { return Token(kind: .endOfFile, location: start) }
        atLineStart = false

        if character.isLetter || character == "_" {
            var name = ""
            while let c = current, c.isLetter || c.isNumber || c == "_" {
                name.append(c)
                advance()
            }
            return Token(kind: .identifier(name), location: start)
        }
        if character.isASCIIDigit || (character == "." && (peek(1)?.isASCIIDigit ?? false)) {
            return try number(at: start)
        }
        for punctuator in Lexer.punctuators where matches(punctuator) {
            for _ in punctuator { advance() }
            return Token(kind: .punctuator(punctuator), location: start)
        }
        throw TranslationError("unexpected character '\(character)'", at: start)
    }

    private func matches(_ text: String) -> Bool {
        var offset = 0
        for character in text {
            guard peek(offset) == character else { return false }
            offset += 1
        }
        return true
    }

    private mutating func number(at start: SourceLocation) throws -> Token {
        var text = ""
        func isHexDigit(_ c: Character) -> Bool { c.isHexDigit }

        if current == "0", let x = peek(1), x == "x" || x == "X" {
            advance()
            advance()
            var digits = ""
            while let c = current, isHexDigit(c) {
                digits.append(c)
                advance()
            }
            guard let value = UInt64(digits, radix: 16) else {
                throw TranslationError("malformed hexadecimal literal", at: start)
            }
            let isUnsigned = try integerSuffix(at: start)
            return Token(kind: .intLiteral(value: value, isUnsigned: isUnsigned, text: "0x" + digits), location: start)
        }

        var isFloat = false
        while let c = current, c.isASCIIDigit {
            text.append(c)
            advance()
        }
        if current == "." {
            isFloat = true
            text.append(".")
            advance()
            while let c = current, c.isASCIIDigit {
                text.append(c)
                advance()
            }
        }
        if let e = current, e == "e" || e == "E" {
            var lookahead = 1
            if let sign = peek(1), sign == "+" || sign == "-" { lookahead = 2 }
            if let digit = peek(lookahead), digit.isASCIIDigit {
                isFloat = true
                for _ in 0..<lookahead {
                    text.append(characters[index])
                    advance()
                }
                while let c = current, c.isASCIIDigit {
                    text.append(c)
                    advance()
                }
            }
        }
        if isFloat {
            if let suffix = current, suffix == "f" || suffix == "F" {
                advance()
            }
            if let c = current, c.isLetter || c == "_" {
                throw TranslationError("unsupported suffix '\(c)' on floating-point literal", at: start)
            }
            return Token(kind: .floatLiteral(text: text), location: start)
        }
        guard let value = UInt64(text) else { throw TranslationError("malformed integer literal", at: start) }
        let isUnsigned = try integerSuffix(at: start)
        return Token(kind: .intLiteral(value: value, isUnsigned: isUnsigned, text: text), location: start)
    }

    private mutating func integerSuffix(at start: SourceLocation) throws -> Bool {
        var isUnsigned = false
        if let suffix = current, suffix == "u" || suffix == "U" {
            isUnsigned = true
            advance()
        }
        if let c = current, c.isLetter || c == "_" {
            throw TranslationError("unsupported suffix '\(c)' on integer literal", at: start)
        }
        return isUnsigned
    }
}

private extension Character {
    var isASCIIDigit: Bool { self >= "0" && self <= "9" }
}
