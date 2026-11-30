import XCTest
@testable import WSUShaderTranslator

/// LAD's own shaders: every entry point of `shaderSource` must translate and
/// pass `fxc` with no errors and no warnings.
final class CorpusTests: XCTestCase {
    static let entryPoints: [(name: String, stage: ShaderStage)] = [
        ("cad_quad", .vertex),
        ("cad_mask_vertex", .vertex),
        ("cad_point_vertex", .vertex),
        ("cad_mask_fragment", .fragment),
        ("cad_contour", .fragment),
        ("cad_highlight_horizontal", .fragment),
        ("cad_highlight_overlay", .fragment),
        ("cad_translucent_composite", .fragment),
        ("cad_partial_composite", .fragment),
    ]

    private func library() throws -> ShaderLibrary {
        try ShaderTranslator.translate(Fixtures.text("shaderSource.metal"))
    }

    func testEveryEntryPointIsFound() throws {
        let library = try library()
        XCTAssertEqual(library.entryPoints.map(\.name), CorpusTests.entryPoints.map(\.name))
        XCTAssertEqual(library.entryPoints.map(\.stage), CorpusTests.entryPoints.map(\.stage))
    }

    func testEveryEntryPointCompiles() throws {
        let library = try library()
        for entry in library.entryPoints {
            try FXC.assertCompiles(entry, label: "corpus-" + entry.name)
        }
    }
}
