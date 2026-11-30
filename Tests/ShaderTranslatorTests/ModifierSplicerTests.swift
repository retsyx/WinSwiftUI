import XCTest
@testable import WSUShaderTranslator

/// Taking a SceneKit shader modifier apart and splicing it into the host shader.
final class ModifierSplicerTests: XCTestCase {
    private func parseError(_ source: String) -> TranslationError? {
        do {
            _ = try ShaderModifier.parse(source, piece: "fragment shader modifier")
            XCTFail("expected the modifier to be rejected")
            return nil
        } catch {
            return error as? TranslationError
        }
    }

    func testSections() throws {
        let modifier = try ShaderModifier.parse("""
            #pragma transparent
            #pragma arguments
            float cadOpacity;
            float4 tint, shade;   // two in one declaration
            #pragma varyings
            float3 worldNormal;
            #pragma body
            _output.color *= cadOpacity;
            _output.color.rgb += tint.rgb;
            """)
        XCTAssertEqual(modifier.transparency, .transparent)
        XCTAssertEqual(modifier.arguments, [
            ShaderModifierDeclaration(type: "float", name: "cadOpacity", line: 3),
            ShaderModifierDeclaration(type: "float4", name: "tint", line: 4),
            ShaderModifierDeclaration(type: "float4", name: "shade", line: 4),
        ])
        XCTAssertEqual(modifier.varyings, [ShaderModifierDeclaration(type: "float3", name: "worldNormal", line: 6)])
        XCTAssertEqual(modifier.body.map(\.text), ["_output.color *= cadOpacity;", "_output.color.rgb += tint.rgb;"])
        XCTAssertEqual(modifier.body.map(\.line), [8, 9])
    }

    func testASnippetWithoutPragmasIsAllBody() throws {
        let modifier = try ShaderModifier.parse("_output.color.a = 1.0;\n_output.color.rgb *= 0.5;")
        XCTAssertEqual(modifier.body.map(\.text), ["_output.color.a = 1.0;", "_output.color.rgb *= 0.5;"])
        XCTAssertTrue(modifier.arguments.isEmpty)
        XCTAssertNil(modifier.transparency)
    }

    func testRejections() {
        XCTAssertEqual(parseError("#pragma arguments\nfloat a;\n#pragma lighting\n#pragma body\n"),
                       TranslationError("unknown pragma 'lighting'", at: SourceLocation(line: 3, column: 1), origin: "fragment shader modifier"))
        XCTAssertEqual(parseError("#define HALF 0.5\n#pragma body\n")?.message, "unsupported preprocessor directive '#define HALF 0.5'")
        XCTAssertEqual(parseError("#pragma arguments\nfloat a;\n_output.color *= a;\n#pragma body\n")?.message,
                       "unsupported argument type '_output'")
        XCTAssertEqual(parseError("#pragma arguments\nfloat a;\n")?.message,
                       "a modifier with '#pragma arguments' or '#pragma varyings' needs '#pragma body'")
        XCTAssertEqual(parseError("float helper(float x) { return x; }\n#pragma body\n_output.color.a = helper(1.0);"),
                       TranslationError("declarations before '#pragma body' are not supported", at: SourceLocation(line: 1, column: 1),
                                        origin: "fragment shader modifier"))
        XCTAssertEqual(parseError("#pragma arguments\ntexture2d<float> mask;\n#pragma body\n")?.message, "unsupported argument type 'texture2d'")
        XCTAssertEqual(parseError("#pragma arguments\nfloat a;\nfloat a;\n#pragma body\n"),
                       TranslationError("duplicate argument 'a'", at: SourceLocation(line: 3, column: 7), origin: "fragment shader modifier"))
        XCTAssertEqual(parseError("#pragma arguments\nfloat a = 1.0;\n#pragma body\n")?.message,
                       "unsupported argument declaration: expected ';' but found '='")
    }

    func testSplicePutsEachPieceAtItsPoint() throws {
        let spliced = try SceneKitShaderHost.splice(modifiers: [
            .geometry: "#pragma arguments\nfloat lift;\n#pragma varyings\nfloat height;\n#pragma body\n_geometry.position.y += lift;\nout.height = _geometry.position.y;",
            .fragment: "#pragma arguments\nfloat cadOpacity;\n#pragma body\n_output.color *= cadOpacity * in.height;",
        ])
        let lines = spliced.source.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        func index(of line: String) throws -> Int { try XCTUnwrap(lines.firstIndex(of: line), "missing line: \(line)") }

        // Arguments of both modifiers in one struct, geometry's first.
        let structStart = try index(of: "struct scn_modifier_arguments {")
        XCTAssertEqual(Array(lines[(structStart + 1)...(structStart + 3)]), ["float lift;", "float cadOpacity;", "};"])
        XCTAssertEqual(spliced.arguments.map(\.name), ["lift", "cadOpacity"])
        // The varying joins the stage interface and starts at zero.
        XCTAssertLessThan(try index(of: "float2 texcoord0;"), try index(of: "float height;"))
        XCTAssertNoThrow(try index(of: "out.height = float(0);"))
        // Each body is a block of its own, after the host fills the structure it edits, with its arguments as locals.
        let geometry = try index(of: "_geometry.position.y += lift;")
        XCTAssertEqual(lines[geometry - 1], "float lift = scn_arguments.lift;")
        XCTAssertEqual(lines[geometry - 2], "{")
        XCTAssertLessThan(try index(of: "_geometry.texcoords[3] = in.texcoord3;"), geometry)
        XCTAssertLessThan(geometry, try index(of: "out.fragmentPosition = scn_node.modelViewProjectionTransform * _geometry.position;"))
        let fragment = try index(of: "_output.color *= cadOpacity * in.height;")
        XCTAssertEqual(lines[fragment - 1], "float cadOpacity = scn_arguments.cadOpacity;")
        XCTAssertLessThan(fragment, try index(of: "return _output.color;"))
        // Both stages take the argument buffer, since each has a modifier with arguments.
        XCTAssertEqual(lines.filter { $0 == ", constant scn_modifier_arguments &scn_arguments [[buffer(2)]]" }.count, 2)
        // Every spliced line knows where it came from.
        XCTAssertEqual(spliced.origins.count, spliced.source.sourceLines.count - 1)
        let sourceIndex = try XCTUnwrap(spliced.source.sourceLines.firstIndex { $0.contains("_output.color *= cadOpacity * in.height;") })
        let origin = try XCTUnwrap(spliced.origins[sourceIndex])
        XCTAssertEqual(origin.entryPoint, .fragment)
        XCTAssertEqual(origin.line, 4)
    }

    func testTheSplicedProgramCompiles() throws {
        let program = try SceneKitShaderHost.translate(modifiers: [
            .geometry: "#pragma arguments\nfloat lift;\n#pragma varyings\nfloat height;\n#pragma body\n_geometry.position.y += lift;\nout.height = _geometry.position.y;",
            .fragment: "#pragma arguments\nfloat cadOpacity;\n#pragma body\n_output.color *= cadOpacity * in.height;",
        ])
        XCTAssertEqual(program.vertex.binding(named: "scn_frame")?.register, "b0")
        XCTAssertEqual(program.vertex.binding(named: "scn_node")?.register, "b1")
        XCTAssertEqual(program.vertex.binding(named: "scn_arguments")?.register, "b2")
        XCTAssertEqual(program.fragment.binding(named: "scn_arguments")?.register, "b2")
        XCTAssertEqual(program.argumentsLayout?.size, 8)
        try FXC.assertCompiles(program.vertex, label: "splicer-vertex")
        try FXC.assertCompiles(program.fragment, label: "splicer-fragment")
    }

    func testErrorsInASnippetAreReportedAtTheSnippetsLine() {
        func rejected(_ modifiers: [ShaderModifierEntryPoint: String]) -> TranslationError? {
            do {
                _ = try SceneKitShaderHost.translate(modifiers: modifiers)
                XCTFail("expected a translation error")
                return nil
            } catch {
                return error as? TranslationError
            }
        }
        let unknownFunction = rejected([.surface: "#pragma arguments\nfloat scale;\n#pragma body\nfloat a = scale;\n_surface.diffuse.rgb *= noise3(_surface.position * a);"])
        XCTAssertEqual(unknownFunction?.message, "unknown function 'noise3'")
        XCTAssertEqual(unknownFunction?.origin, "surface shader modifier")
        XCTAssertEqual(unknownFunction?.location.line, 5)
        XCTAssertEqual(unknownFunction?.description, "surface shader modifier, line 5: unknown function 'noise3'")

        let conflicting = rejected([.geometry: "#pragma arguments\nfloat amount;\n#pragma body\n", .fragment: "#pragma arguments\nfloat4 amount;\n#pragma body\n"])
        XCTAssertEqual(conflicting?.message, "argument 'amount' is declared 'float4' here and 'float' in the geometry modifier")
        XCTAssertEqual(conflicting?.origin, "fragment shader modifier")

        XCTAssertEqual(rejected([.fragment: "_output.color = _surface.missing;"])?.message, "no member 'missing' in 'SCNShaderSurface'")
        // A geometry modifier runs in the vertex function, where there are no derivatives.
        XCTAssertEqual(rejected([.geometry: "_geometry.position.x += fwidth(_geometry.position.y);"])?.message,
                       "'fwidth' is only available in a fragment function, but vertex function 'scn_vertex' reaches it")
    }
}
