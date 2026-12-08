import XCTest
import WSUQuartzCore

final class CALayerTests: XCTestCase {
    func testFrameFollowsBoundsPositionAndAnchor() {
        let layer = CALayer()
        XCTAssertEqual(layer.frame, .zero)
        layer.frame = CGRect(x: 10, y: 20, width: 100, height: 50)
        XCTAssertEqual(layer.bounds, CGRect(x: 0, y: 0, width: 100, height: 50))
        XCTAssertEqual(layer.position, CGPoint(x: 60, y: 45))
        layer.anchorPoint = .zero
        XCTAssertEqual(layer.frame, CGRect(x: 60, y: 45, width: 100, height: 50))
        layer.position = .zero
        XCTAssertEqual(layer.frame.origin, .zero)
    }

    func testDefaultsAndAppearance() {
        let layer = CALayer()
        XCTAssertEqual(layer.contentsScale, 1)
        XCTAssertEqual(layer.opacity, 1)
        XCTAssertFalse(layer.isOpaque)
        XCTAssertNil(layer.backgroundColor)
        XCTAssertNil(layer.sublayers)
        layer.backgroundColor = CGColor(srgbRed: 0.071, green: 0.086, blue: 0.106, alpha: 1)
        layer.borderColor = .white
        layer.cornerRadius = 6
        layer.borderWidth = 1
        layer.contentsScale = 2
        let copy = CALayer(layer: layer)
        XCTAssertEqual(copy.backgroundColor, layer.backgroundColor)
        XCTAssertEqual(copy.borderColor, CGColor.white)
        XCTAssertEqual(copy.cornerRadius, 6)
        XCTAssertEqual(copy.contentsScale, 2)
    }

    func testLayerTree() {
        let root = CALayer(), a = CALayer(), b = CALayer(), c = CALayer()
        root.addSublayer(a)
        root.addSublayer(b)
        XCTAssertTrue(a.superlayer === root)
        XCTAssertEqual(root.sublayers?.count, 2)
        root.insertSublayer(c, at: 0)
        XCTAssertTrue(root.sublayers?[0] === c)
        root.insertSublayer(c, above: a)
        XCTAssertTrue(root.sublayers?[1] === c)
        root.insertSublayer(c, below: a)
        XCTAssertTrue(root.sublayers?[0] === c)
        // Adding a layer elsewhere moves it.
        a.addSublayer(c)
        XCTAssertEqual(root.sublayers?.count, 2)
        XCTAssertTrue(c.superlayer === a)
        let d = CALayer()
        root.replaceSublayer(b, with: d)
        XCTAssertNil(b.superlayer)
        XCTAssertTrue(root.sublayers?[1] === d)
        a.removeFromSuperlayer()
        d.removeFromSuperlayer()
        XCTAssertNil(root.sublayers)
        root.sublayers = [a, b]
        XCTAssertTrue(b.superlayer === root)
        root.sublayers = nil
        XCTAssertNil(a.superlayer)
    }

    func testTransformsFlippingAndShadowDefaults() {
        let layer = CALayer()
        XCTAssertTrue(CATransform3DIsIdentity(layer.transform))
        XCTAssertTrue(CATransform3DIsIdentity(layer.sublayerTransform))
        XCTAssertEqual(layer.affineTransform(), .identity)
        layer.setAffineTransform(CGAffineTransform(rotationAngle: .pi / 2))
        XCTAssertEqual(layer.transform.m12, 1, accuracy: 1e-12)
        XCTAssertEqual(layer.affineTransform().b, 1, accuracy: 1e-12)

        XCTAssertFalse(layer.isGeometryFlipped)
        let parent = CALayer(), grandparent = CALayer()
        grandparent.addSublayer(parent)
        parent.addSublayer(layer)
        XCTAssertFalse(layer.contentsAreFlipped())
        grandparent.isGeometryFlipped = true
        XCTAssertTrue(layer.contentsAreFlipped(), "flipped once above it")
        layer.isGeometryFlipped = true
        XCTAssertFalse(layer.contentsAreFlipped(), "flipped twice")

        // Apple's defaults: no shadow until its opacity is raised.
        XCTAssertEqual(layer.shadowOpacity, 0)
        XCTAssertEqual(layer.shadowColor, CGColor.black)
        XCTAssertEqual(layer.shadowRadius, 3)
        XCTAssertEqual(layer.shadowOffset, CGSize(width: 0, height: -3))
        XCTAssertNil(layer.shadowPath)
        let path = CGMutablePath()
        path.addRect(CGRect(x: 0, y: 0, width: 4, height: 4))
        layer.shadowPath = path
        path.addRect(CGRect(x: 10, y: 10, width: 4, height: 4))
        XCTAssertEqual(layer.shadowPath?.boundingBox, CGRect(x: 0, y: 0, width: 4, height: 4), "kept as it was set")
        layer.shadowOpacity = 0.5
        let copy = CALayer(layer: layer)
        XCTAssertEqual(copy.shadowOpacity, 0.5)
        XCTAssertTrue(copy.isGeometryFlipped)
        XCTAssertTrue(CATransform3DEqualToTransform(copy.transform, layer.transform))
    }

    func testShapeLayer() {
        let shape = CAShapeLayer()
        XCTAssertNil(shape.path)
        XCTAssertEqual(shape.fillColor, CGColor.black, "opaque black by default")
        XCTAssertNil(shape.strokeColor)
        XCTAssertEqual(shape.fillRule, .nonZero)
        XCTAssertEqual(shape.lineWidth, 1)
        XCTAssertEqual(shape.miterLimit, 10)
        XCTAssertEqual(shape.lineCap, .butt)
        XCTAssertEqual(shape.lineJoin, .miter)
        XCTAssertEqual(shape.strokeStart, 0)
        XCTAssertEqual(shape.strokeEnd, 1)
        XCTAssertEqual(shape.lineDashPhase, 0)
        XCTAssertNil(shape.lineDashPattern)
        XCTAssertEqual(CAShapeLayerFillRule.evenOdd.rawValue, "even-odd")
        XCTAssertEqual(CAShapeLayerLineCap.square.rawValue, "square")
        XCTAssertEqual(CAShapeLayerLineJoin.bevel.rawValue, "bevel")

        shape.path = CGPath(rect: CGRect(x: 1, y: 2, width: 3, height: 4), transform: nil)
        shape.strokeColor = .white
        shape.lineDashPattern = [5, 4]
        shape.strokeEnd = 0.5
        let copy = CAShapeLayer(layer: shape)
        XCTAssertEqual(copy.path, shape.path)
        XCTAssertEqual(copy.strokeColor, CGColor.white)
        XCTAssertEqual(copy.lineDashPattern, [5, 4])
        XCTAssertEqual(copy.strokeEnd, 0.5)
    }

    func testMetalLayer() {
        let layer = CAMetalLayer()
        XCTAssertNil(layer.device)
        XCTAssertEqual(layer.pixelFormat, .bgra8Unorm)
        XCTAssertTrue(layer.framebufferOnly)
        XCTAssertEqual(layer.maximumDrawableCount, 3)
        XCTAssertEqual(layer.drawableSize, .zero)
        layer.pixelFormat = .bgra8Unorm_srgb
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        layer.drawableSize = CGSize(width: 800, height: 600)
        layer.isOpaque = true
        layer.displaySyncEnabled = true
        layer.needsDisplayOnBoundsChange = false
        XCTAssertEqual(layer.colorspace?.name, CGColorSpace.sRGB)
        let size = CGSize(width: 800, height: 600)
        XCTAssertFalse(layer.drawableSize != size)
        let asLayer: CALayer = layer
        XCTAssertNotNil(asLayer as? CAMetalLayer)
    }
}

final class CATransform3DTests: XCTestCase {
    private func apply(_ t: CATransform3D, _ x: CGFloat, _ y: CGFloat, _ z: CGFloat) -> [CGFloat] {
        let w = x * t.m14 + y * t.m24 + z * t.m34 + t.m44
        return [(x * t.m11 + y * t.m21 + z * t.m31 + t.m41) / w,
                (x * t.m12 + y * t.m22 + z * t.m32 + t.m42) / w,
                (x * t.m13 + y * t.m23 + z * t.m33 + t.m43) / w]
    }

    private func assertClose(_ a: [CGFloat], _ b: [CGFloat], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.count, b.count, file: file, line: line)
        for (x, y) in zip(a, b) { XCTAssertEqual(x, y, accuracy: 1e-9, file: file, line: line) }
    }

    func testMakingAndConcatenating() {
        XCTAssertTrue(CATransform3DIsIdentity(CATransform3DIdentity))
        XCTAssertFalse(CATransform3DIsIdentity(CATransform3D()), "init() is the zero matrix")
        assertClose(apply(CATransform3DMakeTranslation(1, 2, 3), 1, 1, 1), [2, 3, 4])
        assertClose(apply(CATransform3DMakeScale(2, 3, 4), 1, 1, 1), [2, 3, 4])
        // About z, a quarter turn takes x to y, as CGAffineTransform's does.
        assertClose(apply(CATransform3DMakeRotation(.pi / 2, 0, 0, 1), 1, 0, 0), [0, 1, 0])
        // About x, y to z; about an axis of any length.
        assertClose(apply(CATransform3DMakeRotation(.pi / 2, 5, 0, 0), 0, 1, 0), [0, 0, 1])
        XCTAssertTrue(CATransform3DIsIdentity(CATransform3DMakeRotation(1, 0, 0, 0)), "no axis, no rotation")

        // Concat applies the first, then the second.
        let scaleThenMove = CATransform3DConcat(CATransform3DMakeScale(2, 2, 1), CATransform3DMakeTranslation(10, 0, 0))
        assertClose(apply(scaleThenMove, 1, 1, 0), [12, 2, 0])
        // Translate, scale and rotate put theirs before the transform.
        assertClose(apply(CATransform3DTranslate(CATransform3DMakeScale(2, 2, 1), 10, 0, 0), 1, 1, 0), [22, 2, 0])
        assertClose(apply(CATransform3DScale(CATransform3DMakeTranslation(10, 0, 0), 2, 2, 1), 1, 1, 0), [12, 2, 0])
        assertClose(apply(CATransform3DRotate(CATransform3DMakeTranslation(10, 0, 0), .pi / 2, 0, 0, 1), 1, 0, 0),
                    [10, 1, 0])
    }

    func testInvertingAndAffineForms() {
        let t = CATransform3DConcat(CATransform3DMakeRotation(0.3, 1, 2, 3), CATransform3DMakeTranslation(4, 5, 6))
        let inverse = CATransform3DInvert(t)
        assertClose(apply(CATransform3DConcat(t, inverse), 7, 8, 9), [7, 8, 9])
        let singular = CATransform3DMakeScale(0, 1, 1)
        XCTAssertTrue(CATransform3DEqualToTransform(CATransform3DInvert(singular), singular), "no inverse: returned as it is")

        let affine = CGAffineTransform(a: 1, b: 2, c: 3, d: 4, tx: 5, ty: 6)
        let made = CATransform3DMakeAffineTransform(affine)
        XCTAssertTrue(CATransform3DIsAffine(made))
        XCTAssertEqual(CATransform3DGetAffineTransform(made), affine)
        XCTAssertFalse(CATransform3DIsAffine(CATransform3DMakeRotation(0.5, 1, 0, 0)))
        var perspective = CATransform3DIdentity
        perspective.m34 = -1 / 500
        XCTAssertFalse(CATransform3DIsAffine(perspective))
        // The plane z = 0 under a turn about y is squeezed along x.
        XCTAssertEqual(CATransform3DMakeRotation(.pi / 3, 0, 1, 0)._planeTransform.a, 0.5, accuracy: 1e-12)
    }
}

final class CATransactionTests: XCTestCase {
    func testNestingAndDefaults() {
        CATransaction.flush()
        XCTAssertEqual(CATransaction.animationDuration(), 0.25)
        XCTAssertFalse(CATransaction.disableActions())
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setAnimationDuration(0)
        CATransaction.begin()
        XCTAssertTrue(CATransaction.disableActions())
        CATransaction.setValue(3, forKey: "custom")
        XCTAssertEqual(CATransaction.value(forKey: "custom") as? Int, 3)
        CATransaction.commit()
        XCTAssertNil(CATransaction.value(forKey: "custom"))
        XCTAssertEqual(CATransaction.animationDuration(), 0)
        CATransaction.commit()
        XCTAssertFalse(CATransaction.disableActions())
    }

    func testCompletionBlockRunsAtCommit() {
        var completed = false
        CATransaction.begin()
        CATransaction.setCompletionBlock { completed = true }
        XCTAssertNotNil(CATransaction.completionBlock())
        XCTAssertFalse(completed)
        CATransaction.commit()
        XCTAssertTrue(completed)
    }

    func testMediaTimeAdvances() {
        let first = CACurrentMediaTime()
        Thread.sleep(forTimeInterval: 0.02)
        let second = CACurrentMediaTime()
        XCTAssertGreaterThan(first, 0)
        XCTAssertGreaterThanOrEqual(second - first, 0.015)
        XCTAssertLessThan(second - first, 5)
    }
}
