import XCTest
import WSUCoreGraphics

final class CGAffineTransformTests: XCTestCase {
    private func assertEqual(_ a: CGPoint, _ b: CGPoint, accuracy: CGFloat = 1e-12,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.x, b.x, accuracy: accuracy, file: file, line: line)
        XCTAssertEqual(a.y, b.y, accuracy: accuracy, file: file, line: line)
    }

    func testIdentityAndBasicTransforms() {
        XCTAssertTrue(CGAffineTransform.identity.isIdentity)
        XCTAssertFalse(CGAffineTransform().isIdentity)
        let p = CGPoint(x: 3, y: 4)
        XCTAssertEqual(p.applying(.identity), p)
        XCTAssertEqual(p.applying(CGAffineTransform(translationX: 10, y: -1)), CGPoint(x: 13, y: 3))
        XCTAssertEqual(p.applying(CGAffineTransform(scaleX: 2, y: 3)), CGPoint(x: 6, y: 12))
        // A quarter turn takes the X axis to the Y axis.
        assertEqual(CGPoint(x: 1, y: 0).applying(CGAffineTransform(rotationAngle: .pi / 2)), CGPoint(x: 0, y: 1))
    }

    func testConcatenationAppliesTheReceiverFirst() {
        let scale = CGAffineTransform(scaleX: 2, y: 2), move = CGAffineTransform(translationX: 10, y: 0)
        XCTAssertEqual(CGPoint(x: 1, y: 1).applying(scale.concatenating(move)), CGPoint(x: 12, y: 2))
        XCTAssertEqual(CGPoint(x: 1, y: 1).applying(move.concatenating(scale)), CGPoint(x: 22, y: 2))
    }

    func testTheModifyingMethodsApplyTheirChangeFirst() {
        let move = CGAffineTransform(translationX: 10, y: 0)
        // Scale first, then the existing translation.
        XCTAssertEqual(CGPoint(x: 1, y: 1).applying(move.scaledBy(x: 2, y: 2)), CGPoint(x: 12, y: 2))
        let scale = CGAffineTransform(scaleX: 2, y: 2)
        // Translate first, then the existing scale.
        XCTAssertEqual(CGPoint(x: 1, y: 1).applying(scale.translatedBy(x: 10, y: 0)), CGPoint(x: 22, y: 2))
        assertEqual(CGPoint(x: 1, y: 0).applying(move.rotated(by: .pi / 2)), CGPoint(x: 10, y: 1))
    }

    func testInversion() {
        let transform = CGAffineTransform(rotationAngle: 0.7).scaledBy(x: 2, y: 3).translatedBy(x: 5, y: -4)
        let p = CGPoint(x: 1.5, y: -2.5)
        assertEqual(p.applying(transform).applying(transform.inverted()), p)
        XCTAssertTrue(transform.concatenating(transform.inverted()).a - 1 < 1e-12)
        // A transform that cannot be inverted comes back unchanged.
        let flat = CGAffineTransform(scaleX: 0, y: 1)
        XCTAssertEqual(flat.inverted(), flat)
    }

    func testSizeAndRect() {
        let transform = CGAffineTransform(scaleX: 2, y: 3).concatenating(CGAffineTransform(translationX: 100, y: 100))
        XCTAssertEqual(CGSize(width: 1, height: 1).applying(transform), CGSize(width: 2, height: 3))
        XCTAssertEqual(CGRect(x: 1, y: 1, width: 2, height: 2).applying(transform),
                       CGRect(x: 102, y: 103, width: 4, height: 6))
        // A rotated rectangle maps to the box around its corners.
        let turned = CGRect(x: 0, y: 0, width: 2, height: 1).applying(CGAffineTransform(rotationAngle: .pi / 2))
        XCTAssertEqual(turned.minX, -1, accuracy: 1e-12)
        XCTAssertEqual(turned.width, 1, accuracy: 1e-12)
        XCTAssertEqual(turned.height, 2, accuracy: 1e-12)
        XCTAssertTrue(CGRect.null.applying(transform).isNull)
    }

    func testCoding() throws {
        let transform = CGAffineTransform(a: 1, b: 2, c: 3, d: 4, tx: 5, ty: 6)
        let data = try JSONEncoder().encode(transform)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "[1,2,3,4,5,6]")
        XCTAssertEqual(try JSONDecoder().decode(CGAffineTransform.self, from: data), transform)
        let vector = CGVector(dx: 1.5, dy: -2)
        let encoded = try JSONEncoder().encode(vector)
        XCTAssertEqual(String(decoding: encoded, as: UTF8.self), "[1.5,-2]")
        XCTAssertEqual(try JSONDecoder().decode(CGVector.self, from: encoded), vector)
    }

    func testVectorAndComparisons() {
        XCTAssertEqual(CGVector.zero, CGVector(dx: 0, dy: 0))
        XCTAssertEqual(CGVector(dx: 1, dy: 2), CGVector(dx: 1.0, dy: 2.0))
        XCTAssertTrue(CGPoint(x: 1, y: 2).equalTo(CGPoint(x: 1, y: 2)))
        XCTAssertTrue(CGSize(width: 1, height: 2).equalTo(CGSize(width: 1, height: 2)))
        XCTAssertTrue(CGRect(x: 0, y: 0, width: 2, height: 2).equalTo(CGRect(x: 2, y: 2, width: -2, height: -2)))
    }
}

final class CGPathTests: XCTestCase {
    func testRect() {
        let path = CGPath(rect: CGRect(x: 1, y: 2, width: 3, height: 4), transform: nil)
        XCTAssertFalse(path.isEmpty)
        XCTAssertEqual(path.boundingBox, CGRect(x: 1, y: 2, width: 3, height: 4))
        XCTAssertEqual(path.boundingBoxOfPath, CGRect(x: 1, y: 2, width: 3, height: 4))
        XCTAssertTrue(path.contains(CGPoint(x: 2, y: 3)))
        XCTAssertFalse(path.contains(CGPoint(x: 0, y: 3)))
        XCTAssertFalse(path.contains(CGPoint(x: 2, y: 7)))
        var rect = CGRect.zero
        XCTAssertTrue(path.isRect(&rect))
        XCTAssertEqual(rect, CGRect(x: 1, y: 2, width: 3, height: 4))
        XCTAssertEqual(path.currentPoint, CGPoint(x: 1, y: 2))
    }

    func testEmptyPath() {
        let path = CGMutablePath()
        XCTAssertTrue(path.isEmpty)
        XCTAssertTrue(path.boundingBox.isNull)
        XCTAssertTrue(path.boundingBoxOfPath.isNull)
        XCTAssertFalse(path.contains(.zero))
        XCTAssertEqual(path.currentPoint, .zero)
        XCTAssertFalse(path.isRect(nil))
    }

    func testEllipse() {
        let path = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: 20, height: 10), transform: nil)
        XCTAssertTrue(path.contains(CGPoint(x: 10, y: 5)))
        XCTAssertTrue(path.contains(CGPoint(x: 19, y: 5)))
        XCTAssertTrue(path.contains(CGPoint(x: 10, y: 9.5)))
        // The corners of the box are outside the ellipse.
        XCTAssertFalse(path.contains(CGPoint(x: 1, y: 1)))
        XCTAssertFalse(path.contains(CGPoint(x: 19, y: 9)))
        let tight = path.boundingBoxOfPath
        XCTAssertEqual(tight.minX, 0, accuracy: 1e-9)
        XCTAssertEqual(tight.maxX, 20, accuracy: 1e-9)
        XCTAssertEqual(tight.minY, 0, accuracy: 1e-9)
        XCTAssertEqual(tight.maxY, 10, accuracy: 1e-9)
        XCTAssertFalse(path.isRect(nil))
    }

    func testCircleStaysOnItsRadius() {
        let path = CGMutablePath()
        path.addArc(center: CGPoint(x: 5, y: 5), radius: 3, startAngle: 0, endAngle: 2 * .pi, clockwise: false)
        var previous = CGPoint.zero
        path.applyWithBlock { element in
            guard element.pointee.type == .addCurveToPoint else {
                if element.pointee.type == .moveToPoint { previous = element.pointee.points[0] }
                return
            }
            let p1 = element.pointee.points[0], p2 = element.pointee.points[1], p3 = element.pointee.points[2]
            // The middle of each cubic segment is on the circle to a part in a few thousand.
            let mid = CGPoint(x: (previous.x + 3 * p1.x + 3 * p2.x + p3.x) / 8, y: (previous.y + 3 * p1.y + 3 * p2.y + p3.y) / 8)
            XCTAssertEqual(hypot(mid.x - 5, mid.y - 5), 3, accuracy: 0.001)
            XCTAssertEqual(hypot(p3.x - 5, p3.y - 5), 3, accuracy: 1e-9)
            previous = p3
        }
        XCTAssertTrue(path.contains(CGPoint(x: 5, y: 7.9)))
        XCTAssertFalse(path.contains(CGPoint(x: 7.5, y: 7.5)))
    }

    func testArcDirectionAndJoiningLine() {
        // A quarter circle counterclockwise from the X axis to the Y axis.
        let quarter = CGMutablePath()
        quarter.move(to: .zero)
        quarter.addArc(center: .zero, radius: 10, startAngle: 0, endAngle: .pi / 2, clockwise: false)
        quarter.closeSubpath()
        XCTAssertTrue(quarter.contains(CGPoint(x: 5, y: 5)))
        XCTAssertFalse(quarter.contains(CGPoint(x: -5, y: 5)))
        XCTAssertFalse(quarter.contains(CGPoint(x: 5, y: -5)))
        // The same angles clockwise go the long way round.
        let rest = CGMutablePath()
        rest.move(to: .zero)
        rest.addArc(center: .zero, radius: 10, startAngle: 0, endAngle: .pi / 2, clockwise: true)
        rest.closeSubpath()
        XCTAssertFalse(rest.contains(CGPoint(x: 5, y: 5)))
        XCTAssertTrue(rest.contains(CGPoint(x: -5, y: 5)))
        XCTAssertTrue(rest.contains(CGPoint(x: 5, y: -5)))
        XCTAssertEqual(rest.currentPoint, .zero)
    }

    func testTangentArcRoundsACorner() {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 0, y: 0))
        path.addArc(tangent1End: CGPoint(x: 10, y: 0), tangent2End: CGPoint(x: 10, y: 10), radius: 2)
        // The arc ends on the second line, a radius from the corner.
        XCTAssertEqual(path.currentPoint.x, 10, accuracy: 1e-9)
        XCTAssertEqual(path.currentPoint.y, 2, accuracy: 1e-9)
        path.addLine(to: CGPoint(x: 10, y: 10))
        path.addLine(to: CGPoint(x: 0, y: 10))
        path.closeSubpath()
        XCTAssertTrue(path.contains(CGPoint(x: 9, y: 1.5)))
        // The sharp corner itself was cut off.
        XCTAssertFalse(path.contains(CGPoint(x: 9.9, y: 0.1)))
    }

    func testRoundedRect() {
        let path = CGPath(roundedRect: CGRect(x: 0, y: 0, width: 20, height: 10), cornerWidth: 4, cornerHeight: 4,
                          transform: nil)
        XCTAssertTrue(path.contains(CGPoint(x: 10, y: 5)))
        XCTAssertTrue(path.contains(CGPoint(x: 0.5, y: 5)))
        XCTAssertFalse(path.contains(CGPoint(x: 0.4, y: 0.4)))
        XCTAssertEqual(path.boundingBoxOfPath, CGRect(x: 0, y: 0, width: 20, height: 10))
    }

    func testFillRules() {
        // Two nested squares drawn the same way round: the inner one is a
        // hole only under the even-odd rule.
        let path = CGMutablePath()
        path.addRect(CGRect(x: 0, y: 0, width: 10, height: 10))
        path.addRect(CGRect(x: 3, y: 3, width: 4, height: 4))
        let inner = CGPoint(x: 5, y: 5), ring = CGPoint(x: 1, y: 1)
        XCTAssertTrue(path.contains(inner, using: .winding))
        XCTAssertFalse(path.contains(inner, using: .evenOdd))
        XCTAssertTrue(path.contains(ring, using: .winding))
        XCTAssertTrue(path.contains(ring, using: .evenOdd))
        XCTAssertFalse(path.isRect(nil))
    }

    func testOpenSubpathsCountAsClosed() {
        let path = CGMutablePath()
        path.addLines(between: [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 0, y: 10)])
        XCTAssertTrue(path.contains(CGPoint(x: 2, y: 2)))
        XCTAssertFalse(path.contains(CGPoint(x: 8, y: 8)))
    }

    func testCurvesAndBoundingBoxes() {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 0, y: 0))
        path.addQuadCurve(to: CGPoint(x: 10, y: 0), control: CGPoint(x: 5, y: 10))
        XCTAssertEqual(path.boundingBox, CGRect(x: 0, y: 0, width: 10, height: 10))
        // The curve itself only reaches half way to its control point.
        XCTAssertEqual(path.boundingBoxOfPath, CGRect(x: 0, y: 0, width: 10, height: 5))
        XCTAssertTrue(path.contains(CGPoint(x: 5, y: 4)))
        XCTAssertFalse(path.contains(CGPoint(x: 5, y: 6)))

        let cubic = CGMutablePath()
        cubic.move(to: CGPoint(x: 0, y: 0))
        cubic.addCurve(to: CGPoint(x: 0, y: 0), control1: CGPoint(x: 10, y: 10), control2: CGPoint(x: -10, y: 10))
        let box = cubic.boundingBoxOfPath
        XCTAssertEqual(box.maxY, 7.5, accuracy: 1e-9)
        XCTAssertLessThan(box.maxX, 10)
    }

    func testTransformsAndCopies() {
        var move = CGAffineTransform(translationX: 100, y: 0)
        let path = CGPath(rect: CGRect(x: 0, y: 0, width: 1, height: 1), transform: &move)
        XCTAssertEqual(path.boundingBox, CGRect(x: 100, y: 0, width: 1, height: 1))
        let mutable = CGMutablePath()
        mutable.addPath(path, transform: CGAffineTransform(scaleX: 2, y: 2))
        XCTAssertEqual(mutable.boundingBox, CGRect(x: 200, y: 0, width: 2, height: 2))
        XCTAssertEqual(path.copy(using: &move)?.boundingBox, CGRect(x: 200, y: 0, width: 1, height: 1))
        let copy = mutable.mutableCopy()!
        copy.addLine(to: CGPoint(x: 500, y: 500))
        XCTAssertNotEqual(copy, mutable)
        XCTAssertEqual(mutable.copy(), mutable)
        // The containment test can move the point first.
        XCTAssertTrue(path.contains(CGPoint(x: 0.5, y: 0.5), transform: move))
    }

    // MARK: Stroking

    private func segment(_ points: CGPoint...) -> CGMutablePath {
        let path = CGMutablePath()
        path.addLines(between: points)
        return path
    }

    func testStrokedSegmentAndItsCaps() {
        let line = segment(CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0))
        let butt = line.copy(strokingWithWidth: 4, lineCap: .butt, lineJoin: .miter, miterLimit: 10)
        XCTAssertTrue(butt.contains(CGPoint(x: 5, y: 1.9)))
        XCTAssertTrue(butt.contains(CGPoint(x: 5, y: -1.9)))
        XCTAssertFalse(butt.contains(CGPoint(x: 5, y: 2.1)))
        XCTAssertFalse(butt.contains(CGPoint(x: -0.5, y: 0)))
        XCTAssertFalse(butt.contains(CGPoint(x: 10.5, y: 0)))
        XCTAssertEqual(butt.boundingBox, CGRect(x: 0, y: -2, width: 10, height: 4))

        let round = line.copy(strokingWithWidth: 4, lineCap: .round, lineJoin: .miter, miterLimit: 10)
        XCTAssertTrue(round.contains(CGPoint(x: -1.9, y: 0)))
        XCTAssertTrue(round.contains(CGPoint(x: 11.9, y: 0)))
        XCTAssertFalse(round.contains(CGPoint(x: -2.1, y: 0)))
        // The corner of the box around a round cap is outside it.
        XCTAssertFalse(round.contains(CGPoint(x: -1.6, y: 1.6)))
        XCTAssertTrue(round.contains(CGPoint(x: 5, y: 1.9)))

        let square = line.copy(strokingWithWidth: 4, lineCap: .square, lineJoin: .miter, miterLimit: 10)
        XCTAssertTrue(square.contains(CGPoint(x: -1.9, y: 1.9)))
        XCTAssertTrue(square.contains(CGPoint(x: 11.9, y: -1.9)))
        XCTAssertFalse(square.contains(CGPoint(x: -2.1, y: 0)))
    }

    func testStrokeJoins() {
        // A left turn at (10, 0): the outer corner is at (12, -2).
        let corner = segment(CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 10, y: 10))
        let outerCorner = CGPoint(x: 11.9, y: -1.9), nearCorner = CGPoint(x: 11.3, y: -1.3)
        let cutCorner = CGPoint(x: 11, y: -0.5)

        let miter = corner.copy(strokingWithWidth: 4, lineCap: .butt, lineJoin: .miter, miterLimit: 10)
        XCTAssertTrue(miter.contains(outerCorner))
        XCTAssertTrue(miter.contains(cutCorner))
        XCTAssertFalse(miter.contains(CGPoint(x: 12.1, y: -2.1)))

        let round = corner.copy(strokingWithWidth: 4, lineCap: .butt, lineJoin: .round, miterLimit: 10)
        XCTAssertFalse(round.contains(outerCorner))
        XCTAssertTrue(round.contains(nearCorner))

        let bevel = corner.copy(strokingWithWidth: 4, lineCap: .butt, lineJoin: .bevel, miterLimit: 10)
        XCTAssertFalse(bevel.contains(outerCorner))
        XCTAssertFalse(bevel.contains(nearCorner))
        XCTAssertTrue(bevel.contains(cutCorner))

        // The inner side of the corner is covered by the two segments.
        for stroked in [miter, round, bevel] {
            XCTAssertTrue(stroked.contains(CGPoint(x: 9, y: 1)))
            XCTAssertTrue(stroked.contains(CGPoint(x: 10, y: 0)))
            XCTAssertFalse(stroked.contains(CGPoint(x: 7, y: 3)))
        }

        // A right turn puts the outer corner on the other side.
        let right = segment(CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 10, y: -10))
        XCTAssertTrue(right.copy(strokingWithWidth: 4, lineCap: .butt, lineJoin: .miter, miterLimit: 10)
            .contains(CGPoint(x: 11.9, y: 1.9)))
    }

    func testMiterLimitFallsBackToABevel() {
        // A hairpin: the mitre would reach far beyond the turn.
        let hairpin = segment(CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 0, y: 1))
        let limited = hairpin.copy(strokingWithWidth: 2, lineCap: .butt, lineJoin: .miter, miterLimit: 2)
        XCTAssertFalse(limited.contains(CGPoint(x: 13, y: 0.4)))
        XCTAssertLessThan(limited.boundingBox.maxX, 11.1)
        let unlimited = hairpin.copy(strokingWithWidth: 2, lineCap: .butt, lineJoin: .miter, miterLimit: 100)
        XCTAssertTrue(unlimited.contains(CGPoint(x: 13, y: 0.4)))
        XCTAssertGreaterThan(unlimited.boundingBox.maxX, 15)
    }

    func testStrokedClosedPathIsABand() {
        let square = CGPath(rect: CGRect(x: 0, y: 0, width: 10, height: 10), transform: nil)
        let band = square.copy(strokingWithWidth: 2, lineCap: .butt, lineJoin: .miter, miterLimit: 10)
        XCTAssertTrue(band.contains(CGPoint(x: 0.5, y: 5)))
        XCTAssertTrue(band.contains(CGPoint(x: -0.9, y: 5)))
        XCTAssertFalse(band.contains(CGPoint(x: -1.1, y: 5)))
        XCTAssertFalse(band.contains(CGPoint(x: 5, y: 5)))
        // Every corner is joined, the one that closes the path included.
        XCTAssertTrue(band.contains(CGPoint(x: -0.9, y: -0.9)))
        XCTAssertTrue(band.contains(CGPoint(x: 10.9, y: 10.9)))
        XCTAssertEqual(band.boundingBox, CGRect(x: -1, y: -1, width: 12, height: 12))
    }

    func testStrokedCurveAndTransform() {
        let ring = CGPath(ellipseIn: CGRect(x: -10, y: -10, width: 20, height: 20), transform: nil)
        let stroked = ring.copy(strokingWithWidth: 2, lineCap: .butt, lineJoin: .round, miterLimit: 10)
        for angle in stride(from: 0.0, to: 2 * Double.pi, by: 0.37) {
            XCTAssertTrue(stroked.contains(CGPoint(x: 10 * cos(angle), y: 10 * sin(angle))))
            XCTAssertTrue(stroked.contains(CGPoint(x: 10.8 * cos(angle), y: 10.8 * sin(angle))))
            XCTAssertFalse(stroked.contains(CGPoint(x: 11.3 * cos(angle), y: 11.3 * sin(angle))))
            XCTAssertFalse(stroked.contains(CGPoint(x: 8.7 * cos(angle), y: 8.7 * sin(angle))))
        }
        // The transform moves the result.
        let moved = segment(CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0))
            .copy(strokingWithWidth: 4, lineCap: .butt, lineJoin: .miter, miterLimit: 10,
                  transform: CGAffineTransform(translationX: 100, y: 0))
        XCTAssertTrue(moved.contains(CGPoint(x: 105, y: 1)))
        XCTAssertFalse(moved.contains(CGPoint(x: 5, y: 1)))
    }

    func testStrokedPointAndEmptyPath() {
        let point = CGMutablePath()
        point.move(to: CGPoint(x: 5, y: 5))
        XCTAssertTrue(point.copy(strokingWithWidth: 4, lineCap: .butt, lineJoin: .miter, miterLimit: 10).isEmpty)
        XCTAssertTrue(point.copy(strokingWithWidth: 4, lineCap: .round, lineJoin: .miter, miterLimit: 10)
            .contains(CGPoint(x: 6, y: 6)))
        XCTAssertTrue(point.copy(strokingWithWidth: 4, lineCap: .square, lineJoin: .miter, miterLimit: 10)
            .contains(CGPoint(x: 6.9, y: 6.9)))
        XCTAssertTrue(CGMutablePath().copy(strokingWithWidth: 4, lineCap: .round, lineJoin: .round, miterLimit: 10).isEmpty)
        XCTAssertTrue(segment(.zero, CGPoint(x: 1, y: 0))
            .copy(strokingWithWidth: 0, lineCap: .round, lineJoin: .round, miterLimit: 10).isEmpty)
    }

    func testElementsAreReportedInOrder() {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 1, y: 1))
        path.addLine(to: CGPoint(x: 2, y: 2))
        path.addQuadCurve(to: CGPoint(x: 4, y: 4), control: CGPoint(x: 3, y: 3))
        path.addCurve(to: CGPoint(x: 7, y: 7), control1: CGPoint(x: 5, y: 5), control2: CGPoint(x: 6, y: 6))
        path.closeSubpath()
        var types: [CGPathElementType] = []
        var lastPoints: [CGPoint] = []
        path.applyWithBlock { element in
            types.append(element.pointee.type)
            if element.pointee.type == .addCurveToPoint {
                lastPoints = [element.pointee.points[0], element.pointee.points[1], element.pointee.points[2]]
            }
        }
        XCTAssertEqual(types, [.moveToPoint, .addLineToPoint, .addQuadCurveToPoint, .addCurveToPoint, .closeSubpath])
        XCTAssertEqual(lastPoints, [CGPoint(x: 5, y: 5), CGPoint(x: 6, y: 6), CGPoint(x: 7, y: 7)])
        // Closing returns the current point to the start of the subpath.
        XCTAssertEqual(path.currentPoint, CGPoint(x: 1, y: 1))
    }
}

final class CGColorAndImageTests: XCTestCase {
    func testColorSpaces() {
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)
        XCTAssertNotNil(srgb)
        XCTAssertEqual(srgb?.model, .rgb)
        XCTAssertEqual(srgb?.numberOfComponents, 3)
        XCTAssertEqual(srgb?.name, CGColorSpace.sRGB)
        XCTAssertEqual(CGColorSpace(name: CGColorSpace.linearGray)?.numberOfComponents, 1)
        XCTAssertEqual(CGColorSpace(name: CGColorSpace.genericCMYK)?.model, .cmyk)
        XCTAssertNil(CGColorSpace(name: "not a colour space"))
        XCTAssertEqual(CGColorSpaceCreateDeviceRGB().model, .rgb)
        XCTAssertEqual(srgb, CGColorSpace(name: CGColorSpace.sRGB))
        XCTAssertNotEqual(srgb, CGColorSpace(name: CGColorSpace.displayP3))
        XCTAssertTrue(CGColorSpace(name: CGColorSpace.displayP3)!.isWideGamutRGB)
        XCTAssertFalse(srgb!.isWideGamutRGB)
    }

    func testColors() {
        let color = CGColor(srgbRed: 0.25, green: 0.5, blue: 0.75, alpha: 0.5)
        XCTAssertEqual(color.components, [0.25, 0.5, 0.75, 0.5])
        XCTAssertEqual(color.numberOfComponents, 4)
        XCTAssertEqual(color.alpha, 0.5)
        XCTAssertEqual(color.colorSpace?.name, CGColorSpace.sRGB)
        XCTAssertEqual(color.copy(alpha: 1)?.components, [0.25, 0.5, 0.75, 1])
        XCTAssertEqual(color, CGColor(srgbRed: 0.25, green: 0.5, blue: 0.75, alpha: 0.5))
        XCTAssertNotEqual(color, CGColor(red: 0.25, green: 0.5, blue: 0.75, alpha: 0.5))
        XCTAssertEqual(CGColor.white.components, [1, 1])
        XCTAssertEqual(CGColor.clear.alpha, 0)
        XCTAssertEqual(CGColor(gray: 0.5, alpha: 1).colorSpace?.model, .monochrome)
        let components: [CGFloat] = [1, 0, 0, 1]
        XCTAssertEqual(CGColor(colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!, components: components)?.components,
                       components)
    }

    func testBitmapImage() {
        let width = 4, height = 2
        let pixels = Data(repeating: 0xFF, count: width * 4 * height)
        // The layout apps use for BGRA bytes read back from a texture.
        let info = CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue
                                | CGImageAlphaInfo.premultipliedFirst.rawValue)
        guard let provider = CGDataProvider(data: pixels as NSData), let space = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: space, bitmapInfo: info, provider: provider,
                                  decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            return XCTFail("the image should have been created")
        }
        XCTAssertEqual(image.width, 4)
        XCTAssertEqual(image.height, 2)
        XCTAssertEqual(image.bytesPerRow, 16)
        XCTAssertEqual(image.bitsPerPixel, 32)
        XCTAssertEqual(image.alphaInfo, .premultipliedFirst)
        XCTAssertEqual(image.byteOrderInfo, .order32Little)
        XCTAssertEqual(image.colorSpace, space)
        XCTAssertEqual(image.dataProvider?.data?.length, pixels.count)
        XCTAssertTrue(info.contains(.byteOrder32Little))
        // A row too short for its pixels is refused.
        XCTAssertNil(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                             bytesPerRow: width * 4 - 1, space: space, bitmapInfo: info, provider: provider,
                             decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }

    func testLineCapAndJoin() {
        XCTAssertEqual(CGLineCap.butt.rawValue, 0)
        XCTAssertEqual(CGLineCap.round.rawValue, 1)
        XCTAssertEqual(CGLineCap.square.rawValue, 2)
        XCTAssertEqual(CGLineJoin.miter.rawValue, 0)
        XCTAssertEqual(CGLineJoin.round.rawValue, 1)
        XCTAssertEqual(CGLineJoin.bevel.rawValue, 2)
        XCTAssertEqual(CGLineCap(rawValue: 1), .round)
        // Usable as stored properties of a Hashable, Sendable style value.
        struct Style: Hashable, Sendable {
            var lineCap: CGLineCap = .butt
            var lineJoin: CGLineJoin = .miter
        }
        XCTAssertEqual(Set([Style(), Style(lineCap: .round), Style()]).count, 2)
    }

    func testProviderCopiesItsData() {
        let mutable = NSMutableData(data: Data([1, 2, 3]))
        let provider = CGDataProvider(data: mutable)
        mutable.append(Data([4]))
        XCTAssertEqual(provider?.data?.length, 3)
    }
}
