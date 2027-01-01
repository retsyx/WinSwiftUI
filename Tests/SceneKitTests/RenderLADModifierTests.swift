import Foundation
import XCTest
@testable import WSUSceneKit

/// LAD's own shader modifiers, read from its sources when the test runs, on
/// the materials and geometries LAD puts them on: they must compile and draw.
///
/// The sources are found through `WSU_LAD_UPSTREAM` (LAD's `Sources/LAD`
/// folder), else at `Apps/LAD/Upstream/Sources/LAD` in this checkout or, from
/// a git worktree under `.worktrees`, in the main checkout. Without them the
/// test is skipped.
final class RenderLADModifierTests: RenderTestCase {
    private static let sources: URL? = {
        let fileManager = FileManager.default
        var candidates: [URL] = []
        if let path = ProcessInfo.processInfo.environment["WSU_LAD_UPSTREAM"] { candidates.append(URL(fileURLWithPath: path)) }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        candidates.append(root.appendingPathComponent("Apps/LAD/Upstream/Sources/LAD"))
        if root.deletingLastPathComponent().lastPathComponent == ".worktrees" {
            candidates.append(root.deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Apps/LAD/Upstream/Sources/LAD"))
        }
        return candidates.first { fileManager.fileExists(atPath: $0.appendingPathComponent("Viewport.swift").path) }
    }()

    private func source(_ file: String) throws -> String {
        guard let directory = Self.sources else { throw XCTSkip("LAD's sources are not checked out here") }
        return try String(contentsOf: directory.appendingPathComponent(file), encoding: .utf8)
    }

    /// The text of the multi-line string literal `name = """ … """` in a
    /// Swift file, or of the one the function `name(…)` returns, its
    /// indentation removed. Interpolations become the numbers they print in
    /// LAD: `CADSectionPlane.renderRoundoff` is 8 × Float.ulpOfOne, printed
    /// 9.536743e-07, `Float(CADStrokeGeometry.normalWidth)` is 1.6 and
    /// `leastOverlapWidth` is 2; `pixels` is the function's argument.
    private func literal(_ name: String, in file: String, pixels: String = "1.0") throws -> String {
        let lines = try source(file).components(separatedBy: "\n").map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
        guard let start = lines.firstIndex(where: {
            $0.contains(" \(name) = \"\"\"") || ($0.contains(" func \(name)(") && $0.hasSuffix("\"\"\""))
        }) else {
            XCTFail("no literal '\(name)' in \(file)")
            return ""
        }
        guard let end = lines[(start + 1)...].firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("\"\"\"") }) else {
            XCTFail("literal '\(name)' in \(file) does not end")
            return ""
        }
        let indentation = lines[end].prefix { $0 == " " }.count
        var text = lines[(start + 1)..<end].map { String($0.dropFirst(min(indentation, $0.prefix { $0 == " " }.count))) }
            .joined(separator: "\n")
        while let open = text.range(of: "\\(") {
            var depth = 1, index = open.upperBound
            while depth > 0, index < text.endIndex {
                if text[index] == "(" { depth += 1 }
                if text[index] == ")" { depth -= 1 }
                index = text.index(after: index)
            }
            let expression = text[open.lowerBound..<index]
            let value = expression.contains("renderRoundoff") ? "9.536743e-07" : expression.contains("normalWidth") ? "1.6"
                : expression.contains("leastOverlapWidth") ? "2.0" : expression.contains("pixels") ? pixels : "1.0"
            text.replaceSubrange(open.lowerBound..<index, with: value)
        }
        return text + "\n"
    }

    /// The string a line `+ "…"` after `name = base` adds, as LAD builds its
    /// hatching modifiers.
    private func suffix(of name: String, in file: String) throws -> String {
        let lines = try source(file).components(separatedBy: "\n")
        guard let start = lines.firstIndex(where: { $0.contains(" \(name) = ") }),
              let line = lines[(start + 1)...].first(where: { $0.contains("+ \"") }),
              let open = line.firstIndex(of: "\""), let close = line.lastIndex(of: "\""), open < close else {
            XCTFail("no suffix of '\(name)' in \(file)")
            return ""
        }
        return String(line[line.index(after: open)..<close])
    }

    /// Renders and returns how many pixels changed from the clear.
    @discardableResult
    private func draw(_ scene: SCNScene, _ renderer: SCNRenderer) -> Int {
        let target = target(samples: 4)
        render(renderer, into: target)
        let image = bytes(target.readable)
        return stride(from: 0, to: image.count, by: 4).filter { image[$0 + 3] != 0 }.count
    }

    /// A quad with normals, as LAD's solids have them.
    private func solidQuad(size: Float = 1) -> SCNGeometry {
        let h = size / 2
        return triangles([SIMD3(-h, -h, 0), SIMD3(h, -h, 0), SIMD3(h, h, 0), SIMD3(-h, h, 0)], indices: [0, 1, 2, 0, 2, 3],
                         normals: Array(repeating: SIMD3(0, 0, 1), count: 4), wideIndices: true)
    }

    func testTheFaceModifiersCompileAndDraw() throws {
        let opaque = try literal("opaqueFragment", in: "Viewport.swift")
        let translucent = try literal("translucentFragment", in: "Viewport.swift")
        let removal = try literal("translucentRemovalFragment", in: "Viewport.swift")
        let clipping = try literal("clipping", in: "CADViewportSectionRendering.swift")
        let plane = NSValue(scnVector4: SCNVector4(1, 0, 0, -10))
        for (fragment, blend, opacity) in [(opaque, SCNBlendMode.alpha, nil as Float?), (translucent, .add, 0.28),
                                           (removal, .add, 0.28)] {
            for sectioned in [false, true] {
                let (scene, _, renderer) = scene(orthographicScale: 1)
                let light = SCNNode()
                light.light = SCNLight()
                light.light!.type = .directional
                scene.rootNode.addChildNode(light)
                let material = SCNMaterial()
                material.lightingModel = .physicallyBased
                material.diffuse.contents = NSColor(srgbRed: 0.70, green: 0.75, blue: 0.80, alpha: 1)
                material.metalness.contents = 0.28
                material.roughness.contents = 0.42
                material.shaderModifiers = sectioned ? [.fragment: fragment, .surface: clipping] : [.fragment: fragment]
                if let opacity { material.setValue(NSNumber(value: opacity), forKey: "cadOpacity") }
                if sectioned { material.setValue(plane, forKey: "cadSectionPlane") }
                material.blendMode = blend
                add(solidQuad(), material, to: scene)
                let drawn = draw(scene, renderer)
                if fragment == removal {
                    // It subtracts from what is there: nothing, so nothing shows.
                    XCTAssertEqual(drawn, 0)
                } else {
                    XCTAssertGreaterThan(drawn, 800, "sectioned \(sectioned)")
                }
            }
        }
    }

    func testTheCopiesModifiersCompileAndDraw() throws {
        let revealage = try literal("revealageFragment", in: "Viewport.swift")
        let recess = try literal("recessedDepthGeometry", in: "CADViewportPasses.swift")
        let (scene, _, renderer) = scene(orthographicScale: 1)
        // A depth-only copy, recessed, drawn first; then a transmittance copy.
        let depth = SCNMaterial()
        depth.lightingModel = .constant
        depth.colorBufferWriteMask = []
        depth.isDoubleSided = true
        depth.shaderModifiers = [.geometry: recess]
        depth.setValue(NSNumber(value: Float(0.01)), forKey: "cadDepthRecess")
        add(solidQuad(), depth, to: scene).renderingOrder = -1_000_000
        let transmittance = SCNMaterial()
        transmittance.lightingModel = .constant
        transmittance.isDoubleSided = true
        transmittance.shaderModifiers = [.fragment: revealage]
        transmittance.setValue(NSNumber(value: Float(0.28)), forKey: "cadOpacity")
        transmittance.blendMode = .multiply
        transmittance.writesToDepthBuffer = false
        transmittance.readsFromDepthBuffer = false
        add(solidQuad(size: 0.5), transmittance, to: scene)
        // Revealage: cleared to 1, multiplied by 1 - 0.28 where the copy is.
        let target = target(.r16Float, samples: 4)
        render(renderer, into: target, clear: MTLClearColor(red: 1, green: 1, blue: 1, alpha: 1))
        let values = halves(target.readable, channels: 1)
        XCTAssertEqual(values[32 * 64 + 32], 0.72, accuracy: 0.001)
        XCTAssertEqual(values[2 * 64 + 2], 1)
    }

    func testTheStrokeModifiersCompileAndDrawOnTheirGeometry() throws {
        let stroke = try literal("modifier", in: "CADStrokeGeometry.swift")
        let clipping = try literal("sectionClipping", in: "CADStrokeGeometry.swift")
        for sectioned in [false, true] {
            let (scene, _, renderer) = scene(orthographicScale: 1)
            // One ribbon from (-0.5, 0, 0) to (0.5, 0, 0), as CADStrokeGeometry
            // prepares it: two columns at each end, the direction as the
            // normal, (across, along) in the first texture coordinates and no
            // surface normals in the other three.
            let start = SCNVector3(-0.5, 0, 0), end = SCNVector3(0.5, 0, 0)
            let direction = SCNVector3(1, 0, 0)
            let coordinates = [CGPoint(x: -1, y: -1), CGPoint(x: 1, y: -1), CGPoint(x: -1, y: 1), CGPoint(x: 1, y: 1)]
            let zero = Array(repeating: CGPoint.zero, count: 4)
            let geometry = SCNGeometry(
                sources: [SCNGeometrySource(vertices: [start, start, end, end]),
                          SCNGeometrySource(normals: Array(repeating: direction, count: 4)),
                          SCNGeometrySource(textureCoordinates: coordinates), SCNGeometrySource(textureCoordinates: zero),
                          SCNGeometrySource(textureCoordinates: zero), SCNGeometrySource(textureCoordinates: zero)],
                elements: [SCNGeometryElement(indices: [Int32(0), 1, 2, 2, 1, 3], primitiveType: .triangles)])
            geometry.shaderModifiers = sectioned ? [.geometry: stroke, .fragment: clipping] : [.geometry: stroke]
            geometry.setValue(NSNumber(value: 64.0), forKey: "cadEdgeViewportHeight")
            geometry.setValue(NSNumber(value: 1.0), forKey: "cadEdgeJoinsEnabled")
            // Sectioned, the plane x = 0 keeps x < 0 (LAD discards where the
            // distance is positive).
            geometry.setValue(NSValue(scnVector4: SCNVector4(sectioned ? 1 : 0, 0, 0, 0)), forKey: "cadStrokeSectionPlane")
            let material = constant(0.025, 0.035, 0.05)
            material.isDoubleSided = true
            material.writesToDepthBuffer = false
            add(geometry, material, to: scene)
            let target = target(samples: 4)
            render(renderer, into: target)
            let image = bytes(target.readable)
            // A ribbon 1.6 pixels wide centred on y = 0, the line between
            // pixel rows 31 and 32: three of each row's four samples.
            let left = [rgba(image, 24, 31, width: 64)[3], rgba(image, 24, 32, width: 64)[3]]
            let right = [rgba(image, 40, 31, width: 64)[3], rgba(image, 40, 32, width: 64)[3]]
            XCTAssertTrue(left.contains { $0 > 100 }, "left half, sectioned \(sectioned): \(left)")
            XCTAssertEqual(right.contains { $0 > 100 }, !sectioned, "right half, sectioned \(sectioned): \(right)")
            XCTAssertEqual(rgba(image, 32, 20, width: 64), [0, 0, 0, 0], "well off the ribbon")
        }
    }

    func testTheSectionCapModifiersCompileAndDraw() throws {
        let pattern = try literal("hatchPattern", in: "CADViewportSectionRendering.swift")
        let hatching = pattern + (try suffix(of: "hatching", in: "CADViewportSectionRendering.swift"))
        let hatchLines = pattern + (try suffix(of: "hatchLines", in: "CADViewportSectionRendering.swift"))
        for modifier in [hatching, hatchLines] {
            let (scene, _, renderer) = scene(orthographicScale: 1)
            let material = constant(0.59, 0.61, 0.64)
            material.isDoubleSided = true
            material.shaderModifiers = [.fragment: modifier]
            // Bands one tenth of a unit apart, across x.
            material.setValue(NSValue(scnVector4: SCNVector4(10, 0, 0, 0)), forKey: "cadSectionHatchAxis")
            add(solidQuad(), material, to: scene)
            let drawn = draw(scene, renderer)
            if modifier == hatching {
                XCTAssertGreaterThan(drawn, 900)
            } else {
                // Only the lines: some of the quad, not all of it.
                XCTAssertGreaterThan(drawn, 50)
                XCTAssertLessThan(drawn, 900)
            }
        }
    }

    /// A strip thinner than a pixel is drawn two points wide, in front of the
    /// surface it lies in, and one that is wide enough is not drawn at all.
    func testTheStripModifierWidensOnlyWhatIsTooThin() throws {
        let file = "CADViewportSectionRendering.swift"
        let widening = try literal("widening", in: file)
        let isOpen = "dot(cross(cadViewAlong, cadViewAcross), cadParallel ? float3(0.0, 0.0, 1.0) : -cadView.xyz) > 0.0"
        let lifted = widening + (try literal("lift", in: file, pixels: "(\(isOpen) ? 8.0 : 1.0)"))
        for modifier in [widening, lifted] {
            for projection in ["parallel", "perspective"] {
                // Both show two units in 64 pixels' height at the strip.
                let (scene, _, renderer) = projection == "parallel" ? scene(orthographicScale: 1)
                    : scene(orthographicScale: nil, fieldOfView: 2 * atan(0.1) * 180 / .pi)
                for (width, rows) in [(Float(0.001), 2), (0.25, 0)] {
                    let strip = strip(from: -0.5, to: 0.5, width: width)
                    let material = constant(1, 0, 0)
                    material.shaderModifiers = [.geometry: modifier]
                    material.setValue(NSNumber(value: 64.0), forKey: "cadStripViewportHeight")
                    let node = add(strip, material, to: scene)
                    let target = target()
                    render(renderer, into: target)
                    node.removeFromParentNode()
                    let image = bytes(target.readable)
                    let column = (0..<64).filter { rgba(image, 32, $0, width: 64)[0] > 200 }
                    XCTAssertEqual(column, rows == 0 ? [] : [31, 32], "\(projection), lifted \(modifier == lifted), \(width) wide")
                    let all = stride(from: 0, to: image.count, by: 4).filter { image[$0 + 3] != 0 }.count
                    XCTAssertEqual(all, 32 * rows, "\(projection), lifted \(modifier == lifted), \(width) wide")
                }
            }
        }
    }

    /// A strip along x in the plane z = 0 as LAD lays its corners out: both
    /// of an end on the middle line, with (side, kind), the widths here and at
    /// the other end, (length, normal x) and (normal y, normal z) as texture
    /// coordinates in one buffer.
    private func strip(from start: Float, to end: Float, width: Float) -> SCNGeometry {
        var corners: [Float] = []
        for (side, atStart) in [(Float(1), true), (-1, true), (-1, false), (1, false)] {
            corners += [atStart ? start : end, 0, 0, atStart ? 1 : -1, 0, 0, atStart ? side : -side, 0, width, width, end - start, 0, 0, 1]
        }
        let data = corners.withUnsafeBufferPointer { Data(buffer: $0) }
        func source(_ semantic: SCNGeometrySource.Semantic, _ components: Int, _ offset: Int) -> SCNGeometrySource {
            SCNGeometrySource(data: data, semantic: semantic, vectorCount: 4, usesFloatComponents: true, componentsPerVector: components,
                              bytesPerComponent: 4, dataOffset: offset * 4, dataStride: 56)
        }
        return SCNGeometry(sources: [source(.vertex, 3, 0), source(.normal, 3, 3), source(.texcoord, 2, 6), source(.texcoord, 2, 8),
                                     source(.texcoord, 2, 10), source(.texcoord, 2, 12)],
                           elements: [SCNGeometryElement(indices: [UInt32(0), 1, 2, 0, 2, 3], primitiveType: .triangles)])
    }
}
