import XCTest
@testable import WSUShaderTranslator

/// Writes an expression as a fully parenthesised prefix form, so that a test
/// can see the tree the parser built.
func dump(_ expr: Expr) -> String {
    switch expr {
    case let e as IntLiteralExpr: return e.text + (e.isUnsigned ? "u" : "")
    case let e as FloatLiteralExpr: return e.text
    case let e as BoolLiteralExpr: return e.value ? "true" : "false"
    case let e as IdentifierExpr: return e.name
    case let e as UnaryExpr: return e.isPostfix ? "(post\(e.op) \(dump(e.operand)))" : "(\(e.op) \(dump(e.operand)))"
    case let e as BinaryExpr: return "(\(e.op) \(dump(e.lhs)) \(dump(e.rhs)))"
    case let e as AssignExpr: return "(\(e.op) \(dump(e.target)) \(dump(e.value)))"
    case let e as TernaryExpr: return "(? \(dump(e.condition)) \(dump(e.thenValue)) \(dump(e.elseValue)))"
    case let e as CommaExpr: return "(, \(dump(e.lhs)) \(dump(e.rhs)))"
    case let e as CallExpr: return "(call \(e.callee)\(e.arguments.map { " " + dump($0) }.joined()))"
    case let e as ConstructExpr: return "(new \(e.typeSyntax.name)\(e.arguments.map { " " + dump($0) }.joined()))"
    case let e as MemberExpr: return "(. \(dump(e.base)) \(e.name))"
    case let e as IndexExpr: return "([] \(dump(e.base)) \(dump(e.index)))"
    case let e as MethodCallExpr: return "(method \(dump(e.base)) \(e.method)\(e.arguments.map { " " + dump($0) }.joined()))"
    case let e as CastExpr: return "(cast \(e.type) \(dump(e.operand)))"
    case let e as InitListExpr: return "{\(e.elements.map(dump).joined(separator: " "))}"
    default: return "?"
    }
}

final class ParserTests: XCTestCase {
    /// Parses `text` as the one expression statement of a function body.
    private func expression(_ text: String) throws -> String {
        let unit = try Parser.parse("struct S { float4 a; };\nvoid f() { \(text); }")
        let statement = try XCTUnwrap(unit.functions[0].body?.statements.first as? ExprStmt)
        return dump(statement.expression)
    }

    private func statements(_ body: String) throws -> [Stmt] {
        try XCTUnwrap(Parser.parse("struct S { float4 a; };\nvoid f() { \(body) }").functions[0].body).statements
    }

    private func parseError(_ source: String, file: StaticString = #filePath, line: UInt = #line) -> TranslationError? {
        do {
            _ = try Parser.parse(source)
            XCTFail("expected a parse error", file: file, line: line)
            return nil
        } catch {
            return error as? TranslationError
        }
    }

    // MARK: Expressions

    func testBinaryPrecedenceAndAssociativity() throws {
        XCTAssertEqual(try expression("a + b * c"), "(+ a (* b c))")
        XCTAssertEqual(try expression("a * b + c"), "(+ (* a b) c)")
        XCTAssertEqual(try expression("a - b - c"), "(- (- a b) c)")
        XCTAssertEqual(try expression("a / b * c % d"), "(% (* (/ a b) c) d)")
        XCTAssertEqual(try expression("a < b == c > d"), "(== (< a b) (> c d))")
        XCTAssertEqual(try expression("a || b && c"), "(|| a (&& b c))")
        XCTAssertEqual(try expression("a & b | c ^ d"), "(| (& a b) (^ c d))")
        XCTAssertEqual(try expression("a << 1 + 2"), "(<< a (+ 1 2))")
        XCTAssertEqual(try expression("vid & 1u"), "(& vid 1u)")
        XCTAssertEqual(try expression("(a + b) * c"), "(* (+ a b) c)")
    }

    func testUnaryAndPostfix() throws {
        XCTAssertEqual(try expression("-a * b"), "(* (- a) b)")
        XCTAssertEqual(try expression("!a && b"), "(&& (! a) b)")
        XCTAssertEqual(try expression("-a.x"), "(- (. a x))")
        XCTAssertEqual(try expression("++i"), "(++ i)")
        XCTAssertEqual(try expression("a[i++]"), "([] a (post++ i))")
        XCTAssertEqual(try expression("- -a"), "(- (- a))")
        XCTAssertEqual(try expression("~a"), "(~ a)")
    }

    func testMemberIndexAndCallChains() throws {
        XCTAssertEqual(try expression("scn_frame.projectionTransform[2][3]"), "([] ([] (. scn_frame projectionTransform) 2) 3)")
        XCTAssertEqual(try expression("_geometry.texcoords[0].y"), "(. ([] (. _geometry texcoords) 0) y)")
        XCTAssertEqual(try expression("mask.read(uint2(p)).rg"), "(. (method mask read (new uint2 p)) rg)")
        XCTAssertEqual(try expression("(m * v).xyz"), "(. (* m v) xyz)")
        XCTAssertEqual(try expression("max(1.0, magnitude)"), "(call max 1.0 magnitude)")
        XCTAssertEqual(try expression("discard_fragment()"), "(call discard_fragment)")
    }

    func testAssignmentIsRightAssociativeAndTernaryBindsLooser() throws {
        XCTAssertEqual(try expression("a = b = c"), "(= a (= b c))")
        XCTAssertEqual(try expression("a *= b + c"), "(*= a (+ b c))")
        XCTAssertEqual(try expression("clip.xy = (clip.xy - c * clip.w) / e"), "(= (. clip xy) (/ (- (. clip xy) (* c (. clip w))) e))")
        XCTAssertEqual(try expression("x = a > b ? c : d"), "(= x (? (> a b) c d))")
        XCTAssertEqual(try expression("a ? b : c ? d : e"), "(? a b (? c d e))")
        XCTAssertEqual(try expression("i++, j--"), "(, (post++ i) (post-- j))")
    }

    func testConstructorsAndCasts() throws {
        XCTAssertEqual(try expression("float4(mix(a, b, c), 0.0f, 1.0f)"), "(new float4 (call mix a b c) 0.0 1.0)")
        XCTAssertEqual(try expression("float4x4(c0, c1, c2, c3)"), "(new float4x4 c0 c1 c2 c3)")
        XCTAssertEqual(try expression("(float)i * 2.0"), "(* (new float i) 2.0)")
        XCTAssertEqual(try expression("(i) * 2"), "(* i 2)")
    }

    // MARK: Statements

    func testDeclarationOrExpression() throws {
        let body = try statements("float4 x = float4(1.0); x = float4(2.0); S s; int a = 1, b = 2; const float k = 3.0;")
        XCTAssertEqual(body.count, 5)
        let first = try XCTUnwrap(body[0] as? DeclStmt)
        XCTAssertEqual(first.declarations[0].name, "x")
        XCTAssertEqual(first.declarations[0].typeSyntax.name, "float4")
        XCTAssertEqual(dump(try XCTUnwrap(first.declarations[0].initializer)), "(new float4 1.0)")
        XCTAssertTrue(body[1] is ExprStmt)
        XCTAssertEqual((body[2] as? DeclStmt)?.declarations[0].typeSyntax.name, "S")
        XCTAssertEqual((body[3] as? DeclStmt)?.declarations.map(\.name), ["a", "b"])
        XCTAssertEqual((body[4] as? DeclStmt)?.declarations[0].isConst, true)
    }

    func testArraysAndInitializerLists() throws {
        let body = try statements("float3 polygon[7] = { float3(0.0), a, b }; float3 clipped[7];")
        let polygon = try XCTUnwrap((body[0] as? DeclStmt)?.declarations[0])
        XCTAssertEqual(polygon.arraySizes.map(dump), ["7"])
        XCTAssertEqual(dump(try XCTUnwrap(polygon.initializer)), "{(new float3 0.0) a b}")
        XCTAssertNil((body[1] as? DeclStmt)?.declarations[0].initializer)
    }

    func testControlFlow() throws {
        let body = try statements("""
            for (int dx = first; dx <= last; ++dx) { if (dx > 0) continue; else break; }
            for (;;) { }
            while (a < b) a++;
            do { a--; } while (a > 0);
            if (a) { return; } else if (b) { discard_fragment(); }
            """)
        let loop = try XCTUnwrap(body[0] as? ForStmt)
        XCTAssertTrue(loop.initializer is DeclStmt)
        XCTAssertEqual(dump(try XCTUnwrap(loop.condition)), "(<= dx last)")
        XCTAssertEqual(dump(try XCTUnwrap(loop.step)), "(++ dx)")
        let inner = try XCTUnwrap((loop.body as? BlockStmt)?.statements.first as? IfStmt)
        XCTAssertEqual((inner.thenBranch as? JumpStmt)?.kind, .continue)
        XCTAssertEqual((inner.elseBranch as? JumpStmt)?.kind, .break)
        let empty = try XCTUnwrap(body[1] as? ForStmt)
        XCTAssertNil(empty.initializer)
        XCTAssertNil(empty.condition)
        XCTAssertNil(empty.step)
        XCTAssertEqual((body[2] as? WhileStmt)?.isDoWhile, false)
        XCTAssertEqual((body[3] as? WhileStmt)?.isDoWhile, true)
        let chain = try XCTUnwrap(body[4] as? IfStmt)
        XCTAssertTrue(chain.elseBranch is IfStmt)
    }

    // MARK: Declarations

    func testStructWithAttributes() throws {
        let unit = try Parser.parse("struct CADPointOut { float4 position [[position]]; float size [[point_size]]; float sectionDistance; float2 uv[8]; };")
        let decl = unit.structs[0]
        XCTAssertEqual(decl.name, "CADPointOut")
        XCTAssertEqual(decl.members.map(\.name), ["position", "size", "sectionDistance", "uv"])
        XCTAssertEqual(decl.members.map { $0.attributes.map(\.name) }, [["position"], ["point_size"], [], []])
        XCTAssertEqual(decl.members[3].arraySizes.map(dump), ["8"])
    }

    func testFunctionSignature() throws {
        let unit = try Parser.parse("""
            struct CADMaskOut { float4 position [[position]]; };
            struct CADMaskUniforms { float4x4 modelViewProjection; };
            vertex CADMaskOut cad_mask_vertex(const device packed_float3 *positions [[buffer(0)]],
                                              constant CADMaskUniforms &u [[buffer(1)]], uint vid [[vertex_id]]);
            static void cad_layer(thread float3 &color, thread float &transmittance, float4 layer, float coverage);
            fragment float4 cad_contour(CADMaskOut in [[stage_in]], texture2d<float, access::read> mask [[texture(0)]],
                                        constant int4 &region [[buffer(0)]]);
            """)
        let vertex = unit.functions[0]
        XCTAssertEqual(vertex.stage, .vertex)
        XCTAssertEqual(vertex.name, "cad_mask_vertex")
        XCTAssertEqual(vertex.returnTypeSyntax.name, "CADMaskOut")
        XCTAssertEqual(vertex.parameters.map(\.name), ["positions", "u", "vid"])
        XCTAssertEqual(vertex.parameters[0].qualifiers, ["const", "device"])
        XCTAssertTrue(vertex.parameters[0].isPointer)
        XCTAssertEqual(vertex.parameters[0].typeSyntax.name, "packed_float3")
        XCTAssertEqual(vertex.parameters[0].attributes.map(\.name), ["buffer"])
        XCTAssertEqual(vertex.parameters[0].attributes[0].arguments, ["0"])
        XCTAssertEqual(vertex.parameters[0].attributes[0].location.line, 3)
        XCTAssertTrue(vertex.parameters[1].isReference)
        XCTAssertEqual(vertex.parameters[1].qualifiers, ["constant"])
        XCTAssertEqual(vertex.parameters[2].attributes.map(\.name), ["vertex_id"])
        XCTAssertNil(vertex.body)

        let helper = unit.functions[1]
        XCTAssertNil(helper.stage)
        XCTAssertEqual(helper.parameters.map(\.qualifiers), [["thread"], ["thread"], [], []])
        XCTAssertEqual(helper.parameters.map(\.isReference), [true, true, false, false])

        let fragment = unit.functions[2]
        XCTAssertEqual(fragment.stage, .fragment)
        XCTAssertEqual(fragment.parameters[1].typeSyntax.name, "texture2d")
        XCTAssertEqual(fragment.parameters[1].typeSyntax.templateArguments, ["float", "access::read"])
        XCTAssertEqual(fragment.parameters[1].attributes[0].intArgument, 0)
    }

    func testGlobalConstants() throws {
        let unit = try Parser.parse("constant float cadEdgeHoverRadius = 1.5f;\nstatic const int kernel_radius = 49;\nconstant float a = 1.0, b = 2.0;")
        XCTAssertEqual(unit.globals.map(\.name), ["cadEdgeHoverRadius", "kernel_radius", "a", "b"])
        XCTAssertTrue(unit.globals.allSatisfy(\.isConst))
    }

    func testDeclarationsKeepSourceOrder() throws {
        let unit = try Parser.parse("constant int n = 2;\nstruct A { float x[n]; };\nfloat f() { return 1.0; }\nstruct B { A a; };")
        let order = unit.declarations.map { declaration -> String in
            switch declaration {
            case .global(let decl): return decl.name
            case .structure(let decl): return decl.name
            case .function(let decl): return decl.name
            }
        }
        XCTAssertEqual(order, ["n", "A", "f", "B"])
    }

    // MARK: Rejections

    func testUnknownTypesAreNamedWithTheirLine() {
        XCTAssertEqual(parseError("void f() {\n  half4 x = y;\n}"),
                       TranslationError("unknown type 'half4'", at: SourceLocation(line: 2, column: 3)))
        XCTAssertEqual(parseError("struct S { float a; texture3d<float> t; };")?.message, "unknown type 'texture3d'")
        XCTAssertEqual(parseError("void f() { float x = half(1.0); }")?.message, "unknown type 'half'")
        XCTAssertEqual(parseError("Foo f() { }")?.message, "unknown type 'Foo'")
    }

    func testUnsupportedConstructsAreNamed() {
        XCTAssertEqual(parseError("kernel void f() { }")?.message, "unsupported function kind 'kernel'")
        XCTAssertEqual(parseError("void f() { switch (a) { } }")?.message, "unsupported statement 'switch'")
        XCTAssertEqual(parseError("void f(float a[4]) { }")?.message, "unsupported array parameter 'a'")
        XCTAssertEqual(parseError("void f() { float &r = a; }")?.message, "unsupported local reference or pointer declaration")
        XCTAssertEqual(parseError("void f() { a->b; }")?.message, "unsupported pointer operator '->'")
        XCTAssertEqual(parseError("void f() { *p = 1; }")?.message, "unsupported pointer operator '*'")
        XCTAssertEqual(parseError("float g = 1.0;")?.message, "global variable 'g' must be declared 'constant' or 'const'")
        XCTAssertEqual(parseError("using namespace std;")?.message, "unsupported using declaration; only 'using namespace metal;' is accepted")
        XCTAssertEqual(parseError("void f() { metal::float4 x; }")?.message, "unsupported qualified name 'metal::'")
    }

    func testSyntaxErrorsCarryALocation() {
        XCTAssertEqual(parseError("void f() {\n  float a = 1.0\n  float b;\n}"),
                       TranslationError("expected ';' but found 'float'", at: SourceLocation(line: 3, column: 3)))
        XCTAssertEqual(parseError("void f() { a = (b + c; }")?.message, "expected ')' but found ';'")
        XCTAssertEqual(parseError("struct S { float a; }")?.message, "expected ';' but found 'end of file'")
        XCTAssertEqual(parseError("void f() { return 1.0 +; }")?.message, "unexpected ';' in an expression")
    }
}
