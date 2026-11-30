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
