import XCTest
@testable import WSUShaderTranslator

// Swift structs shaped the way an app shapes the buffers it hands to Metal.
// `MemoryLayout` of these is the ground truth the layout calculator must match.

private typealias Columns4 = (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)   // simd_float4x4
private typealias Columns3 = (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)                 // simd_float3x3

/// LAD's `MaskUniforms` (CADViewportPasses.swift).
private struct SwiftMaskUniforms {
    var modelViewProjection: Columns4
    var remap: SIMD4<Float>
    var channel: SIMD4<Float>
    var localSectionPlane: SIMD4<Float>
}

/// LAD's `HighlightUniforms` (CADViewportPasses.swift).
private struct SwiftHighlightUniforms {
    var selected: SIMD4<Float>
    var hover: SIMD4<Float>
    var hoverHalo: SIMD4<Float>
    var ink: SIMD4<Float>
    var background: SIMD4<Float>
    var referenceHeight: Float
    var verticesEnabled: Float
    var hasHighlights: Float
    var frameHeight: Float
    var highlightArea: SIMD4<Int32>
}

/// Mirrors `LayoutUniforms` in Fixtures/runtime/probes.metal.
private struct SwiftLayoutUniforms {
    var a: Float
    var b: SIMD3<Float>
    var c: Float
    var d: (Float, Float, Float)   // MTLPackedFloat3
    var e: SIMD2<Float>
    var f: Int32
    var g: UInt32
    var m: Columns4
    var n: Columns3
    var h: SIMD4<Int32>
    var i: SIMD2<Float>
    var j: Float
    var k: SIMD2<UInt32>
    var l: Float
}

final class LayoutTests: XCTestCase {
    private func layout(_ structName: String, in source: String) throws -> BufferLayout {
        let sema = try Sema.analyze(Parser.parse(source))
        return try sema.layouts.layout(ofStruct: structName, at: SourceLocation(line: 1, column: 1))
    }

    private func sizeAndAlignment(_ type: String) throws -> [Int] {
        let layout = try layout("S", in: "struct S { \(type) member; };")
        return [layout.members[0].size, layout.members[0].alignment]
    }

    // MARK: Type sizes

    func testScalarAndVectorSizes() throws {
        XCTAssertEqual(try sizeAndAlignment("float"), [4, 4])
        XCTAssertEqual(try sizeAndAlignment("int"), [4, 4])
        XCTAssertEqual(try sizeAndAlignment("uint"), [4, 4])
        XCTAssertEqual(try sizeAndAlignment("bool"), [1, 1])
        XCTAssertEqual(try sizeAndAlignment("float2"), [8, 8])
        // A float3 occupies 16 bytes; a packed_float3 occupies 12.
        XCTAssertEqual(try sizeAndAlignment("float3"), [16, 16])
        XCTAssertEqual(try sizeAndAlignment("float4"), [16, 16])
        XCTAssertEqual(try sizeAndAlignment("int3"), [16, 16])
        XCTAssertEqual(try sizeAndAlignment("uint2"), [8, 8])
        XCTAssertEqual(try sizeAndAlignment("packed_float3"), [12, 4])
        XCTAssertEqual(try sizeAndAlignment("packed_float2"), [8, 4])
        XCTAssertEqual(try sizeAndAlignment("packed_float4"), [16, 4])
        XCTAssertEqual(try sizeAndAlignment("packed_int3"), [12, 4])
    }

    func testMatrixSizes() throws {
        XCTAssertEqual(try sizeAndAlignment("float4x4"), [64, 16])
        // Three columns of float3, each stored in 16 bytes.
        XCTAssertEqual(try sizeAndAlignment("float3x3"), [48, 16])
        XCTAssertEqual(try sizeAndAlignment("float2x2"), [16, 8])
        // floatCxR: C columns of R rows.
        XCTAssertEqual(try sizeAndAlignment("float4x3"), [64, 16])
        XCTAssertEqual(try sizeAndAlignment("float3x4"), [48, 16])
        XCTAssertEqual(try sizeAndAlignment("float2x3"), [32, 16])
        XCTAssertEqual(try sizeAndAlignment("float4x2"), [32, 8])
    }

    func testTheSizesMatchSwift() {
        XCTAssertEqual([MemoryLayout<SIMD2<Float>>.size, MemoryLayout<SIMD2<Float>>.alignment], [8, 8])
        XCTAssertEqual([MemoryLayout<SIMD3<Float>>.size, MemoryLayout<SIMD3<Float>>.alignment], [16, 16])
        XCTAssertEqual([MemoryLayout<SIMD4<Float>>.size, MemoryLayout<SIMD4<Float>>.alignment], [16, 16])
        XCTAssertEqual([MemoryLayout<SIMD4<Int32>>.size, MemoryLayout<SIMD4<Int32>>.alignment], [16, 16])
        XCTAssertEqual([MemoryLayout<Columns4>.size, MemoryLayout<Columns4>.alignment], [64, 16])
        XCTAssertEqual([MemoryLayout<Columns3>.size, MemoryLayout<Columns3>.alignment], [48, 16])
        XCTAssertEqual([MemoryLayout<(Float, Float, Float)>.size, MemoryLayout<(Float, Float, Float)>.alignment], [12, 4])
    }

    func testArraysAndNestedStructs() throws {
        let source = """
            struct Inner { float3 direction; float intensity; };
            struct Outer { float weights[3]; float3 points[4]; Inner inner; float tail; Inner more[2]; };
            """
        let inner = try layout("Inner", in: source)
        // The float fits in the float3's fourth slot? No: float3 is 16 bytes, so it follows at 16.
        XCTAssertEqual(inner.members.map(\.offset), [0, 16])
        XCTAssertEqual([inner.size, inner.alignment], [32, 16])
        let outer = try layout("Outer", in: source)
        XCTAssertEqual(outer.members.map(\.offset), [0, 16, 80, 112, 128])
        XCTAssertEqual(outer.members.map(\.size), [12, 64, 32, 4, 64])
        XCTAssertEqual([outer.size, outer.alignment], [192, 16])
    }

    func testTailPadding() throws {
        let layout = try layout("S", in: "struct S { float4 a; float b; };")
        XCTAssertEqual(layout.size, 32)
        let small = try self.layout("S", in: "struct S { float a; float2 b; float c; };")
        XCTAssertEqual(small.members.map(\.offset), [0, 8, 16])
        XCTAssertEqual([small.size, small.alignment], [24, 8])
    }

    // MARK: The corpus

    func testMaskUniformsMatchesLADsSwiftStruct() throws {
        let library = try ShaderTranslator.translate(Fixtures.text("shaderSource.metal"))
        let layout = try XCTUnwrap(library.structLayouts["CADMaskUniforms"])
        XCTAssertEqual(layout.members.map(\.name), ["modelViewProjection", "remap", "channel", "localSectionPlane"])
        XCTAssertEqual(layout.members.map(\.offset), [0, 64, 80, 96])
        XCTAssertEqual(layout.size, 112)
        XCTAssertEqual(layout.members.map(\.offset), [
            MemoryLayout<SwiftMaskUniforms>.offset(of: \.modelViewProjection), MemoryLayout<SwiftMaskUniforms>.offset(of: \.remap),
            MemoryLayout<SwiftMaskUniforms>.offset(of: \.channel), MemoryLayout<SwiftMaskUniforms>.offset(of: \.localSectionPlane),
        ])
        XCTAssertEqual(layout.size, MemoryLayout<SwiftMaskUniforms>.stride)
    }

    func testHighlightUniformsMatchesLADsSwiftStruct() throws {
        let library = try ShaderTranslator.translate(Fixtures.text("shaderSource.metal"))
        let layout = try XCTUnwrap(library.structLayouts["CADHighlightUniforms"])
        XCTAssertEqual(layout.members.map(\.offset), [0, 16, 32, 48, 64, 80, 84, 88, 92, 96])
        XCTAssertEqual([layout.size, layout.alignment], [112, 16])
        XCTAssertEqual(layout.members.map(\.offset), [
            MemoryLayout<SwiftHighlightUniforms>.offset(of: \.selected), MemoryLayout<SwiftHighlightUniforms>.offset(of: \.hover),
            MemoryLayout<SwiftHighlightUniforms>.offset(of: \.hoverHalo), MemoryLayout<SwiftHighlightUniforms>.offset(of: \.ink),
            MemoryLayout<SwiftHighlightUniforms>.offset(of: \.background), MemoryLayout<SwiftHighlightUniforms>.offset(of: \.referenceHeight),
            MemoryLayout<SwiftHighlightUniforms>.offset(of: \.verticesEnabled), MemoryLayout<SwiftHighlightUniforms>.offset(of: \.hasHighlights),
            MemoryLayout<SwiftHighlightUniforms>.offset(of: \.frameHeight), MemoryLayout<SwiftHighlightUniforms>.offset(of: \.highlightArea),
        ])
        XCTAssertEqual(layout.size, MemoryLayout<SwiftHighlightUniforms>.stride)
    }

    func testMixedMemberStructMatchesHandComputedOffsetsAndSwift() throws {
        let library = try ShaderTranslator.translate(Fixtures.text("runtime/probes.metal"))
        let layout = try XCTUnwrap(library.structLayouts["LayoutUniforms"])
        // By hand, from Metal's rules. Harness/d3dcheck.cpp writes its bytes at these same offsets.
        let expected: [(String, Int)] = [
            ("a", 0), ("b", 16), ("c", 32), ("d", 36), ("e", 48), ("f", 56), ("g", 60), ("m", 64), ("n", 128), ("h", 176),
            ("i", 192), ("j", 200), ("k", 208), ("l", 216),
        ]
        XCTAssertEqual(layout.members.map(\.name), expected.map(\.0))
        XCTAssertEqual(layout.members.map(\.offset), expected.map(\.1))
        XCTAssertEqual([layout.size, layout.alignment], [224, 16])

        typealias L = SwiftLayoutUniforms
        let swift: [Int?] = [
            MemoryLayout<L>.offset(of: \.a), MemoryLayout<L>.offset(of: \.b), MemoryLayout<L>.offset(of: \.c), MemoryLayout<L>.offset(of: \.d),
            MemoryLayout<L>.offset(of: \.e), MemoryLayout<L>.offset(of: \.f), MemoryLayout<L>.offset(of: \.g), MemoryLayout<L>.offset(of: \.m),
            MemoryLayout<L>.offset(of: \.n), MemoryLayout<L>.offset(of: \.h), MemoryLayout<L>.offset(of: \.i), MemoryLayout<L>.offset(of: \.j),
            MemoryLayout<L>.offset(of: \.k), MemoryLayout<L>.offset(of: \.l),
        ]
        XCTAssertEqual(layout.members.map(\.offset), swift)
        XCTAssertEqual(layout.size, MemoryLayout<L>.stride)
    }

    // MARK: Constant buffers

    func testEveryCbufferMemberCarriesItsMetalOffset() throws {
        let library = try ShaderTranslator.translate(Fixtures.text("runtime/probes.metal"))
        let hlsl = try XCTUnwrap(library.entryPoint(named: "layout_probe")).hlsl
        let expected = [
            "float mtl_b0_a : packoffset(c0);",
            "float3 mtl_b0_b : packoffset(c1);",
            "float mtl_b0_c : packoffset(c2);",
            "float3 mtl_b0_d : packoffset(c2.y);",
            "float2 mtl_b0_e : packoffset(c3);",
            "int mtl_b0_f : packoffset(c3.z);",
            "uint mtl_b0_g : packoffset(c3.w);",
            "row_major float4x4 mtl_b0_m : packoffset(c4);",
            "row_major float3x3 mtl_b0_n : packoffset(c8);",
            "int4 mtl_b0_h : packoffset(c11);",
            "float2 mtl_b0_i : packoffset(c12);",
            "float mtl_b0_j : packoffset(c12.z);",
            "uint2 mtl_b0_k : packoffset(c13);",
            "float mtl_b0_l : packoffset(c13.z);",
        ]
        let members = hlsl.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.contains("packoffset") }
        XCTAssertEqual(members, expected)
    }

    func testTheBindingReportsTheLayout() throws {
        let library = try ShaderTranslator.translate(Fixtures.text("shaderSource.metal"))
        let binding = try XCTUnwrap(library.entryPoint(named: "cad_highlight_overlay")?.binding(named: "u"))
        guard case .constantBuffer(let layout) = binding.kind else { return XCTFail("expected a constant buffer") }
        XCTAssertEqual(layout, library.structLayouts["CADHighlightUniforms"])
        XCTAssertEqual(layout.member(named: "highlightArea"), MemberLayout(name: "highlightArea", type: "int4", offset: 96, size: 16, alignment: 16))
        // A scalar behind `constant uint &` is a buffer too.
        let decorated = try XCTUnwrap(library.entryPoint(named: "cad_partial_composite")?.binding(named: "decorated"))
        XCTAssertEqual(decorated.kind, .constantBuffer(BufferLayout(typeName: "uint", size: 4, alignment: 4, members: [])))
    }

    private func cbufferError(_ members: String) -> String? {
        translationError("""
            struct U { \(members) };
            fragment float4 f(constant U &u [[buffer(0)]]) { return float4(0.0); }
            """)?.message
    }

    func testMembersThatHLSLCannotPlaceAreRejected() {
        XCTAssertEqual(cbufferError("float4 a; bool flag;"),
                       "'flag' of type 'bool' cannot be placed in a Direct3D constant buffer: a Metal bool is one byte, an HLSL bool is four")
        XCTAssertEqual(cbufferError("float2x2 m;"),
                       "'m' of type 'float2x2' cannot be placed in a Direct3D constant buffer: its columns are 8 bytes apart in Metal and 16 in HLSL")
        // Offset 12, twelve bytes long: it would cross from one 16-byte row into the next.
        XCTAssertEqual(cbufferError("float a; float b; float c; packed_float3 d;"),
                       "'d' of type 'packed_float3' cannot be placed in a Direct3D constant buffer: it would straddle a 16-byte row")
        XCTAssertEqual(cbufferError("float weights[4];"),
                       "'weights' of type 'float[4]' cannot be placed in a Direct3D constant buffer: HLSL starts every array element on a 16-byte row")
    }

    func testArraysAndNestedStructsThatHLSLCanPlace() throws {
        let library = try ShaderTranslator.translate("""
            struct Light { float3 direction; float intensity; float4 color; };
            struct U { float4 planes[3]; float4x4 bones[2]; Light light; float3 points[2]; };
            fragment float4 f(constant U &u [[buffer(3)]]) { return u.planes[1] + u.bones[1][2] + u.light.color * u.light.intensity + float4(u.points[1], 0.0); }
            """)
        let entry = try XCTUnwrap(library.entryPoint(named: "f"))
        for line in [
            "float4 mtl_b3_planes[3] : packoffset(c0);",
            "row_major float4x4 mtl_b3_bones[2] : packoffset(c3);",
            "float3 mtl_b3_light_direction : packoffset(c11);",
            "float mtl_b3_light_intensity : packoffset(c12);",
            "float4 mtl_b3_light_color : packoffset(c13);",
            "float3 mtl_b3_points[2] : packoffset(c14);",
            "u.light.intensity = mtl_b3_light_intensity;",
        ] {
            XCTAssertTrue(entry.hlsl.contains(line), "missing: \(line)\n\(entry.hlsl)")
        }
        XCTAssertEqual(entry.bindings.first?.register, "b3")
        try FXC.assertCompiles(entry, label: "layout-nested")
    }
}
