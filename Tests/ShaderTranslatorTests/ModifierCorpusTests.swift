import XCTest
@testable import WSUShaderTranslator

/// LAD's SceneKit shader modifiers: each is spliced into the host shader,
/// translated, and both stages are compiled with `fxc`.
///
/// The brief counts nine snippets. `hatchPattern` in LAD is a shared prefix
/// of two modifiers (`hatching` and `hatchLines`), so there are ten strings
/// that reach SceneKit at run time; all ten are here.
final class ModifierCorpusTests: XCTestCase {
    /// Every combination LAD installs on a material or geometry.
    static let cases: [(label: String, modifiers: [ShaderModifierEntryPoint: String])] = [
        // CADStrokeGeometry: [.geometry: modifier], and with a section plane also [.fragment: sectionClipping].
        ("stroke", [.geometry: "stroke.geometry"]),
        ("stroke-with-section-clipping", [.geometry: "stroke.geometry", .fragment: "stroke-section-clipping.fragment"]),
        // CADTranslucency.recess
        ("recessed-depth", [.geometry: "recessed-depth.geometry"]),
        // CADViewportSectionRendering.apply and .hatch
        ("section-clipping", [.surface: "section-clipping.surface"]),
        ("hatching", [.fragment: "hatching.fragment"]),
        ("hatch-lines", [.fragment: "hatch-lines.fragment"]),
        // CADSceneView
        ("translucent", [.fragment: "translucent.fragment"]),
        ("opaque", [.fragment: "opaque.fragment"]),
        ("translucent-removal", [.fragment: "translucent-removal.fragment"]),
        ("revealage", [.fragment: "revealage.fragment"]),
        // Combinations LAD builds: recess keeps a material's section clipping,
        // and a translucent face can be section-clipped too.
        ("recessed-depth-with-section-clipping", [.geometry: "recessed-depth.geometry", .surface: "section-clipping.surface"]),
        ("section-clipping-with-translucent", [.surface: "section-clipping.surface", .fragment: "translucent.fragment"]),
    ]

    private func program(_ names: [ShaderModifierEntryPoint: String]) throws -> SceneKitProgram {
        var sources: [ShaderModifierEntryPoint: String] = [:]
        for (entryPoint, name) in names { sources[entryPoint] = try Fixtures.modifier(name) }
        return try SceneKitShaderHost.translate(modifiers: sources)
    }

    func testEveryModifierSplicesTranslatesAndCompiles() throws {
        for testCase in ModifierCorpusTests.cases {
            let program = try program(testCase.modifiers)
            try FXC.assertCompiles(program.vertex, label: "modifier-\(testCase.label)-vertex")
            try FXC.assertCompiles(program.fragment, label: "modifier-\(testCase.label)-fragment")
        }
    }

    func testTheUnmodifiedHostCompiles() throws {
        let program = try SceneKitShaderHost.translate(modifiers: [:])
        XCTAssertNil(program.argumentsLayout)
        try FXC.assertCompiles(program.vertex, label: "modifier-none-vertex")
        try FXC.assertCompiles(program.fragment, label: "modifier-none-fragment")
    }

    func testEveryFixtureIsCovered() throws {
        let used = Set(ModifierCorpusTests.cases.flatMap { $0.modifiers.values })
        let present = try FileManager.default.contentsOfDirectory(atPath: Fixtures.directory.appendingPathComponent("modifiers").path)
            .filter { $0.hasSuffix(".metal") }.map { String($0.dropLast(".metal".count)) }
        XCTAssertEqual(used, Set(present))
        XCTAssertEqual(present.count, 10)
    }

    func testStrokeArgumentsAndVaryings() throws {
        let program = try program([.geometry: "stroke.geometry", .fragment: "stroke-section-clipping.fragment"])
        XCTAssertEqual(program.spliced.arguments.map(\.name), ["cadEdgeViewportHeight", "cadEdgeJoinsEnabled", "cadStrokeSectionPlane"])
        // float, float, then a float4 aligned to 16.
        let layout = try XCTUnwrap(program.argumentsLayout)
        XCTAssertEqual(layout.members.map(\.offset), [0, 4, 16])
        XCTAssertEqual(layout.size, 32)
        // The geometry modifier's varying reaches the fragment stage at the same semantic.
        let produced = try XCTUnwrap(program.vertex.outputs.first { $0.name == "cadStrokeSectionDistance" })
        let consumed = try XCTUnwrap(program.fragment.inputs.first { $0.name == "cadStrokeSectionDistance" })
        XCTAssertEqual(produced.semantic, consumed.semantic)
        // Only the geometry modifier has arguments, so only the vertex stage binds them.
        XCTAssertEqual(program.vertex.binding(named: "scn_arguments")?.register, "b2")
        XCTAssertNil(program.fragment.binding(named: "scn_arguments"))
        XCTAssertTrue(program.fragment.hlsl.contains("discard;"))
    }

    func testFragmentModifierAloneCannotReadAnotherModifiersVarying() throws {
        // `sectionClipping` reads a varying that only the stroke geometry modifier declares.
        XCTAssertThrowsError(try program([.fragment: "stroke-section-clipping.fragment"])) { error in
            let error = error as? TranslationError
            XCTAssertEqual(error?.message, "no member 'cadStrokeSectionDistance' in 'scn_varyings'")
            XCTAssertEqual(error?.origin, "fragment shader modifier")
            XCTAssertEqual(error?.location.line, 2)
        }
    }

    func testTransparencyPragmasAreReported() throws {
        XCTAssertEqual(try program([.fragment: "translucent.fragment"]).spliced.modifiers[.fragment]?.transparency, .opaque)
        XCTAssertEqual(try program([.fragment: "opaque.fragment"]).spliced.modifiers[.fragment]?.transparency, .opaque)
        XCTAssertNil(try program([.fragment: "revealage.fragment"]).spliced.modifiers[.fragment]?.transparency)
    }
}
