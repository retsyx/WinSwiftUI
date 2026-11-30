import XCTest
import WSUMetal

final class MetalDescriptorTests: XCTestCase {
    func testTextureDescriptor() {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: 640, height: 480,
                                                                  mipmapped: false)
        XCTAssertEqual(descriptor.textureType, .type2D)
        XCTAssertEqual(descriptor.pixelFormat, .bgra8Unorm_srgb)
        XCTAssertEqual(descriptor.width, 640)
        XCTAssertEqual(descriptor.height, 480)
        XCTAssertEqual(descriptor.depth, 1)
        XCTAssertEqual(descriptor.mipmapLevelCount, 1)
        XCTAssertEqual(descriptor.sampleCount, 1)
        XCTAssertEqual(descriptor.usage, .shaderRead)

        descriptor.textureType = .type2DMultisample
        descriptor.sampleCount = 4
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .memoryless
        XCTAssertEqual(descriptor.resourceOptions, .storageModeMemoryless)
        descriptor.resourceOptions = [.storageModePrivate, .cpuCacheModeWriteCombined]
        XCTAssertEqual(descriptor.storageMode, .private)
        XCTAssertEqual(descriptor.cpuCacheMode, .writeCombined)

        let copy = descriptor.copy() as? MTLTextureDescriptor
        XCTAssertEqual(copy?.sampleCount, 4)
        XCTAssertEqual(copy?.textureType, .type2DMultisample)
        XCTAssertEqual(copy?.usage, [.renderTarget, .shaderRead])
        XCTAssertEqual(copy?.storageMode, .private)
    }

    func testMipmappedDescriptorsAskForAFullChain() {
        func levels(_ width: Int, _ height: Int) -> Int {
            MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height,
                                                     mipmapped: true).mipmapLevelCount
        }
        XCTAssertEqual(levels(1, 1), 1)
        XCTAssertEqual(levels(2, 1), 2)
        XCTAssertEqual(levels(256, 16), 9)
        XCTAssertEqual(levels(300, 200), 9)
        let cube = MTLTextureDescriptor.textureCubeDescriptor(pixelFormat: .rgba16Float, size: 64, mipmapped: true)
        XCTAssertEqual(cube.mipmapLevelCount, 7)
        XCTAssertEqual(cube.textureType, .typeCube)
    }

    func testRenderPassDescriptor() {
        let pass = MTLRenderPassDescriptor()
        // Reading an attachment creates it with Metal's defaults.
        XCTAssertNil(pass.colorAttachments[0].texture)
        XCTAssertEqual(pass.colorAttachments[0].loadAction, .dontCare)
        XCTAssertEqual(pass.colorAttachments[0].storeAction, .store)
        XCTAssertEqual(pass.colorAttachments[0].clearColor.alpha, 1)
        XCTAssertEqual(pass.depthAttachment.loadAction, .clear)
        XCTAssertEqual(pass.depthAttachment.storeAction, .dontCare)
        XCTAssertEqual(pass.depthAttachment.clearDepth, 1)
        XCTAssertEqual(pass.stencilAttachment.clearStencil, 0)
        XCTAssertEqual(pass.renderTargetWidth, 0)

        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0.25, green: 0.5, blue: 0.75, alpha: 1)
        pass.colorAttachments[0].storeAction = .multisampleResolve
        pass.depthAttachment.clearDepth = 0
        pass.renderTargetWidth = 128
        pass.renderTargetHeight = 64
        // The same object comes back for the same index.
        XCTAssertTrue(pass.colorAttachments[0] === pass.colorAttachments[0])
        XCTAssertFalse(pass.colorAttachments[0] === pass.colorAttachments[1])
        XCTAssertEqual(pass.colorAttachments[0].clearColor.blue, 0.75)

        let copy = pass.copy() as! MTLRenderPassDescriptor
        XCTAssertFalse(copy.colorAttachments[0] === pass.colorAttachments[0])
        XCTAssertEqual(copy.colorAttachments[0].loadAction, .clear)
        XCTAssertEqual(copy.colorAttachments[0].storeAction, .multisampleResolve)
        XCTAssertEqual(copy.colorAttachments[0].clearColor.red, 0.25)
        XCTAssertEqual(copy.depthAttachment.clearDepth, 0)
        XCTAssertEqual(copy.renderTargetWidth, 128)

        // Assigning nil restores the default.
        pass.colorAttachments[0] = nil
        XCTAssertEqual(pass.colorAttachments[0].loadAction, .dontCare)
        pass.depthAttachment = nil
        XCTAssertEqual(pass.depthAttachment.clearDepth, 1)
    }

    func testRenderPipelineDescriptor() {
        let descriptor = MTLRenderPipelineDescriptor()
        XCTAssertEqual(descriptor.rasterSampleCount, 1)
        let attachment: MTLRenderPipelineColorAttachmentDescriptor = descriptor.colorAttachments[0]
        XCTAssertEqual(attachment.pixelFormat, .invalid)
        XCTAssertFalse(attachment.isBlendingEnabled)
        XCTAssertEqual(attachment.sourceRGBBlendFactor, .one)
        XCTAssertEqual(attachment.destinationRGBBlendFactor, .zero)
        XCTAssertEqual(attachment.rgbBlendOperation, .add)
        XCTAssertEqual(attachment.writeMask, .all)

        attachment.pixelFormat = .rgba8Unorm
        attachment.isBlendingEnabled = true
        attachment.rgbBlendOperation = .max
        attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        descriptor.rasterSampleCount = 4
        descriptor.label = "mask"
        XCTAssertEqual(descriptor.colorAttachments[0].pixelFormat, .rgba8Unorm)

        let copy = descriptor.copy() as! MTLRenderPipelineDescriptor
        XCTAssertEqual(copy.label, "mask")
        XCTAssertEqual(copy.rasterSampleCount, 4)
        XCTAssertEqual(copy.colorAttachments[0].rgbBlendOperation, .max)
        XCTAssertEqual(copy.colorAttachments[0].destinationAlphaBlendFactor, .oneMinusSourceAlpha)
        XCTAssertFalse(copy.colorAttachments[0] === attachment)

        descriptor.reset()
        XCTAssertNil(descriptor.label)
        XCTAssertEqual(descriptor.rasterSampleCount, 1)
        XCTAssertEqual(descriptor.colorAttachments[0].pixelFormat, .invalid)
    }

    func testStructuresAndRawValues() {
        let clear = MTLClearColor()
        XCTAssertEqual([clear.red, clear.green, clear.blue, clear.alpha], [0, 0, 0, 0])
        XCTAssertEqual(MTLClearColorMake(1, 2, 3, 4).alpha, 4)

        let region = MTLRegionMake2D(1, 2, 30, 40)
        XCTAssertEqual([region.origin.x, region.origin.y, region.origin.z], [1, 2, 0])
        XCTAssertEqual([region.size.width, region.size.height, region.size.depth], [30, 40, 1])
        XCTAssertEqual(MTLRegionMake3D(0, 0, 5, 1, 1, 6).size.depth, 6)
        XCTAssertEqual(MTLRegionMake1D(3, 9).size.height, 1)

        let viewport = MTLViewport(originX: 0, originY: 0, width: 800, height: 600, znear: 0, zfar: 1)
        XCTAssertEqual(viewport.zfar, 1)
        XCTAssertEqual(MTLScissorRect(x: 1, y: 2, width: 3, height: 4).height, 4)

        // Values that are stored in files or compared with Apple's.
        XCTAssertEqual(MTLPixelFormat.bgra8Unorm_srgb.rawValue, 81)
        XCTAssertEqual(MTLPixelFormat.rgba16Float.rawValue, 115)
        XCTAssertEqual(MTLPixelFormat.r16Float.rawValue, 25)
        XCTAssertEqual(MTLPixelFormat.depth32Float.rawValue, 252)
        XCTAssertEqual(MTLResourceOptions.storageModePrivate.rawValue, 32)
        XCTAssertEqual(MTLResourceOptions.storageModeShared.rawValue, 0)
        XCTAssertEqual(MTLColorWriteMask.all.rawValue, 15)
        XCTAssertEqual(MTLPrimitiveType.triangleStrip.rawValue, 4)
        XCTAssertEqual(MTLIndexType.uint32.rawValue, 1)
        XCTAssertEqual(MTLCommandBufferStatus.completed.rawValue, 4)
        XCTAssertEqual(MTLStoreAction.multisampleResolve.rawValue, 2)
        XCTAssertEqual(MTLTextureUsage.renderTarget.rawValue, 4)
    }

    func testCompileOptions() {
        let options = MTLCompileOptions()
        XCTAssertTrue(options.fastMathEnabled)
        options.preprocessorMacros = ["SAMPLES": NSNumber(value: 4)]
        let copy = options.copy() as? MTLCompileOptions
        XCTAssertEqual(copy?.preprocessorMacros?["SAMPLES"] as? NSNumber, NSNumber(value: 4))
    }
}
