import XCTest
@testable import WSUShaderTranslator

final class LexerTests: XCTestCase {
    private func kinds(_ source: String) throws -> [TokenKind] {
        try Lexer.tokenize(source).map(\.kind).dropLast().map { $0 }
    }

    private func texts(_ source: String) throws -> [String] {
        try Lexer.tokenize(source).dropLast().map(\.text)
    }

    func testIdentifiersAndPunctuators() throws {
        XCTAssertEqual(try texts("float4 clip = u.modelViewProjection * float4(position, 1.0f);"),
                       ["float4", "clip", "=", "u", ".", "modelViewProjection", "*", "float4", "(", "position", ",", "1.0", ")", ";"])
    }

    func testFloatLiteralsLoseTheirSuffixAndKeepTheirSpelling() throws {
        XCTAssertEqual(try kinds("1.0f 0.5 1.0e-5f 9.536743e-07 1e-8 .5 2. 65504.0F"), [
            .floatLiteral(text: "1.0"), .floatLiteral(text: "0.5"), .floatLiteral(text: "1.0e-5"),
            .floatLiteral(text: "9.536743e-07"), .floatLiteral(text: "1e-8"), .floatLiteral(text: ".5"),
            .floatLiteral(text: "2."), .floatLiteral(text: "65504.0"),
        ])
    }

    func testIntegerLiterals() throws {
        XCTAssertEqual(try kinds("49 1u 0U 0x1F 0xffu"), [
            .intLiteral(value: 49, isUnsigned: false, text: "49"),
            .intLiteral(value: 1, isUnsigned: true, text: "1"),
            .intLiteral(value: 0, isUnsigned: true, text: "0"),
            .intLiteral(value: 31, isUnsigned: false, text: "0x1F"),
            .intLiteral(value: 255, isUnsigned: true, text: "0xff"),
        ])
    }

    func testAnIntegerFollowedByAMemberIsNotAFloat() throws {
        // `e` only starts an exponent when digits follow.
        XCTAssertEqual(try texts("2 e"), ["2", "e"])
        XCTAssertEqual(try texts("x.e1"), ["x", ".", "e1"])
    }

    func testLongestPunctuatorWins() throws {
        XCTAssertEqual(try texts("a>>=b ++c d->e f<<=1 g>=h i&&j k::l m!=n"),
                       ["a", ">>=", "b", "++", "c", "d", "->", "e", "f", "<<=", "1", "g", ">=", "h", "i", "&&", "j", "k", "::", "l", "m", "!=", "n"])
    }

    func testAttributeBracketsAreSeparateTokens() throws {
        // `a[b[0]]` ends in the same two characters as an attribute, so the parser decides.
        XCTAssertEqual(try texts("x [[buffer(0)]] a[b[0]]"),
                       ["x", "[", "[", "buffer", "(", "0", ")", "]", "]", "a", "[", "b", "[", "0", "]", "]"])
    }

    func testCommentsAreSkippedAndLinesCounted() throws {
        let tokens = try Lexer.tokenize("// first\nfloat a; /* two\nlines */ int b;\n  uint c;")
        XCTAssertEqual(tokens.map(\.text), ["float", "a", ";", "int", "b", ";", "uint", "c", ";", "end of file"])
        XCTAssertEqual(tokens[0].location, SourceLocation(line: 2, column: 1))
        XCTAssertEqual(tokens[3].location, SourceLocation(line: 3, column: 10))
        XCTAssertEqual(tokens[6].location, SourceLocation(line: 4, column: 3))
    }

    func testWindowsLineEndingsCountOnce() throws {
        let tokens = try Lexer.tokenize("float a;\r\nint b;\r\n")
        XCTAssertEqual(tokens[3].location, SourceLocation(line: 2, column: 1))
    }

    func testTheMetalIncludeIsAccepted() throws {
        XCTAssertEqual(try texts("#include <metal_stdlib>\nusing namespace metal;"), ["using", "namespace", "metal", ";"])
    }

    func testOtherDirectivesAreErrorsNamingTheDirective() {
        XCTAssertThrowsError(try Lexer.tokenize("float a;\n#define RADIUS 4\n")) { error in
            XCTAssertEqual(error as? TranslationError,
                           TranslationError("unsupported preprocessor directive '#define'", at: SourceLocation(line: 2, column: 1)))
        }
        XCTAssertThrowsError(try Lexer.tokenize("#include \"common.h\"")) { error in
            XCTAssertEqual((error as? TranslationError)?.message, "unsupported include '\"common.h\"'")
        }
        XCTAssertThrowsError(try Lexer.tokenize("  #pragma once")) { error in
            XCTAssertEqual((error as? TranslationError)?.message, "unsupported preprocessor directive '#pragma'")
        }
    }

    func testUnknownCharactersAndSuffixesAreErrors() {
        XCTAssertThrowsError(try Lexer.tokenize("float a = b @ c;")) { error in
            XCTAssertEqual(error as? TranslationError, TranslationError("unexpected character '@'", at: SourceLocation(line: 1, column: 13)))
        }
        XCTAssertThrowsError(try Lexer.tokenize("1.0h")) { error in
            XCTAssertEqual((error as? TranslationError)?.message, "unsupported suffix 'h' on floating-point literal")
        }
        XCTAssertThrowsError(try Lexer.tokenize("10L")) { error in
            XCTAssertEqual((error as? TranslationError)?.message, "unsupported suffix 'L' on integer literal")
        }
        XCTAssertThrowsError(try Lexer.tokenize("/* never closed")) { error in
            XCTAssertEqual((error as? TranslationError)?.message, "unterminated comment")
        }
    }
}
