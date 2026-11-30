import Foundation
import WSUShaderTranslator
import XCTest
@testable import WSUMetal

/// The checks of the shader translator spike's C++ harness
/// (Spikes/ShaderTranslator/Harness/d3dcheck.cpp), made through the Metal
/// API: the translated shaders run on a Direct3D 11 device and their pixels
/// are compared with values worked out separately, several of them by hand.
/// Exact where the harness was exact.
///
/// Two of the harness's checks pinned down Direct3D behaviours the Metal
/// layer must hide (back faces culled by default; vertex ids counting from
/// 0). Here they check that the layer hides them.
final class SpikeChecksTests: MetalTestCase {
    private lazy var probes = library(Fixtures.text("runtime/probes.metal"))
    private lazy var corpus = library(Fixtures.text("shaderSource.metal"))

    // MARK: Reference arithmetic

    /// Column-major, like simd_float4x4 and a Metal float4x4: c[column][row].
    private struct Mat4 {
        var c = [[Float]](repeating: [0, 0, 0, 0], count: 4)
        func column(_ i: Int) -> [Float] { c[i] }
        var bytes: [Float] { c.flatMap { $0 } }
    }

    /// M * v: the linear combination of M's columns.
    private func multiply(_ m: Mat4, _ v: [Float]) -> [Float] {
        var result: [Float] = [0, 0, 0, 0]
        for row in 0..<4 { for column in 0..<4 { result[row] += m.c[column][row] * v[column] } }
        return result
    }

    /// v * M: v as a row vector; component i is dot(v, column i).
    private func multiply(_ v: [Float], _ m: Mat4) -> [Float] {
        var result: [Float] = [0, 0, 0, 0]
        for column in 0..<4 { for row in 0..<4 { result[column] += v[row] * m.c[column][row] } }
        return result
    }

    private func multiply(_ a: Mat4, _ b: Mat4) -> Mat4 {
        var result = Mat4()
        for column in 0..<4 { result.c[column] = multiply(a, b.column(column)) }
        return result
    }

    private func transposed(_ m: Mat4) -> Mat4 {
        var result = Mat4()
        for column in 0..<4 { for row in 0..<4 { result.c[column][row] = m.c[row][column] } }
        return result
    }

    private func close(_ actual: Float, _ expected: Float, _ tolerance: Float) -> Bool {
        if actual == expected { return true }
        if actual.isNaN || expected.isNaN { return false }
        return abs(actual - expected) <= tolerance * max(1, abs(expected))
    }

    private func close(_ actual: [Float], _ expected: [Float], _ tolerance: Float) -> Bool {
        zip(actual, expected).allSatisfy { close($0, $1, tolerance) }
    }

    /// Draws `probe_quad` with a fragment probe over a row of `count` float
    /// pixels and returns them.
    private func runProbe(_ fragment: String, count: Int, uniforms: [UInt8]? = nil,
                          texture: (any MTLTexture, Int)? = nil) -> [Float] {
        let state = pipeline(probes, "probe_quad", fragment, formats: [.rgba32Float])
        let target = makeTexture(.rgba32Float, count, 1)
        var uniforms = uniforms
        render(pass(target, clear: MTLClearColor(red: -1, green: -1, blue: -1, alpha: -1))) { encoder in
            encoder.setRenderPipelineState(state)
            if uniforms != nil {
                uniforms!.withUnsafeMutableBytes { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 0) }
            }
            if let (texture, index) = texture { encoder.setFragmentTexture(texture, index: index) }
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        return pixels(target, as: Float.self)
    }

    private func floatBytes(_ values: [Float]) -> [UInt8] { values.withUnsafeBytes { Array($0) } }

    // MARK: The matrix convention, by value

    func testMatrixConvention() {
        // The bytes a Swift MatrixUniforms { simd_float4x4 m, n; SIMD4<Float> v; simd_float3x3 r } holds.
        var m = Mat4(), n = Mat4()
        for column in 0..<4 { for row in 0..<4 { m.c[column][row] = Float(column * 4 + row + 1) } }
        n.c = [[1, 0, 2, 0], [0, 1, 0, 3], [-1, 0, 1, 0], [2, -2, 0, 1]]
        let v: [Float] = [1, 2, 3, 4]
        let r: [[Float]] = [[2, 0, 1], [1, 3, 0], [0, 1, 4]]   // r[column][row]
        var bytes = [Float](repeating: 999, count: 48)        // padding must never be read
        bytes.replaceSubrange(0..<16, with: m.bytes)
        bytes.replaceSubrange(16..<32, with: n.bytes)
        bytes.replaceSubrange(32..<36, with: v)
        for column in 0..<3 { bytes.replaceSubrange(36 + column * 4..<39 + column * 4, with: r[column]) }

        let result = runProbe("matrix_probe", count: 14, uniforms: floatBytes(bytes))
        func probe(_ index: Int, _ what: String, _ expected: [Float]) {
            let actual = Array(result[index * 4..<index * 4 + 4])
            XCTAssertTrue(close(actual, expected, 0), "matrix: \(what): got \(actual), expected \(expected)")
        }
        // By hand: M has columns (1,2,3,4) (5,6,7,8) (9,10,11,12) (13,14,15,16) and v = (1,2,3,4).
        probe(0, "M * v", [90, 100, 110, 120])
        probe(1, "v * M", [30, 70, 110, 150])
        probe(3, "M[1] is column 1", [5, 6, 7, 8])
        probe(4, "M[column][row]", [9, 3, 14, 8])
        probe(0, "M * v (reference)", multiply(m, v))
        probe(1, "v * M (reference)", multiply(v, m))
        probe(2, "(M * N) * v", multiply(multiply(m, n), v))
        probe(5, "transpose(M) * v", multiply(transposed(m), v))
        var built = Mat4()
        for column in 0..<4 { built.c[column] = m.c[3 - column] }
        probe(6, "float4x4(columns) * v", multiply(built, v))
        // r v.xyz = 1 (2,0,1) + 2 (1,3,0) + 3 (0,1,4) = (4, 9, 13); det r = 25.
        probe(7, "float3x3 * v.xyz, determinant", [4, 9, 13, 25])
        probe(8, "M *= N, column 2", multiply(m, n).column(2))
        probe(9, "v *= M", multiply(v, m))
        probe(10, "(M * 2)[1] + (M + N)[3]", (0..<4).map { m.c[1][$0] * 2 + m.c[3][$0] + n.c[3][$0] })
        probe(11, "float2x2 from scalars", [31, 42, 3, 4])
        probe(12, "float3x3(2) is diagonal", [2, 4, 6, 2])
        probe(13, "float2x3 * float2", [11, 14, 17, 0])
    }

    // MARK: Buffer layout

    func testBufferLayout() {
        // Offsets by Metal's rules:
        //   a float 0 | b float3 16 | c float 32 | d packed_float3 36 | e float2 48 | f int 56 | g uint 60
        //   m float4x4 64 | n float3x3 128 | h int4 176 | i float2 192 | j float 200 | k uint2 208 | l float 216
        //   size 224
        var bytes = [UInt8](repeating: 0xCD, count: 224)   // padding must never be read
        func put<T>(_ offset: Int, _ values: [T]) {
            values.withUnsafeBytes { bytes.replaceSubrange(offset..<offset + $0.count, with: $0) }
        }
        put(0, [Float(1.5)])
        put(16, [Float(2), 3, 4])
        put(32, [Float(5.5)])
        put(36, [Float(6), 7, 8])
        put(48, [Float(9), 10])
        put(56, [Int32(-7)])
        put(60, [UInt32(3_000_000_000)])
        for column in 0..<4 {
            let base = Float(column * 10)
            put(64 + column * 16, [100 + base, 101 + base, 102 + base, 103 + base])
        }
        for column in 0..<3 {
            let base = Float(column * 10)
            put(128 + column * 16, [200 + base, 201 + base, 202 + base])
        }
        put(176, [Int32(-1), 2, -3, 4])
        put(192, [Float(11), 12])
        put(200, [Float(13)])
        put(208, [Int32(14), 15])
        put(216, [Float(16)])

        let result = runProbe("layout_probe", count: 13, uniforms: bytes)
        func probe(_ index: Int, _ what: String, _ expected: [Float]) {
            let actual = Array(result[index * 4..<index * 4 + 4])
            XCTAssertTrue(close(actual, expected, 0), "layout: \(what): got \(actual), expected \(expected)")
        }
        probe(0, "floats a, c, j, l", [1.5, 5.5, 13, 16])
        probe(1, "float3 b at 16", [2, 3, 4, 0])
        probe(2, "packed_float3 d at 36", [6, 7, 8, 0])
        probe(3, "float2 e at 48 and i at 192", [9, 10, 11, 12])
        probe(4, "int f, uint g, uint2 k", [-7, 3_000_000_000, 14, 15])
        probe(5, "int4 h at 176", [-1, 2, -3, 4])
        for column in 0..<4 {
            let base = Float(column * 10)
            probe(6 + column, "float4x4 m column \(column)", [100 + base, 101 + base, 102 + base, 103 + base])
        }
        for column in 0..<3 {
            let base = Float(column * 10)
            probe(10 + column, "float3x3 n column \(column)", [200 + base, 201 + base, 202 + base, 0])
        }
    }

    // MARK: Textures: read() and the size queries

    func testTextureAccess() {
        // A 7 x 3 texture whose texel (x, y) holds (x, y, 10 x + y, 1).
        let width = 7, height = 3
        var texels: [Float] = []
        for y in 0..<height { for x in 0..<width { texels += [Float(x), Float(y), Float(10 * x + y), 1] } }
        let source = makeTexture(.rgba32Float, width, height, usage: .shaderRead)
        texels.withUnsafeBytes {
            source.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: width * 16)
        }
        let result = runProbe("texture_probe", count: 4, texture: (source, 1))
        XCTAssertEqual(Array(result[0..<4]), [7, 3, 0, 0], "texture: get_width() and get_height()")
        for probe in 1..<4 {
            XCTAssertEqual(Array(result[probe * 4..<probe * 4 + 4]), [Float(probe), 2, Float(10 * probe + 2), 1],
                           "texture: read(uint2) returns texel (\(probe),2)")
        }
    }

    // MARK: A vertex transformed by a known matrix lands on the expected pixel

    /// LAD's MaskUniforms, as Swift lays it out: 112 bytes.
    private struct MaskUniforms {
        var modelViewProjection = [Float](repeating: 0, count: 16)   // [column][row]
        var remap: [Float] = [-1, -1, 1, 1]
        var channel: [Float] = [1, 0, 1, 1]
        var localSectionPlane: [Float] = [0, 0, 0, -1]
        var bytes: [Float] { modelViewProjection + remap + channel + localSectionPlane }
    }

    private static let maskSize = 64

    private func placementUniforms() -> MaskUniforms {
        // Scale by (1/4, 1/2, 1), then translate by (0.40625, 1.71875, 0.5), with w = 2.
        var uniforms = MaskUniforms()
        uniforms.modelViewProjection[0] = 0.25
        uniforms.modelViewProjection[5] = 0.5
        uniforms.modelViewProjection[10] = 1
        uniforms.modelViewProjection[12] = 0.40625
        uniforms.modelViewProjection[13] = 1.71875
        uniforms.modelViewProjection[14] = 0.5
        uniforms.modelViewProjection[15] = 2
        return uniforms
    }

    /// Draws three packed_float3 points with LAD's seed pipeline and returns
    /// the pixels of the 64 x 64 target.
    private func drawMask(_ uniforms: MaskUniforms, vertexShader: String = "cad_mask_vertex", indices: [UInt32]? = nil,
                          count: Int = 3, start: Int = 0) -> [UInt8] {
        let state = pipeline(corpus, vertexShader, "cad_mask_fragment", formats: [.rgba8Unorm])
        let target = makeTexture(.rgba8Unorm, Self.maskSize, Self.maskSize)
        // For p = (0.5, -1, 0.25): clip = (0.53125, 1.21875, 0.75, 2), NDC (0.265625, 0.609375):
        // x = 40.5 and y = 12.5 on a 64-pixel target, the centre of pixel (40, 12).
        // Likewise (-4.5, -5.75) lands on (20, 50) and (-8.25, -0.125) on (5, 5).
        let positions: [Float] = [0.5, -1, 0.25, -4.5, -5.75, 0.25, -8.25, -0.125, 0.25]
        var bytes = uniforms.bytes
        render(pass(target)) { encoder in
            encoder.setRenderPipelineState(state)
            encoder.setVertexBuffer(buffer(positions), offset: 0, index: 0)
            encoder.setVertexBytes(&bytes, length: 112, index: 1)
            encoder.setFragmentBytes(&bytes, length: 112, index: 1)
            if let indices {
                encoder.drawIndexedPrimitives(type: .point, indexCount: indices.count, indexType: .uint32,
                                              indexBuffer: buffer(indices), indexBufferOffset: 0)
            } else {
                encoder.drawPrimitives(type: .point, vertexStart: start, vertexCount: count)
            }
        }
        return pixels(target, as: UInt8.self)
    }

    /// Exactly the listed pixels carry the channel colour (1, 0, 1, 1).
    private func verify(_ pixels: [UInt8], _ expected: [[Int]], _ name: String, file: StaticString = #filePath, line: UInt = #line) {
        let lit = litPixels(pixels, width: Self.maskSize)
        XCTAssertEqual(Set(lit), Set(expected), "\(name): lit pixels \(lit)", file: file, line: line)
        for point in expected {
            XCTAssertEqual(pixel(pixels, point[0], point[1], width: Self.maskSize), [255, 0, 255, 255], "\(name) at \(point)",
                           file: file, line: line)
        }
    }

    func testVertexPlacement() {
        let uniforms = placementUniforms()
        verify(drawMask(uniforms), [[40, 12], [20, 50], [5, 5]], "placement: three points land on (40,12) (20,50) (5,5)")
        // Indexed, as LAD draws faces and edges: the vertex id is the index value.
        verify(drawMask(uniforms, indices: [2, 0]), [[5, 5], [40, 12]], "placement: indexed draw pulls vertices 2 and 0 only")
        // cad_mask_clip's remap stretches an NDC sub-rectangle over the viewport: (5,5) moves to (20,20)
        // and the others leave the target.
        var remapped = uniforms
        remapped.remap = [-1.1484375, 0.1484375, -0.1484375, 1.1484375]
        verify(drawMask(remapped), [[20, 20]], "placement: remap moves (5,5) to (20,20) and the others off the target")
        // A positive section distance discards every fragment.
        var clipped = uniforms
        clipped.localSectionPlane = [0, 0, 0, 1]
        verify(drawMask(clipped), [], "placement: discard_fragment() removes points beyond the section plane")
        // Metal's vertex_id counts from the draw's first vertex. Direct3D's
        // does not; the Metal layer passes the first vertex in.
        verify(drawMask(uniforms, count: 1, start: 2), [[5, 5]], "placement: a draw of one vertex starting at 2 pulls vertex 2")
        verify(drawMask(uniforms, count: 2, start: 1), [[20, 50], [5, 5]], "placement: a draw starting at 1 pulls vertices 1 and 2")
    }

    /// LAD's seed pipeline for vertices, whose function writes [[point_size]]:
    /// the points go through the generated geometry shader and land on the
    /// same pixels.
    func testPointsThatWriteTheirSizeLandOnTheSamePixels() {
        verify(drawMask(placementUniforms(), vertexShader: "cad_point_vertex"), [[40, 12], [20, 50], [5, 5]],
               "placement: cad_point_vertex's points land on (40,12) (20,50) (5,5)")
    }

    // MARK: Stage plumbing

    func testStagePlumbing() {
        // `const device float3 *`: 16 bytes per element in Metal. The fourth float is padding.
        let positions = buffer([Float](arrayLiteral: 0.5, -1, 0.25, 777, -4.5, -5.75, 0.25, 777))
        var transform = [Float](repeating: 0, count: 16)
        transform[0] = 0.25; transform[5] = 0.5; transform[10] = 1
        transform[12] = 0.40625; transform[13] = 1.71875; transform[14] = 0.5; transform[15] = 2
        func run(_ fragment: String) -> [Float] {
            let state = pipeline(probes, "plumbing_vertex", fragment, formats: [.rgba32Float])
            let target = makeTexture(.rgba32Float, Self.maskSize, Self.maskSize)
            render(pass(target)) { encoder in
                encoder.setRenderPipelineState(state)
                encoder.setVertexBuffer(positions, offset: 0, index: 0)
                encoder.setVertexBytes(&transform, length: 64, index: 1)
                encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: 2)
            }
            return pixels(target, as: Float.self)
        }
        var result = run("plumbing_fragment")
        // uv = position.xy, tag = vertex id + 7, and Metal's position.w is 1/w = 0.5.
        XCTAssertEqual(pixel(result, 40, 12, width: Self.maskSize), [0.5, -1, 7, 0.5], "plumbing: varyings, flat int and 1/w at (40,12)")
        XCTAssertEqual(pixel(result, 20, 50, width: Self.maskSize), [-4.5, -5.75, 8, 0.5], "plumbing: varyings, flat int and 1/w at (20,50)")
        result = run("position_fragment")
        // Window position: pixel centre, depth 0.75 / 2, and 1/w.
        XCTAssertTrue(close(pixel(result, 40, 12, width: Self.maskSize), [40.5, 12.5, 0.375, 0.5], 1e-6),
                      "plumbing: fragment [[position]] is (x + 0.5, y + 0.5, depth, 1/w): \(pixel(result, 40, 12, width: Self.maskSize))")
        // A fragment input that names fewer members than the vertex function produces.
        result = run("short_fragment")
        XCTAssertEqual(pixel(result, 40, 12, width: Self.maskSize), [0.5, -1, 40.5, 12.5],
                       "plumbing: a fragment input naming a leading run of the varyings links")
    }

    // MARK: LAD's full-screen passes

    func testContourPass() {
        let size = 16
        // A coverage mask: a filled block in red, an L shape in green, both reaching the edges of the
        // 12 x 13 region; the shader clamps its neighbour reads to the region.
        var mask = [UInt8](repeating: 0, count: size * size * 4)
        for y in 0..<size {
            for x in 0..<size {
                if x >= 3 && x <= 11 && y <= 7 { mask[(y * size + x) * 4] = 255 }
                if (x <= 10 && y >= 9 && y <= 12) || (x <= 3 && y >= 4 && y <= 12) { mask[(y * size + x) * 4 + 1] = 255 }
            }
        }
        func covered(_ x: Int, _ y: Int, _ channel: Int) -> Bool { mask[(y * size + x) * 4 + channel] >= 128 }
        let maskTexture = makeTexture(.rgba8Unorm, size, size, usage: .shaderRead)
        mask.withUnsafeBytes {
            maskTexture.replace(region: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: size * 4)
        }
        // The quad covers pixel columns 2..13 and rows 1..13.
        var rect: [Float] = [-0.75, -0.75, 0.75, 0.875]
        var region: [Int32] = [2, 1, 12, 13]
        let state = pipeline(corpus, "cad_quad", "cad_contour", formats: [.rgba8Unorm])
        let target = makeTexture(.rgba8Unorm, size, size)
        func draw(cull: MTLCullMode?) -> [UInt8] {
            render(pass(target, clear: MTLClearColor(red: 1, green: 1, blue: 1, alpha: 1))) { encoder in
                encoder.setRenderPipelineState(state)
                if let cull { encoder.setCullMode(cull) }
                encoder.setVertexBytes(&rect, length: 16, index: 0)
                encoder.setFragmentTexture(maskTexture, index: 0)
                encoder.setFragmentBytes(&region, length: 16, index: 0)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
            return pixels(target, as: UInt8.self)
        }
        let result = draw(cull: nil)
        var mismatches: [String] = []
        for y in 0..<size {
            for x in 0..<size {
                var expected: [UInt8] = [255, 255, 255, 255]   // the clear colour, outside the quad
                if x >= 2 && x < 14 && y >= 1 && y < 14 {
                    let lastX = Int(region[2]) - 1, lastY = Int(region[3]) - 1
                    let px = min(max(x - Int(region[0]), 0), lastX), py = min(max(y - Int(region[1]), 0), lastY)
                    for channel in 0..<2 {
                        let here = covered(px, py, channel)
                        let interior = here && covered(max(px - 1, 0), py, channel) && covered(min(px + 1, lastX), py, channel)
                            && covered(px, max(py - 1, 0), channel) && covered(px, min(py + 1, lastY), channel)
                        expected[channel] = here && !interior ? 255 : 0
                    }
                    expected[2] = 0
                    expected[3] = 0
                }
                let actual = pixel(result, x, y, width: size)
                if actual != expected { mismatches.append("(\(x),\(y)) got \(actual) expected \(expected)") }
            }
        }
        XCTAssertEqual(mismatches, [], "pass: cad_quad + cad_contour matches the reference on all 256 pixels")
        // Metal does not cull by default, so the counter-clockwise strip drew. Culling back faces, which
        // a counter-clockwise triangle is under Metal's default clockwise front face, removes it.
        XCTAssertTrue(draw(cull: .back).allSatisfy { $0 == 255 }, "cull mode: a counter-clockwise quad is culled as a back face")
    }

    /// LAD's HighlightUniforms, as Swift lays it out: five SIMD4<Float>, four Float, one SIMD4<Int32>.
    private struct HighlightUniforms {
        var selected: [Float] = [0.9, 0.6, 0.2, 1]
        var hover: [Float] = [0.95, 0.7, 0.4, 0.9]
        var hoverHalo: [Float] = [1, 0.9, 0.8, 0.5]
        var ink: [Float] = [0.02, 0.03, 0.05, 0.8]
        var background: [Float] = [0.07, 0.09, 0.11, 1]
        var referenceHeight: Float = 24
        var verticesEnabled: Float = 1
        var hasHighlights: Float = 1
        var frameHeight: Float = 18   // scale 0.75
        var highlightArea: [Int32] = [0, 0, 23, 23]

        var bytes: [UInt8] {
            let floats = selected + hover + hoverHalo + ink + background + [referenceHeight, verticesEnabled, hasHighlights, frameHeight]
            return floats.withUnsafeBytes { Array($0) } + highlightArea.withUnsafeBytes { Array($0) }
        }
    }

    private struct Image {
        var width: Int
        var height: Int
        var data: [Float]
        init(_ width: Int, _ height: Int) {
            self.width = width
            self.height = height
            data = [Float](repeating: 0, count: width * height * 4)
        }
        func at(_ x: Int, _ y: Int) -> [Float] {
            guard x >= 0, y >= 0, x < width, y < height else { return [0, 0, 0, 0] }
            return Array(data[(y * width + x) * 4..<(y * width + x) * 4 + 4])
        }
        mutating func set(_ x: Int, _ y: Int, _ value: [Float]) { data.replaceSubrange((y * width + x) * 4..<(y * width + x) * 4 + 4, with: value) }
    }

    private func texture(_ image: Image, test: MetalTestCase) -> any MTLTexture {
        let texture = test.makeTexture(.rgba32Float, image.width, image.height, usage: .shaderRead)
        image.data.withUnsafeBytes {
            texture.replace(region: MTLRegionMake2D(0, 0, image.width, image.height), mipmapLevel: 0, withBytes: $0.baseAddress!,
                            bytesPerRow: image.width * 16)
        }
        return texture
    }

    private func highlightScale(_ u: HighlightUniforms) -> Float { min(8, max(0.125, u.frameHeight / max(u.referenceHeight, 1))) }

    private func highlightRadius(_ scale: Float, _ u: HighlightUniforms) -> Int {
        let maximumRadius: Float = u.verticesEnabled > 0.5 ? 6 : 2.75
        return min(49, Int((maximumRadius * scale + 0.5).rounded(.up)))
    }

    /// cad_highlight_horizontal, from the Metal source.
    private func referenceHorizontal(_ seeds: Image, _ u: HighlightUniforms) -> Image {
        var result = Image(seeds.width, seeds.height)
        for y in 0..<seeds.height {
            for x in 0..<seeds.width {
                let lastColumn = Int(u.highlightArea[2] - u.highlightArea[0])
                let radius = highlightRadius(highlightScale(u), u)
                var best: [Float] = [65504, 65504, 65504, 65504]
                for dx in max(-radius, -x)...min(radius, lastColumn - x) {
                    let seed = seeds.at(x + dx, y)
                    let distance = Float(dx) * Float(dx)
                    if seed[0] > 0.01 { best[0] = min(best[0], distance) }
                    if seed[1] > 0.01 { best[1] = min(best[1], distance) }
                    if u.verticesEnabled > 0.5 {
                        if seed[2] > 0.01 { best[2] = min(best[2], distance) }
                        if seed[3] > 0.01 { best[3] = min(best[3], distance) }
                    }
                }
                result.set(x, y, best)
            }
        }
        return result
    }

    /// cad_distances and cad_highlight, from the Metal source.
    private func referenceHighlight(_ localX: Int, _ localY: Int, _ horizontal: Image, _ scale: Float, _ u: HighlightUniforms) -> [Float] {
        let radius = highlightRadius(scale, u)
        let lastRow = Int(u.highlightArea[3] - u.highlightArea[1])
        var best: [Float] = [65504, 65504, 65504, 65504]
        for dy in max(-radius, -localY)...min(radius, lastRow - localY) {
            let sample = horizontal.at(localX, localY + dy)
            for i in 0..<4 { best[i] = min(best[i], sample[i] + Float(dy) * Float(dy)) }
        }
        let distance = best.map { $0.squareRoot() }
        var color: [Float] = [0, 0, 0]
        var transmittance: Float = 1
        func layer(_ style: [Float], _ coverage: Float) {
            let alpha = coverage * style[3]
            for i in 0..<3 { color[i] = color[i] + (style[i] - color[i]) * alpha }
            transmittance *= 1 - alpha
        }
        func saturate(_ value: Float) -> Float { min(1, max(0, value)) }
        layer(u.hoverHalo, saturate(2.5 * scale + 0.5 - distance[1]))
        layer(u.hover, saturate(1.5 * scale + 0.5 - distance[1]))
        if u.verticesEnabled > 0.5 {
            layer(u.hoverHalo, saturate(5.5 * scale + 0.5 - distance[3]))
            layer(u.hover, saturate(3.5 * scale + 0.5 - distance[3]))
        }
        layer(u.ink, saturate(2.75 * scale + 0.5 - distance[0]))
        layer(u.selected, saturate(2.0 * scale + 0.5 - distance[0]))
        if u.verticesEnabled > 0.5 {
            layer(u.ink, saturate(6.0 * scale + 0.5 - distance[2]))
            layer(u.selected, saturate(4.5 * scale + 0.5 - distance[2]))
        }
        return color + [1 - transmittance]
    }

    /// Two of LAD's passes in one command buffer, the second reading the
    /// first's render target, as LAD does.
    func testHighlightAndTranslucentCompositePasses() {
        let size = 24
        let u = HighlightUniforms()
        var uniformBytes = u.bytes
        XCTAssertEqual(uniformBytes.count, 112)

        // Seeds: RG are selected and hovered edges, BA selected and hovered vertices.
        var seeds = Image(size, size)
        for i in 4..<20 { seeds.set(i, 6, [1, 0, 0, 0]) }
        for i in 3..<15 { seeds.set(12, i + 6, [0, 1, 0, 0]) }
        seeds.set(19, 6, [1, 0, 1, 0])
        seeds.set(5, 17, [0, 0, 0, 1])

        var accumulated = Image(size, size), revealage = Image(size, size), decorations = Image(size, size)
        for y in 0..<size {
            for x in 0..<size {
                let face = x >= 6 && x < 18 && y >= 8 && y < 20
                let weight: Float = face ? 0.56 : 0
                accumulated.set(x, y, [0.3 * weight, 0.5 * weight, 0.7 * weight, weight])
                revealage.set(x, y, [face ? 0.5184 : 1, 0, 0, 0])
                decorations.set(x, y, y == 8 && x >= 6 && x < 18 ? [0.01, 0.02, 0.03, 0.75] : [0, 0, 0, 0])
            }
        }

        let horizontalState = pipeline(corpus, "cad_quad", "cad_highlight_horizontal", formats: [.rgba32Float])
        let compositeState = pipeline(corpus, "cad_quad", "cad_translucent_composite", formats: [.rgba32Float])
        let horizontalTarget = makeTexture(.rgba32Float, size, size)
        let compositeTarget = makeTexture(.rgba32Float, size, size)
        var fullScreen: [Float] = [-1, -1, 1, 1]
        let commandBuffer = queue.makeCommandBuffer()!
        let clear = MTLClearColor(red: -1, green: -1, blue: -1, alpha: -1)
        var encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass(horizontalTarget, clear: clear))!
        encoder.setRenderPipelineState(horizontalState)
        encoder.setVertexBytes(&fullScreen, length: 16, index: 0)
        encoder.setFragmentTexture(texture(seeds, test: self), index: 0)
        encoder.setFragmentBytes(&uniformBytes, length: 112, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass(compositeTarget, clear: clear))!
        encoder.setRenderPipelineState(compositeState)
        encoder.setVertexBytes(&fullScreen, length: 16, index: 0)
        encoder.setFragmentTexture(texture(accumulated, test: self), index: 0)
        encoder.setFragmentTexture(texture(revealage, test: self), index: 1)
        encoder.setFragmentTexture(texture(decorations, test: self), index: 2)
        encoder.setFragmentTexture(horizontalTarget, index: 3)
        encoder.setFragmentBytes(&uniformBytes, length: 112, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        let horizontal = referenceHorizontal(seeds, u)
        let horizontalPixels = pixels(horizontalTarget, as: Float.self)
        var mismatches = 0
        for y in 0..<size { for x in 0..<size where !close(pixel(horizontalPixels, x, y, width: size), horizontal.at(x, y), 0) { mismatches += 1 } }
        XCTAssertEqual(mismatches, 0, "pass: cad_quad + cad_highlight_horizontal matches the reference on all 576 pixels")

        let compositePixels = pixels(compositeTarget, as: Float.self)
        mismatches = 0
        var highlighted = 0
        var firstMismatch = ""
        for y in 0..<size {
            for x in 0..<size {
                let sum = accumulated.at(x, y)
                let reveal = min(1, max(0, revealage.at(x, y)[0]))
                let coverage = 1 - reveal
                let divisor = max(sum[3], 1e-5)
                var result: [Float] = [sum[0] / divisor * coverage + u.background[0] * reveal,
                                       sum[1] / divisor * coverage + u.background[1] * reveal,
                                       sum[2] / divisor * coverage + u.background[2] * reveal,
                                       coverage + u.background[3] * reveal]
                let decoration = decorations.at(x, y)
                let keep = 1 - min(1, max(0, decoration[3]))
                result = (0..<4).map { decoration[$0] + result[$0] * keep }
                let highlight = referenceHighlight(x, y, horizontal, highlightScale(u), u)
                if highlight[3] > 0 { highlighted += 1 }
                result = [highlight[0] + result[0] * (1 - highlight[3]), highlight[1] + result[1] * (1 - highlight[3]),
                          highlight[2] + result[2] * (1 - highlight[3]), result[3]]
                let actual = pixel(compositePixels, x, y, width: size)
                if !close(actual, result, 2e-5) {
                    if mismatches == 0 { firstMismatch = "(\(x),\(y)) got \(actual) expected \(result)" }
                    mismatches += 1
                }
            }
        }
        XCTAssertEqual(mismatches, 0, "pass: cad_quad + cad_translucent_composite matches the reference on all 576 pixels; \(firstMismatch)")
        XCTAssertGreaterThan(highlighted, 40)
    }

    // MARK: A SceneKit-style pass with spliced shader modifiers

    /// The SceneKit host shader with two of LAD's modifiers spliced in: one
    /// triangle, with vertex attributes through a vertex descriptor, three
    /// constant buffers and a depth target.
    func testSceneKitPass() throws {
        let modifiers: [ShaderModifierEntryPoint: String] = [
            .geometry: Fixtures.modifier("recessed-depth.geometry"), .fragment: Fixtures.modifier("translucent.fragment"),
        ]
        let program = try SceneKitShaderHost.translate(modifiers: modifiers)
        // The arguments buffer is filled by these offsets.
        XCTAssertEqual(program.argumentsLayout?.members.map(\.name), ["cadDepthRecess", "cadOpacity"])
        XCTAssertEqual(program.argumentsLayout?.members.map(\.offset), [0, 4])
        let library = library(try SceneKitShaderHost.splice(modifiers: modifiers).source)

        let vertexDescriptor = MTLVertexDescriptor()
        let formats: [MTLVertexFormat] = [.float3, .float3, .float4, .float4, .float2, .float2, .float2, .float2]
        let offsets = [0, 12, 24, 40, 56, 64, 72, 80]
        for (index, format) in formats.enumerated() {
            vertexDescriptor.attributes[index].format = format
            vertexDescriptor.attributes[index].offset = offsets[index]
            vertexDescriptor.attributes[index].bufferIndex = 3
        }
        vertexDescriptor.layouts[3].stride = 88
        let state = pipeline(library, SceneKitShaderHost.vertexFunction, SceneKitShaderHost.fragmentFunction, formats: [.rgba32Float],
                             depth: .depth32Float, vertexDescriptor: vertexDescriptor)
        let depthDescriptor = MTLDepthStencilDescriptor()
        depthDescriptor.depthCompareFunction = .less
        depthDescriptor.isDepthWriteEnabled = true
        let depthState = device.makeDepthStencilState(descriptor: depthDescriptor)!

        // A triangle two units in front of the camera, facing it, in one flat colour.
        var vertices = [Float](repeating: 0, count: 22 * 3)
        let corners: [[Float]] = [[-1, -1, -2], [1, -1, -2], [0, 1, -2]]
        for i in 0..<3 {
            let base = i * 22
            vertices.replaceSubrange(base..<base + 3, with: corners[i])
            vertices[base + 5] = 1                     // normal (0, 0, 1)
            vertices[base + 6] = 1; vertices[base + 9] = 1   // tangent (1, 0, 0, 1)
            vertices.replaceSubrange(base + 10..<base + 14, with: [0.2, 0.4, 0.6, 1])
        }
        let vertexBuffer = buffer(vertices)

        // Model and view are the identity; the projection is orthographic with depth = -z / 10.
        var identity = Mat4(), projection = Mat4(), inverseProjection = Mat4()
        for i in 0..<4 { identity.c[i][i] = 1; projection.c[i][i] = 1; inverseProjection.c[i][i] = 1 }
        projection.c[2][2] = -0.1
        inverseProjection.c[2][2] = -10
        // SCNSceneBuffer, 352 bytes; SCNNodeBuffer, 512 bytes.
        let size = 33   // odd, so that the centre pixel's centre is exactly NDC (0, 0)
        var frame = [Float](repeating: 0, count: 88)
        frame.replaceSubrange(0..<16, with: identity.bytes)
        frame.replaceSubrange(16..<32, with: identity.bytes)
        frame.replaceSubrange(32..<48, with: projection.bytes)
        frame.replaceSubrange(48..<64, with: projection.bytes)
        frame.replaceSubrange(64..<68, with: [0.25, 0.25, 0.25, 1])
        frame[76] = 1 / Float(size); frame[77] = 1 / Float(size)
        frame[80] = Float(size); frame[81] = Float(size)
        var node = [Float](repeating: 0, count: 128)
        for i in 0..<5 { node.replaceSubrange(i * 16..<i * 16 + 16, with: identity.bytes) }
        node.replaceSubrange(80..<96, with: projection.bytes)
        node.replaceSubrange(96..<112, with: inverseProjection.bytes)

        let target = makeTexture(.rgba32Float, size, size)
        let depth = makeTexture(.depth32Float, size, size)
        func draw(depthRecess: Float, opacity: Float) -> (color: [Float], corner: [Float], depth: Float) {
            var arguments: [Float] = [depthRecess, opacity]
            let pass = pass(target, clear: MTLClearColor(red: -1, green: -1, blue: -1, alpha: -1))
            pass.depthAttachment.texture = depth
            pass.depthAttachment.loadAction = .clear
            pass.depthAttachment.clearDepth = 1
            pass.depthAttachment.storeAction = .store
            render(pass) { encoder in
                encoder.setRenderPipelineState(state)
                encoder.setDepthStencilState(depthState)
                encoder.setVertexBuffer(vertexBuffer, offset: 0, index: 3)
                encoder.setVertexBytes(&frame, length: 352, index: 0)
                encoder.setFragmentBytes(&frame, length: 352, index: 0)
                encoder.setVertexBytes(&node, length: 512, index: 1)
                encoder.setFragmentBytes(&node, length: 512, index: 1)
                encoder.setVertexBytes(&arguments, length: 8, index: 2)
                encoder.setFragmentBytes(&arguments, length: 8, index: 2)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            }
            let colors = pixels(target, as: Float.self)
            let depths = pixels(depth, as: Float.self, components: 1)
            return (pixel(colors, 16, 16, width: size), pixel(colors, 0, 0, width: size), depths[16 * size + 16])
        }

        // At the centre the stub lighting gives diffuse * (ambient + 1) = (0.25, 0.5, 0.75) with alpha 1;
        // the translucent modifier multiplies the whole colour by cadOpacity = 0.5.
        var result = draw(depthRecess: 0.5, opacity: 0.5)
        XCTAssertTrue(close(result.color, [0.125, 0.25, 0.375, 0.5], 1e-5),
                      "scenekit: translucent fragment modifier scales the lit colour by cadOpacity: \(result.color)")
        XCTAssertEqual(result.corner, [-1, -1, -1, -1], "scenekit: pixels outside the triangle keep the clear colour")
        // The geometry modifier pushes the vertex 0.5 further from the eye in view space: z = -2.5, depth 0.25.
        XCTAssertTrue(close(result.depth, 0.25, 1e-6), "scenekit: recessed-depth geometry modifier moves depth from 0.2 to 0.25: \(result.depth)")
        result = draw(depthRecess: 0, opacity: 1)
        XCTAssertTrue(close(result.color, [0.25, 0.5, 0.75, 1], 1e-5) && close(result.depth, 0.2, 1e-6),
                      "scenekit: with cadDepthRecess 0 and cadOpacity 1 the surface is unmodified at depth 0.2: \(result)")
    }
}
