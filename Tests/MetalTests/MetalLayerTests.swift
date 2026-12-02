import Foundation
import WSUPlatform
import WSUQuartzCore
import XCTest
@testable import WSUMetal

/// CAMetalLayer: drawables off screen, and through a composition swap chain
/// handed to a platform element (the headless one, which needs no window).
final class MetalLayerTests: MetalTestCase {
    private func layer(width: Int, height: Int, format: MTLPixelFormat = .bgra8Unorm_srgb) -> CAMetalLayer {
        let layer = CAMetalLayer()
        layer.device = device
        layer.pixelFormat = format
        layer.drawableSize = CGSize(width: width, height: height)
        return layer
    }

    /// Clears the drawable's texture to `color` and presents it through a
    /// command buffer.
    private func draw(_ drawable: any CAMetalDrawable, color: MTLClearColor) {
        let commandBuffer = queue.makeCommandBuffer()!
        let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass(drawable.texture, clear: color))!
        encoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
    }

    func testOffScreenDrawablesAreTexturesThatPresent() {
        let layer = layer(width: 16, height: 8)
        layer.framebufferOnly = true
        let drawable = layer.nextDrawable()!
        XCTAssertTrue(drawable.layer === layer)
        XCTAssertEqual(drawable.texture.width, 16)
        XCTAssertEqual(drawable.texture.height, 8)
        XCTAssertEqual(drawable.texture.pixelFormat, .bgra8Unorm_srgb)
        XCTAssertTrue(drawable.texture.isFramebufferOnly)
        XCTAssertEqual(drawable.presentedTime, 0)
        let presented = expectation(description: "presented handler")
        drawable.addPresentedHandler { shown in
            XCTAssertGreaterThan(shown.presentedTime, 0)
            presented.fulfill()
        }
        draw(drawable, color: MTLClearColor(red: 1, green: 0, blue: 0, alpha: 1))
        wait(for: [presented], timeout: 10)
        XCTAssertEqual(layer._presentationCount, 1)
        let shown = try! XCTUnwrap(layer._lastPresentedTexture)
        XCTAssertTrue(shown === drawable.texture)
        // BGRA, so red is the third byte.
        XCTAssertEqual(pixel(pixels(shown, as: UInt8.self), 3, 5, width: 16), [0, 0, 255, 255])

        let next = layer.nextDrawable()!
        XCTAssertGreaterThan(next.drawableID, drawable.drawableID)
        XCTAssertFalse(next.texture === drawable.texture, "the next drawable is another of the layer's textures")
    }

    func testResizingChangesTheNextDrawable() {
        let layer = layer(width: 16, height: 8)
        draw(layer.nextDrawable()!, color: MTLClearColor(red: 0, green: 1, blue: 0, alpha: 1))
        layer.drawableSize = CGSize(width: 5, height: 7)
        let drawable = layer.nextDrawable()!
        XCTAssertEqual(drawable.texture.width, 5)
        XCTAssertEqual(drawable.texture.height, 7)
        draw(drawable, color: MTLClearColor(red: 0, green: 0, blue: 1, alpha: 1))
        let shown = layer._lastPresentedTexture!
        XCTAssertEqual(shown.width, 5)
        XCTAssertEqual(pixel(pixels(shown, as: UInt8.self), 4, 6, width: 5), [255, 0, 0, 255])
    }

    func testDrawableSizeFollowsTheBoundsUntilSet() {
        let layer = CAMetalLayer()
        layer.bounds = CGRect(x: 0, y: 0, width: 100, height: 50)
        layer.contentsScale = 2
        XCTAssertEqual(layer.drawableSize, CGSize(width: 200, height: 100))
        layer.drawableSize = CGSize(width: 10, height: 10)
        layer.bounds = CGRect(x: 0, y: 0, width: 300, height: 300)
        XCTAssertEqual(layer.drawableSize, CGSize(width: 10, height: 10))
    }

    func testNoDrawableWithoutADeviceOrASize() {
        let noDevice = CAMetalLayer()
        noDevice.drawableSize = CGSize(width: 4, height: 4)
        XCTAssertNil(noDevice.nextDrawable())
        let noSize = CAMetalLayer()
        noSize.device = device
        XCTAssertNil(noSize.nextDrawable())
    }

    /// A layer has at most `maximumDrawableCount` drawables out; the next
    /// waits for one, and gives up after a second.
    func testNextDrawableWaitsForAFreeDrawable() {
        let layer = layer(width: 4, height: 4)
        layer.maximumDrawableCount = 2
        var first: (any CAMetalDrawable)? = layer.nextDrawable()
        let second = layer.nextDrawable()
        XCTAssertNotNil(first)
        XCTAssertNotNil(second)
        let start = Date()
        XCTAssertNil(layer.nextDrawable(), "no drawable is free")
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(start), 0.9)
        // Letting one go without presenting frees its place.
        first = nil
        XCTAssertNil(first)
        XCTAssertNotNil(layer.nextDrawable())
    }

    /// A drawable presented directly, not through a command buffer, is shown
    /// after the commands committed before.
    func testDrawablePresentedDirectly() {
        let layer = layer(width: 2, height: 2, format: .rgba8Unorm)
        let drawable = layer.nextDrawable()!
        let commandBuffer = queue.makeCommandBuffer()!
        commandBuffer.makeRenderCommandEncoder(descriptor: pass(drawable.texture, clear: MTLClearColor(red: 0, green: 0, blue: 1, alpha: 1)))!
            .endEncoding()
        commandBuffer.commit()
        drawable.present()
        commandBuffer.waitUntilCompleted()
        let deadline = Date().addingTimeInterval(5)
        while layer._presentationCount == 0 && Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        XCTAssertEqual(layer._presentationCount, 1)
        XCTAssertEqual(pixels(layer._lastPresentedTexture!, as: UInt8.self), [UInt8](repeating: 0, count: 4).flatMap { _ in [0, 0, 255, 255] as [UInt8] })
    }

    // MARK: Through a platform element

    @MainActor
    func testASwapChainForCompositionGoesToTheElement() {
        let platform = HeadlessPlatform()
        let element = platform.makeSwapChain() as! HeadlessSwapChainElement
        let layer = layer(width: 32, height: 16)
        layer.framebufferOnly = false
        layer.contentsScale = 2
        layer._attach(to: element)
        XCTAssertTrue(layer._element === element)
        // The layer made its swap chain at once and handed it over.
        XCTAssertNotNil(element.swapChain, "the element was given a swap chain")

        do {
            let drawable = layer.nextDrawable()!
            XCTAssertEqual(drawable.texture.width, 32)
            XCTAssertEqual(drawable.texture.height, 16)
            XCTAssertEqual(drawable.texture.pixelFormat, .bgra8Unorm_srgb)
            // Render into the back buffer and read it before presenting.
            let commandBuffer = queue.makeCommandBuffer()!
            commandBuffer.makeRenderCommandEncoder(descriptor: pass(drawable.texture, clear: MTLClearColor(red: 0, green: 1, blue: 0, alpha: 1)))!
                .endEncoding()
            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()
            XCTAssertEqual(pixel(pixels(drawable.texture, as: UInt8.self), 31, 15, width: 32), [0, 255, 0, 255])
            draw(drawable, color: MTLClearColor(red: 1, green: 1, blue: 1, alpha: 1))
        }
        XCTAssertEqual(layer._presentationCount, 1)

        // Several frames, then a resize between frames.
        for _ in 0..<5 { draw(layer.nextDrawable()!, color: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)) }
        XCTAssertEqual(layer._presentationCount, 6)
        let swapChain = element.swapChain
        layer.drawableSize = CGSize(width: 20, height: 24)
        let resized = layer.nextDrawable()!
        XCTAssertEqual(resized.texture.width, 20)
        XCTAssertEqual(resized.texture.height, 24)
        draw(resized, color: MTLClearColor(red: 0, green: 0, blue: 1, alpha: 1))
        XCTAssertEqual(element.swapChain, swapChain, "resizing keeps the swap chain")

        // Detached, the layer lets go of the swap chain and renders off screen.
        layer._attach(to: nil)
        XCTAssertNil(element.swapChain)
        let offScreen = layer.nextDrawable()!
        draw(offScreen, color: MTLClearColor(red: 1, green: 0, blue: 0, alpha: 1))
        XCTAssertTrue(layer._lastPresentedTexture === offScreen.texture)
    }

    /// After `drawableSize` changes, the next drawable has the new size, even
    /// while an earlier drawable's texture is still held, as SceneKit's
    /// renderer holds the last pass it drew into. Direct3D cannot resize the
    /// buffers then, so the element is given a new swap chain, and frames go
    /// on being shown. LAD's viewport, which resolves its scene into the
    /// drawable and draws only into a drawable of the size it asked for,
    /// showed its first frames and nothing after.
    @MainActor
    func testResizingWhileAnEarlierDrawableTextureIsHeld() throws {
        let platform = HeadlessPlatform()
        let element = platform.makeSwapChain() as! HeadlessSwapChainElement
        let layer = layer(width: 32, height: 16)
        layer.framebufferOnly = false
        layer._attach(to: element)
        let first = try XCTUnwrap(layer.nextDrawable())
        let held = first.texture
        draw(first, color: MTLClearColor(red: 0, green: 1, blue: 0, alpha: 1))
        // Kept alive, so that a new swap chain cannot have its address.
        let swapChain = try XCTUnwrap(element.swapChain)
        comAddRef(swapChain)
        defer { comRelease(swapChain) }

        layer.drawableSize = CGSize(width: 20, height: 24)
        let resized = try XCTUnwrap(layer.nextDrawable())
        XCTAssertEqual(resized.texture.width, 20)
        XCTAssertEqual(resized.texture.height, 24)
        draw(resized, color: MTLClearColor(red: 0, green: 0, blue: 1, alpha: 1))
        XCTAssertNotEqual(element.swapChain, swapChain, "the element shows the new swap chain")
        XCTAssertEqual(layer._presentationCount, 2)

        // Frames go on, at the new size, and so does a later resize.
        for _ in 0..<3 {
            let next = try XCTUnwrap(layer.nextDrawable())
            XCTAssertEqual(next.texture.width, 20)
            draw(next, color: MTLClearColor(red: 1, green: 0, blue: 0, alpha: 1))
        }
        layer.drawableSize = CGSize(width: 12, height: 10)
        XCTAssertEqual(try XCTUnwrap(layer.nextDrawable()).texture.width, 12)
        XCTAssertEqual(held.width, 32, "the held texture is still the old drawable's")
        layer._attach(to: nil)
    }

    /// LAD's frame: a multisample scene pass resolved into the drawable,
    /// whose swap chain buffer has no sRGB type of its own.
    @MainActor
    func testResolvingIntoASwapChainBuffer() {
        let platform = HeadlessPlatform()
        let element = platform.makeSwapChain() as! HeadlessSwapChainElement
        let layer = layer(width: 8, height: 8)
        layer.framebufferOnly = false
        layer._attach(to: element)
        let drawable = layer.nextDrawable()!
        let multisample = makeTexture(.bgra8Unorm_srgb, 8, 8, usage: .renderTarget, samples: 4, storage: .memoryless)
        let commandBuffer = queue.makeCommandBuffer()!
        commandBuffer.makeRenderCommandEncoder(descriptor: pass(multisample, clear: MTLClearColor(red: 0.5, green: 0, blue: 1, alpha: 1),
                                                                store: .multisampleResolve, resolve: drawable.texture))!.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        // Linear 0.5 is sRGB 187.5 (187 or 188 within Direct3D's tolerance); BGRA order.
        let resolved = pixel(pixels(drawable.texture, as: UInt8.self), 2, 2, width: 8)
        XCTAssertEqual([resolved[0], resolved[1], resolved[3]], [255, 0, 255])
        XCTAssertTrue([187, 188].contains(resolved[2]), "\(resolved)")
        layer._attach(to: nil)
    }
}
