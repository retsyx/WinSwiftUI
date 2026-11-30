import XCTest
@testable import WSUShaderTranslator

/// The type checker: the type of every expression, where Metal converts
/// implicitly, and what it refuses.
final class TypeCheckTests: XCTestCase {
    /// One variable of every type the tests need.
    static let parameters = """
        float f, int i, uint u, bool b, float2 v2, float3 v3, float4 v4, int2 i2, int4 i4, uint2 u2, bool2 b2, \
        float4x4 m4, float3x3 m3, float4x3 m43, float2x2 m2, packed_float3 p3, S s, \
        texture2d<float, access::read> tex, texture2d<uint> utex, texture2d<float> stex, sampler smp, constant S &cs, \
        thread float3 &ref
        """

    static let prelude = "struct S { float4 color; float2 uv[4]; int count; };\nconstant int kCount = 3;\n"

    /// Type-checks `expression` as a statement and returns it, annotated.
    private func checked(_ expression: String) throws -> Expr {
        let unit = try Parser.parse(TypeCheckTests.prelude + "void probe(\(TypeCheckTests.parameters)) { \(expression); }")
        let sema = try Sema.analyze(unit)
        let function = try XCTUnwrap(sema.function(named: "probe"))
        return try XCTUnwrap(function.body?.statements.last as? ExprStmt).expression
    }

    private func type(_ expression: String) throws -> String {
        try checked(expression).type.description
    }

    private func error(_ expression: String, file: StaticString = #filePath, line: UInt = #line) -> String? {
        do {
            _ = try checked(expression)
            XCTFail("expected '\(expression)' to be rejected", file: file, line: line)
            return nil
        } catch {
            return (error as? TranslationError)?.message
        }
    }

    private func bodyError(_ body: String, file: StaticString = #filePath, line: UInt = #line) -> TranslationError? {
        do {
            _ = try Sema.analyze(Parser.parse(TypeCheckTests.prelude + "float4 probe(\(TypeCheckTests.parameters)) {\n\(body)\n}"))
            XCTFail("expected the body to be rejected", file: file, line: line)
            return nil
        } catch {
            return error as? TranslationError
        }
    }

    // MARK: Matrix and vector products

    func testMatrixProductsAreLinearAlgebra() throws {
        XCTAssertEqual(try type("m4 * v4"), "float4")
        XCTAssertEqual(try type("v4 * m4"), "float4")
        XCTAssertEqual(try type("m4 * m4"), "float4x4")
        XCTAssertEqual(try type("m3 * v3"), "float3")
        // float4x3 has 4 columns and 3 rows: it maps a float4 to a float3.
        XCTAssertEqual(try type("m43 * v4"), "float3")
        XCTAssertEqual(try type("v3 * m43"), "float4")
        XCTAssertEqual(try type("m43 * m4"), "float4x3")
        XCTAssertEqual(try type("m3 * m43"), "float4x3")
        XCTAssertEqual(try type("m3 * p3"), "float3")
        XCTAssertEqual(try type("(m4 * m4 * v4).xyz"), "float3")
    }

    func testMatrixProductsWithMismatchedShapesAreRejected() {
        XCTAssertEqual(error("m4 * v3"), "operator '*' cannot be applied to 'float4x4' and 'float3'")
        XCTAssertEqual(error("m43 * v3"), "operator '*' cannot be applied to 'float4x3' and 'float3'")
        XCTAssertEqual(error("m4 * m43"), "operator '*' cannot be applied to 'float4x4' and 'float4x3'")
        XCTAssertEqual(error("m4 * i4"), "operator '*' cannot be applied to 'float4x4' and 'int4'")
        XCTAssertEqual(error("m4 + m3"), "operator '+' cannot be applied to 'float4x4' and 'float3x3'")
        XCTAssertEqual(error("m4 / m4"), "operator '/' cannot be applied to 'float4x4' and 'float4x4'")
        XCTAssertEqual(error("m4 < m4"), "operator '<' cannot be applied to 'float4x4' and 'float4x4'")
    }

    func testMatrixWithScalarIsComponentWise() throws {
        XCTAssertEqual(try type("m4 * f"), "float4x4")
        XCTAssertEqual(try type("f * m3"), "float3x3")
        XCTAssertEqual(try type("m4 / f"), "float4x4")
        XCTAssertEqual(try type("m4 + m4"), "float4x4")
        XCTAssertEqual(try type("m4 - m4"), "float4x4")
        // An integer scalar is converted first.
        XCTAssertEqual(dump(try checked("m4 * i")), "(* m4 (cast float i))")
    }

    func testVectorProductsAreComponentWise() throws {
        XCTAssertEqual(try type("v3 * v3"), "float3")
        XCTAssertEqual(try type("v3 * f"), "float3")
        XCTAssertEqual(try type("f * v3"), "float3")
        XCTAssertEqual(try type("i2 * i"), "int2")
        XCTAssertEqual(try type("i2 - 1"), "int2")
        XCTAssertEqual(try type("v2 / v2"), "float2")
        XCTAssertEqual(try type("p3 + v3"), "float3")
        XCTAssertEqual(error("v3 * v4"), "operator '*' cannot be applied to 'float3' and 'float4'")
        // Metal has no implicit conversion between vector types.
        XCTAssertEqual(error("v2 * i2"), "operator '*' cannot be applied to 'float2' and 'int2'")
    }

    // MARK: Scalars

    func testUsualArithmeticConversions() throws {
        XCTAssertEqual(try type("i + f"), "float")
        XCTAssertEqual(try type("i + u"), "uint")
        XCTAssertEqual(try type("b + b"), "int")
        XCTAssertEqual(try type("i / i"), "int")
        XCTAssertEqual(try type("i % 2"), "int")
        XCTAssertEqual(try type("u >> 1u"), "uint")
        XCTAssertEqual(try type("u & 1u"), "uint")
        XCTAssertEqual(try type("-f"), "float")
        XCTAssertEqual(try type("-i2"), "int2")
        XCTAssertEqual(try type("~u"), "uint")
        XCTAssertEqual(error("f % f"), "operator '%' cannot be applied to 'float' and 'float'")
        XCTAssertEqual(error("f & i"), "operator '&' cannot be applied to 'float' and 'int'")
        XCTAssertEqual(error("~f"), "operator '~' cannot be applied to 'float'")
    }

    func testConversionsAreMadeExplicit() throws {
        XCTAssertEqual(dump(try checked("i + f")), "(+ (cast float i) f)")
        XCTAssertEqual(dump(try checked("f * 2")), "(* f (cast float 2))")
        XCTAssertEqual(dump(try checked("v3 * i")), "(* v3 (cast float i))")
        XCTAssertEqual(dump(try checked("f = i")), "(= f (cast float i))")
        XCTAssertEqual(dump(try checked("i = f")), "(= i (cast int f))")
        XCTAssertEqual(dump(try checked("v3 = f")), "(= v3 (cast float3 f))")
        XCTAssertEqual(dump(try checked("v3 = p3")), "(= v3 (cast float3 p3))")
        XCTAssertEqual(dump(try checked("i += f")), "(+= i f)")
        XCTAssertEqual(dump(try XCTUnwrap((try checked("i += f") as? AssignExpr)?.expandedValue)), "(cast int (+ (cast float i) f))")
        XCTAssertEqual(dump(try checked("max(1, f)")), "(call max (cast float 1) f)")
        XCTAssertEqual(dump(try checked("sqrt(i)")), "(call sqrt (cast float i))")
        XCTAssertEqual(dump(try checked("i ? f : 2")), "(? (cast bool i) f (cast float 2))")
        XCTAssertEqual(dump(try checked("b ? v3 : f")), "(? b v3 (cast float3 f))")
    }

    func testImplicitConversionsMetalDoesNotHave() {
        XCTAssertEqual(error("v3 = v4"), "cannot convert 'float4' to 'float3' in assignment")
        XCTAssertEqual(error("v2 = i2"), "cannot convert 'int2' to 'float2' in assignment")
        XCTAssertEqual(error("f = v2"), "cannot convert 'float2' to 'float' in assignment")
        XCTAssertEqual(error("m4 = f"), "cannot convert 'float' to 'float4x4' in assignment")
        XCTAssertEqual(error("s = v4"), "cannot convert 'float4' to 'S' in assignment")
    }

    func testComparisonsAndLogic() throws {
        XCTAssertEqual(try type("f < i"), "bool")
        XCTAssertEqual(try type("v2 < v2"), "bool2")
        XCTAssertEqual(try type("i2 >= i2"), "bool2")
        XCTAssertEqual(try type("v3 != 0.0"), "bool3")
        XCTAssertEqual(try type("b == b"), "bool")
        XCTAssertEqual(try type("all(i2 >= i2) && f > 0.5f"), "bool")
        XCTAssertEqual(try type("!b"), "bool")
        XCTAssertEqual(try type("!b2"), "bool2")
        XCTAssertEqual(try type("any(v3 != 0.0)"), "bool")
        XCTAssertEqual(error("v2 && v2"), "operator '&&' cannot be applied to 'float2' and 'float2'")
        XCTAssertEqual(error("all(v2)"), "no 'all' for arguments (float2): argument must be a bool vector")
    }

    // MARK: Members

    func testSwizzles() throws {
        XCTAssertEqual(try type("v4.xyz"), "float3")
        XCTAssertEqual(try type("v4.x"), "float")
        XCTAssertEqual(try type("v4.rgba"), "float4")
        XCTAssertEqual(try type("v4.zw"), "float2")
        XCTAssertEqual(try type("v2.yxyx"), "float4")
        XCTAssertEqual(try type("i4.zw - 1"), "int2")
        XCTAssertEqual(try type("p3.xy"), "float2")
        XCTAssertEqual(try type("s.color.rgb"), "float3")
        XCTAssertEqual((try checked("v4.wzyx") as? MemberExpr)?.swizzle, [3, 2, 1, 0])
        XCTAssertEqual(error("v2.z"), "swizzle 'z' is out of range for 'float2'")
        XCTAssertEqual(error("v4.xr"), "invalid swizzle 'xr' on 'float4'")
        XCTAssertEqual(error("v4.xyzwx"), "invalid swizzle 'xyzwx' on 'float4'")
        XCTAssertEqual(error("f.x"), "no member 'x' in type 'float'")
        XCTAssertEqual(error("s.missing"), "no member 'missing' in 'S'")
    }

    func testSwizzleAssignment() throws {
        XCTAssertEqual(try type("v4.xy = v2"), "float2")
        XCTAssertEqual(try type("v4.xyz *= f"), "float3")
        XCTAssertEqual(try type("s.color.a = 1.0"), "float")
        XCTAssertEqual(error("v4.xx = v2"), "left side of '=' is not assignable")
        XCTAssertEqual(error("f + 1.0 = f"), "left side of '=' is not assignable")
    }

    func testIndexing() throws {
        XCTAssertEqual(try type("m4[1]"), "float4")
        XCTAssertEqual(try type("m4[1][2]"), "float")
        // float4x3: each of the 4 columns is a float3.
        XCTAssertEqual(try type("m43[3]"), "float3")
        XCTAssertEqual(try type("v3[i]"), "float")
        XCTAssertEqual(try type("s.uv[u]"), "float2")
        XCTAssertEqual(try type("s.uv[kCount].y"), "float")
        XCTAssertEqual(try type("m4[i] = v4"), "float4")
        XCTAssertEqual(error("v3[f]"), "index has type 'float', expected an integer")
        XCTAssertEqual(error("m4[4]"), "index 4 is out of range for 'float4x4'")
        XCTAssertEqual(error("s.uv[4]"), "index 4 is out of range for 'float2[4]'")
        XCTAssertEqual(error("f[0]"), "type 'float' cannot be indexed")
    }

    // MARK: Constructors

    func testVectorConstructors() throws {
        XCTAssertEqual(try type("float4(v3, f)"), "float4")
        XCTAssertEqual(try type("float4(v2, v2)"), "float4")
        XCTAssertEqual(try type("float4(f, v2, i)"), "float4")
        XCTAssertEqual(try type("float3(p3)"), "float3")
        XCTAssertEqual(try type("int2(v2)"), "int2")
        XCTAssertEqual(try type("uint2(i2)"), "uint2")
        XCTAssertEqual(try type("float(i)"), "float")
        XCTAssertEqual(try type("int(ceil(f * 2.0 + 0.5f))"), "int")
        XCTAssertEqual((try checked("float4(65504.0f)") as? ConstructExpr)?.form, .splat)
        XCTAssertEqual((try checked("int2(0)") as? ConstructExpr)?.form, .splat)
        XCTAssertEqual((try checked("float4(v4)") as? ConstructExpr)?.form, .conversion)
        XCTAssertEqual((try checked("float4(v3, 1.0)") as? ConstructExpr)?.form, .components)
        XCTAssertEqual(error("float4(v2, f)"), "'float4' cannot be constructed from (float2, float)")
        XCTAssertEqual(error("float3(v4)"), "'float3' cannot be constructed from (float4)")
        XCTAssertEqual(error("float2(v2, f)"), "'float2' cannot be constructed from (float2, float)")
        XCTAssertEqual(error("float(v2)"), "'float' cannot be constructed from (float2)")
        XCTAssertEqual(error("S(v4)"), "unsupported constructor for type 'S'")
    }

    func testMatrixConstructors() throws {
        XCTAssertEqual((try checked("float4x4(v4, v4, v4, v4)") as? ConstructExpr)?.form, .columns)
        XCTAssertEqual((try checked("float2x2(f, f, f, f)") as? ConstructExpr)?.form, .columns)
        XCTAssertEqual((try checked("float3x3(1.0)") as? ConstructExpr)?.form, .diagonal)
        // 4 columns of float3.
        XCTAssertEqual(try type("float4x3(v3, v3, v3, v3)"), "float4x3")
        XCTAssertEqual(error("float4x3(v4, v4, v4)"), "'float4x3' cannot be constructed from (float4, float4, float4)")
        XCTAssertEqual(error("float3x3(v3, v3)"), "'float3x3' cannot be constructed from (float3, float3)")
    }

    // MARK: Calls

    func testIntrinsics() throws {
        XCTAssertEqual(try type("mix(v3, v3, f)"), "float3")
        XCTAssertEqual(try type("mix(v2, v2, v2)"), "float2")
        XCTAssertEqual(try type("clamp(i2, int2(0), i2)"), "int2")
        XCTAssertEqual(try type("clamp(f, 0.125f, 8.0f)"), "float")
        XCTAssertEqual(try type("step(0.5f, v2)"), "float2")
        XCTAssertEqual(try type("smoothstep(0.1, 0.6, f)"), "float")
        XCTAssertEqual(try type("min(i, i)"), "int")
        XCTAssertEqual(try type("min(v4, v4)"), "float4")
        XCTAssertEqual(try type("max(1.0, f)"), "float")
        XCTAssertEqual(try type("abs(i4)"), "int4")
        XCTAssertEqual(try type("dot(v4, v4)"), "float")
        XCTAssertEqual(try type("length(v2)"), "float")
        XCTAssertEqual(try type("normalize(-v3)"), "float3")
        XCTAssertEqual(try type("cross(v3, v3)"), "float3")
        XCTAssertEqual(try type("saturate(f)"), "float")
        XCTAssertEqual(try type("fract(v2)"), "float2")
        XCTAssertEqual(try type("rsqrt(f)"), "float")
        XCTAssertEqual(try type("copysign(f, f)"), "float")
        XCTAssertEqual(try type("isfinite(f)"), "bool")
        XCTAssertEqual(try type("isnan(v3)"), "bool3")
        // The transpose of 4 columns by 3 rows has 3 columns of 4 rows.
        XCTAssertEqual(try type("transpose(m43)"), "float3x4")
        XCTAssertEqual(try type("transpose(m4) * v4"), "float4")
        XCTAssertEqual(try type("determinant(m3)"), "float")
        XCTAssertEqual(try type("discard_fragment()"), "void")
    }

    func testIntrinsicMisuse() {
        XCTAssertEqual(error("dot(v3, v4)"), "no 'dot' for arguments (float3, float4): vector sizes differ")
        XCTAssertEqual(error("mix(v3, v2, f)"), "no 'mix' for arguments (float3, float2, float): vector sizes differ")
        XCTAssertEqual(error("min(f)"), "'min' takes 2 arguments but 1 were given")
        XCTAssertEqual(error("normalize(f)"), "no 'normalize' for arguments (float): arguments must be float vectors of one size")
        XCTAssertEqual(error("determinant(m43)"), "no 'determinant' for arguments (float4x3): argument must be a square matrix")
        XCTAssertEqual(error("abs(m4)"), "no 'abs' for arguments (float4x4): arguments must be scalars or vectors")
        // A float vector where Metal wants integers would need a vector conversion.
        XCTAssertEqual(error("sqrt(i2)"), "cannot convert 'int2' to 'float2' for 'sqrt'")
    }

    func testUnknownFunctionsAreNamed() {
        XCTAssertEqual(error("frobnicate(f)"), "unknown function 'frobnicate'")
        // Known to Metal, not yet mapped: still an error, never passed through.
        XCTAssertEqual(error("pow(f, f)"), "unknown function 'pow'")
        XCTAssertEqual(error("round(f)"), "unknown function 'round'")
        let located = bodyError("float x = 1.0;\nreturn float4(powr(x, 2.0));")
        XCTAssertEqual(located, TranslationError("unknown function 'powr'", at: SourceLocation(line: 5, column: 15)))
    }

    func testTextures() throws {
        XCTAssertEqual(try type("tex.read(u2)"), "float4")
        XCTAssertEqual(try type("tex.read(uint2(i2)).rg"), "float2")
        XCTAssertEqual(try type("tex.read(u2, 1)"), "float4")
        XCTAssertEqual(try type("utex.read(u2)"), "uint4")
        XCTAssertEqual(try type("tex.get_width()"), "uint")
        XCTAssertEqual(try type("tex.get_height(0)"), "uint")
        XCTAssertEqual(error("tex.read(i2)"), "'read' takes a uint2 coordinate")
        XCTAssertEqual(error("tex.read(v2)"), "'read' takes a uint2 coordinate")
        XCTAssertEqual(try type("stex.sample(smp, v2)"), "float4")
        XCTAssertEqual(try type("stex.sample(smp, v3.xy).a"), "float")
        XCTAssertEqual(error("tex.sample(smp, v2)"), "'sample' needs a texture with access::sample")
        XCTAssertEqual(error("utex.sample(smp, v2)"), "'sample' needs a texture of float")
        XCTAssertEqual(error("stex.sample(f, v2)"), "'sample' takes a sampler and a float2 coordinate; options are not supported")
        XCTAssertEqual(error("stex.sample(smp, v3)"), "'sample' takes a float2 coordinate")
        XCTAssertEqual(error("stex.gather(smp, v2)"), "unknown texture function 'gather'")
        XCTAssertEqual(error("f.read(u2)"), "no member function 'read' on type 'float'")
        XCTAssertEqual(error("tex = tex"), "left side of '=' is not assignable")
    }

    func testUserFunctions() throws {
        let source = TypeCheckTests.prelude + """
            static float scale(constant S &u, float bias) { return u.color.a + bias; }
            static void layer(thread float3 &color, float4 style) { color = style.rgb; }
            float4 probe(S s, float3 v3, float4 v4, int i) {
                layer(v3, v4);
                return float4(v3, scale(s, i));
            }
            """
        let sema = try Sema.analyze(Parser.parse(source))
        let probe = try XCTUnwrap(sema.function(named: "probe"))
        XCTAssertEqual(probe.callees.map(\.name), ["layer", "scale"])
        XCTAssertTrue(try XCTUnwrap(sema.function(named: "layer")).hasSideEffects)
        XCTAssertFalse(try XCTUnwrap(sema.function(named: "scale")).hasSideEffects)
        let returned = try XCTUnwrap((probe.body?.statements.last as? ReturnStmt)?.value)
        XCTAssertEqual(dump(returned), "(new float4 v3 (call scale s (cast float i)))")
    }

    func testUserFunctionMisuse() {
        let helpers = "static void layer(thread float3 &color, float4 style) { color = style.rgb; }\nstatic float one() { return 1.0; }\n"
        func rejected(_ body: String) -> String? {
            translationError(helpers + "float4 probe(float3 v3, float4 v4, float f) { \(body) return v4; }")?.message
        }
        XCTAssertEqual(rejected("layer(v3);"), "'layer' takes 2 arguments but 1 were given")
        XCTAssertEqual(rejected("layer(v4.xyz + v3, v4);"), "argument for reference parameter 'color' must be an assignable 'float3'")
        XCTAssertEqual(rejected("layer(v4, v4);"), "argument for reference parameter 'color' must be an assignable 'float3'")
        XCTAssertEqual(rejected("layer(v3, v3);"), "cannot convert 'float3' to 'float4' for parameter 'style'")
        XCTAssertEqual(rejected("f = one;"), "function 'one' used as a value")
        XCTAssertEqual(translationError("float f(float x) { return f(x); }")?.message, "recursive call to 'f'")
        XCTAssertEqual(translationError("float f(float x) { return x; }\nfloat f(float2 x) { return x.x; }")?.message,
                       "redefinition of function 'f'; overloads are not supported")
        XCTAssertEqual(translationError("float f(float x);")?.message,
                       "function prototypes are not supported; define 'f' before its first use")
    }

    // MARK: Statements and scopes

    func testReturnTypes() {
        XCTAssertEqual(bodyError("return v3;")?.message, "cannot convert 'float3' to 'float4' in return")
        XCTAssertEqual(bodyError("return;")?.message, "function 'probe' must return a value")
        XCTAssertNil(try? Sema.analyze(Parser.parse("void f() { return 1.0; }")))
    }

    func testScopesAndNames() {
        XCTAssertEqual(bodyError("return missing;"), TranslationError("unknown identifier 'missing'", at: SourceLocation(line: 4, column: 8)))
        XCTAssertEqual(bodyError("float f = 1.0; return v4;")?.message, "redefinition of 'f'")
        XCTAssertEqual(bodyError("{ float inner = 1.0; } return float4(inner);")?.message, "unknown identifier 'inner'")
        XCTAssertEqual(bodyError("for (int k = 0; k < 2; ++k) { } return float4(float(k));")?.message, "unknown identifier 'k'")
        XCTAssertEqual(bodyError("break; return v4;")?.message, "'break' outside a loop")
        XCTAssertEqual(bodyError("if (v2) { } return v4;")?.message, "condition has type 'float2', expected a scalar")
        // Shadowing in an inner scope is fine.
        XCTAssertNoThrow(try Sema.analyze(Parser.parse("float f(float x) { { float x = 2.0; } for (int x = 0; x < 2; ++x) { } return x; }")))
    }

    func testArraysAndInitializerLists() throws {
        let source = "float f(float3 a, float3 b) { float3 polygon[7] = { a, b, float3(0.0) }; float3 clipped[kSize]; clipped[0] = polygon[2]; return clipped[0].x; }"
        let sema = try Sema.analyze(Parser.parse("constant int kSize = 3 + 4;\n" + source))
        let function = try XCTUnwrap(sema.function(named: "f"))
        let declarations = function.body!.statements.compactMap { ($0 as? DeclStmt)?.declarations[0] }
        XCTAssertEqual(declarations.map(\.type.description), ["float3[7]", "float3[7]"])
        XCTAssertEqual(translationError("void f(float3 a) { float3 p[2] = { a, a, a }; }")?.message, "too many initializers for 'float3[2]'")
        XCTAssertEqual(translationError("void f(float3 a) { float3 p[2] = { a, 1.0 }; float q[0]; }")?.message, "array size must be positive")
        XCTAssertEqual(translationError("void f(float n) { float p[n]; }")?.message, "expected an integer constant expression")
    }

    func testConstantsCannotBeModified() {
        XCTAssertEqual(error("cs.color = v4"), "cannot modify constant 'cs'")
        XCTAssertEqual(error("cs.count++"), "cannot modify constant 'cs'")
        XCTAssertEqual(error("kCount = 4"), "cannot modify constant 'kCount'")
        XCTAssertEqual(bodyError("const float k = 1.0; k = 2.0; return v4;")?.message, "cannot modify constant 'k'")
        XCTAssertNoThrow(try checked("ref = v3"))
    }

    // MARK: Things HLSL would do differently

    func testSideEffectsUnderShortCircuitOperatorsAreRejected() {
        // fxc evaluates both sides of && and || and both branches of ?:.
        let expected = "the right-hand side of '&&' has a side effect, which HLSL would always evaluate; rewrite it with 'if'"
        XCTAssertEqual(error("b && i++ > 0"), expected)
        XCTAssertEqual(error("b && (f = 1.0) > 0.0"), expected)
        XCTAssertEqual(error("b ? i++ : i"), "a branch of '?:' has a side effect, which HLSL would always evaluate; rewrite it with 'if'")
        XCTAssertNoThrow(try checked("i++ > 0 && b"))
        XCTAssertNoThrow(try checked("b || all(i2 >= i2)"))
    }

    func testCompoundAssignmentWithMatrices() throws {
        XCTAssertEqual(try type("v4 *= m4"), "float4")
        XCTAssertEqual(try type("m4 *= m4"), "float4x4")
        XCTAssertEqual(try type("m4 *= f"), "float4x4")
        XCTAssertNotNil((try checked("v4 *= m4") as? AssignExpr)?.expandedValue)
        XCTAssertNotNil((try checked("m4 *= m4") as? AssignExpr)?.expandedValue)
        // Component-wise cases are left to HLSL's own operator.
        XCTAssertNil((try checked("m4 *= f") as? AssignExpr)?.expandedValue)
        XCTAssertNil((try checked("v3 *= f") as? AssignExpr)?.expandedValue)
        XCTAssertNil((try checked("v3 += v3") as? AssignExpr)?.expandedValue)
        XCTAssertEqual(error("v3 *= m4"), "operator '*' cannot be applied to 'float3' and 'float4x4'")
        XCTAssertEqual(error("f *= v3"), "cannot convert 'float3' to 'float' in assignment")
    }

    // MARK: Attributes and types

    func testUnknownAttributesAreNamed() {
        XCTAssertEqual(translationError("struct V { float4 p [[position]];\n  float2 uv [[user(locn0)]]; };"),
                       TranslationError("unknown attribute 'user' on member 'uv'", at: SourceLocation(line: 2, column: 15)))
        XCTAssertEqual(translationError("void f(float4 p [[sample_id]]) { }")?.message, "unknown attribute 'sample_id' on parameter 'p'")
        XCTAssertEqual(translationError("fragment float4 f() [[early_fragment_tests]] { return float4(0.0); }")?.message,
                       "unknown attribute 'early_fragment_tests' on function 'f'")
    }

    func testParameterForms() {
        XCTAssertEqual(translationError("void f(device float3 *p) { }")?.message,
                       "unsupported pointer parameter 'p'; only 'const device T *' is supported")
        XCTAssertEqual(translationError("void f(device float3 &p) { }")?.message, "unsupported reference parameter 'p'")
        XCTAssertEqual(translationError("void f(texture2d<float, access::write> t) { }")?.message, "unsupported texture access 'access::write'")
        XCTAssertEqual(translationError("void f(texture2d<half> t) { }")?.message, "unsupported texture element type 'half'")
        XCTAssertEqual(translationError("struct S { texture2d<float> t; };")?.message, "member 't' cannot have type 'texture2d<float, access::sample>'")
    }
}
