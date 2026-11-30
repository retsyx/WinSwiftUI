import Foundation
import XCTest
@testable import WSUMetal

/// The device, buffers and textures, without drawing.
final class DeviceTests: MetalTestCase {
    func testTheDeviceIsMadeOnceAndDescribesItself() {
        let first = MTLCreateSystemDefaultDevice()
        let second = MTLCreateSystemDefaultDevice()
        XCTAssertNotNil(first)
        XCTAssertTrue(first === second)
        XCTAssertTrue(first === device)
        XCTAssertFalse(device.name.isEmpty)
        XCTAssertNotEqual(device.registryID, 0)
        XCTAssertTrue(device.supportsTextureSampleCount(1))
        XCTAssertTrue(device.supportsTextureSampleCount(4))
        XCTAssertFalse(device.supportsTextureSampleCount(3))
        XCTAssertGreaterThanOrEqual(device.maxBufferLength, 128 << 20)
    }

    func testBuffersAreProcessorMemory() {
        let empty = device.makeBuffer(length: 64, options: .storageModeShared)!
        XCTAssertEqual(empty.length, 64)
        XCTAssertEqual(empty.storageMode, .shared)
        let zeros = UnsafeRawBufferPointer(start: empty.contents(), count: 64)
        XCTAssertTrue(zeros.allSatisfy { $0 == 0 })

        let values: [Float] = [1, 2, 3, 4.5]
        let filled = buffer(values)
        XCTAssertEqual(filled.length, 16)
        XCTAssertEqual(Array(UnsafeBufferPointer(start: filled.contents().assumingMemoryBound(to: Float.self), count: 4)), values)
        filled.contents().storeBytes(of: 9, toByteOffset: 4, as: Float.self)
        XCTAssertEqual(filled.contents().load(fromByteOffset: 4, as: Float.self), 9)
        filled.didModifyRange(0..<16)

        let managed = device.makeBuffer(length: 8, options: .storageModeManaged)!
        XCTAssertEqual(managed.storageMode, .managed)
        XCTAssertEqual(managed.resourceOptions, .storageModeManaged)
        managed.label = "managed"
        XCTAssertEqual(managed.label, "managed")
        XCTAssertNil(device.makeBuffer(length: device.maxBufferLength + 1, options: []))
    }

    func testAllocationsAreCounted() {
        let before = device.currentAllocatedSize
        var buffer: (any MTLBuffer)? = device.makeBuffer(length: 4096, options: [])
        XCTAssertEqual(device.currentAllocatedSize, before + 4096)
        buffer = nil
        XCTAssertNil(buffer)
        XCTAssertEqual(device.currentAllocatedSize, before)
    }

    func testTextureDescribesItsDescriptor() {
        let texture = makeTexture(.rgba16Float, 30, 20, usage: [.shaderRead, .renderTarget], storage: .private)
        XCTAssertEqual(texture.width, 30)
        XCTAssertEqual(texture.height, 20)
        XCTAssertEqual(texture.depth, 1)
        XCTAssertEqual(texture.pixelFormat, .rgba16Float)
        XCTAssertEqual(texture.textureType, .type2D)
        XCTAssertEqual(texture.storageMode, .private)
        XCTAssertEqual(texture.usage, [.shaderRead, .renderTarget])
        XCTAssertEqual(texture.sampleCount, 1)
        XCTAssertFalse(texture.isFramebufferOnly)
        XCTAssertNil(texture.parent)

        let multisample = makeTexture(.bgra8Unorm_srgb, 8, 8, usage: .renderTarget, samples: 4, storage: .memoryless)
        XCTAssertEqual(multisample.sampleCount, 4)
        XCTAssertEqual(multisample.textureType, .type2DMultisample)
    }

    /// `replace` then `getBytes`, in every format of the design's table that
    /// can be written.
    func testReplaceThenGetBytesRoundTrips() {
        func roundTrip(_ format: MTLPixelFormat, bytesPerPixel: Int, file: StaticString = #filePath, line: UInt = #line) {
            let width = 7, height = 5
            let texture = makeTexture(format, width, height, usage: .shaderRead)
            var bytes = [UInt8](repeating: 0, count: width * height * bytesPerPixel)
            for index in bytes.indices { bytes[index] = UInt8(truncatingIfNeeded: index * 7 + 3) }
            // Half floats and floats need values that survive: use small integers' bit patterns.
            if format == .r16Float || format == .rgba16Float {
                for index in stride(from: 0, to: bytes.count, by: 2) {
                    let half = UInt16(0x3C00 + index)   // 1.0 and up: all finite
                    bytes[index] = UInt8(half & 0xFF)
                    bytes[index + 1] = UInt8(half >> 8)
                }
            }
            if format == .r32Float {
                for index in stride(from: 0, to: bytes.count, by: 4) {
                    withUnsafeBytes(of: Float(index) * 0.25) { bytes.replaceSubrange(index..<index + 4, with: $0) }
                }
            }
            bytes.withUnsafeBytes {
                texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: $0.baseAddress!,
                                bytesPerRow: width * bytesPerPixel)
            }
            var back = [UInt8](repeating: 0xEE, count: bytes.count)
            back.withUnsafeMutableBytes {
                texture.getBytes($0.baseAddress!, bytesPerRow: width * bytesPerPixel, from: MTLRegionMake2D(0, 0, width, height),
                                 mipmapLevel: 0)
            }
            XCTAssertEqual(back, bytes, "\(format)", file: file, line: line)

            // A region inside, with a wider row pitch on both sides.
            let pitch = 3 * bytesPerPixel + 5
            var region = [UInt8](repeating: 0, count: pitch * 2)
            region.withUnsafeMutableBytes {
                texture.getBytes($0.baseAddress!, bytesPerRow: pitch, from: MTLRegionMake2D(2, 1, 3, 2), mipmapLevel: 0)
            }
            for row in 0..<2 {
                let expected = bytes[((1 + row) * width + 2) * bytesPerPixel..<((1 + row) * width + 5) * bytesPerPixel]
                XCTAssertEqual(Array(region[row * pitch..<row * pitch + 3 * bytesPerPixel]), Array(expected), "\(format) region row \(row)",
                               file: file, line: line)
            }
        }
        roundTrip(.bgra8Unorm, bytesPerPixel: 4)
        roundTrip(.bgra8Unorm_srgb, bytesPerPixel: 4)
        roundTrip(.rgba8Unorm, bytesPerPixel: 4)
        roundTrip(.rgba16Float, bytesPerPixel: 8)
        roundTrip(.r8Unorm, bytesPerPixel: 1)
        roundTrip(.r16Float, bytesPerPixel: 2)
        roundTrip(.r32Float, bytesPerPixel: 4)
    }

    func testReplaceIntoARegion() {
        let texture = makeTexture(.rgba8Unorm, 4, 4, usage: .shaderRead)
        let zeros = [UInt8](repeating: 0, count: 64)
        zeros.withUnsafeBytes { texture.replace(region: MTLRegionMake2D(0, 0, 4, 4), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: 16) }
        let patch: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8]
        patch.withUnsafeBytes { texture.replace(region: MTLRegionMake2D(1, 2, 2, 1), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: 8) }
        let all = pixels(texture, as: UInt8.self)
        XCTAssertEqual(pixel(all, 1, 2, width: 4), [1, 2, 3, 4])
        XCTAssertEqual(pixel(all, 2, 2, width: 4), [5, 6, 7, 8])
        XCTAssertEqual(all.filter { $0 != 0 }.count, 8)
    }

    func testDepthTexturesReadBack() {
        let depth = makeTexture(.depth32Float, 4, 2, usage: [.renderTarget, .shaderRead])
        let pass = MTLRenderPassDescriptor()
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 0.375
        pass.depthAttachment.storeAction = .store
        render(pass) { _ in }
        XCTAssertEqual(pixels(depth, as: Float.self, components: 1), [Float](repeating: 0.375, count: 8))
    }

    func testTextureViewsReinterpretWithinAFamily() {
        let texture = makeTexture(.rgba8Unorm, 2, 1, usage: [.shaderRead, .pixelFormatView])
        let bytes: [UInt8] = [10, 20, 30, 40, 50, 60, 70, 80]
        bytes.withUnsafeBytes { texture.replace(region: MTLRegionMake2D(0, 0, 2, 1), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: 8) }
        let view = texture.makeTextureView(pixelFormat: .rgba8Unorm_srgb)!
        XCTAssertEqual(view.pixelFormat, .rgba8Unorm_srgb)
        XCTAssertTrue(view.parent === texture)
        XCTAssertEqual(pixels(view, as: UInt8.self), bytes)
    }
}
