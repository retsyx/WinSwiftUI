// `snapshot(atTime:with:antialiasingMode:)`: one frame into textures of the
// renderer's own, over the scene's background colour, read back as an image.

import ShimSupport

extension SCNRenderer {
    func _snapshot(atTime time: TimeInterval, size: CGSize, antialiasingMode: SCNAntialiasingMode) -> NSImage {
        guard let device else { fatalError("WSUSceneKit: SCNRenderer has no Metal device to render with") }
        // A renderer has no screen: a point is a pixel.
        let width = max(1, Int(size.width.rounded())), height = max(1, Int(size.height.rounded()))
        var samples: Int
        switch antialiasingMode {
        case .none: samples = 1
        case .multisampling2X: samples = 2
        case .multisampling4X: samples = 4
        case .multisampling8X: samples = 8
        case .multisampling16X: samples = 16
        }
        while samples > 1 && !device.supportsTextureSampleCount(samples) { samples /= 2 }

        func texture(_ format: MTLPixelFormat, samples: Int) -> any MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height,
                                                                      mipmapped: false)
            descriptor.usage = .renderTarget
            descriptor.storageMode = samples > 1 ? .private : .shared
            if samples > 1 {
                descriptor.textureType = .type2DMultisample
                descriptor.sampleCount = samples
            }
            guard let made = device.makeTexture(descriptor: descriptor) else {
                fatalError("WSUSceneKit: no snapshot texture of \(width) × \(height)")
            }
            return made
        }
        let color = texture(.rgba8Unorm_srgb, samples: samples)
        let resolved = samples > 1 ? texture(.rgba8Unorm_srgb, samples: 1) : color
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = color
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = _snapshotBackground()
        if samples > 1 {
            pass.colorAttachments[0].resolveTexture = resolved
            pass.colorAttachments[0].storeAction = .multisampleResolve
        } else {
            pass.colorAttachments[0].storeAction = .store
        }
        pass.depthAttachment.texture = texture(.depth32Float, samples: samples)
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = usesReverseZ ? 0 : 1
        pass.depthAttachment.storeAction = .dontCare

        guard let commandBuffer = _snapshotQueue(device).makeCommandBuffer() else {
            fatalError("WSUSceneKit: no command buffer for a snapshot")
        }
        commandBuffer.label = "SceneKit snapshot"
        sceneTime = time
        _renderFrame(viewport: CGRect(x: 0, y: 0, width: width, height: height), commandBuffer: commandBuffer, pass: pass)
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        let bytesPerRow = width * 4
        let pixels = NSMutableData(length: bytesPerRow * height)!
        resolved.getBytes(pixels.mutableBytes, bytesPerRow: bytesPerRow, from: MTLRegionMake2D(0, 0, width, height),
                          mipmapLevel: 0)
        // The colours are premultiplied, which is what the surface shader writes.
        guard let provider = CGDataProvider(data: pixels), let space = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow,
                                  space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            fatalError("WSUSceneKit: the snapshot's pixels did not make an image")
        }
        return NSImage(cgImage: image, size: NSSize(width: width, height: height))
    }

    /// The scene's background as a clear colour: linear, premultiplied.
    /// Transparent black without one.
    private func _snapshotBackground() -> MTLClearColor {
        SCNTransaction.lock()
        defer { SCNTransaction.unlock() }
        guard let contents = scene?.background._state.shown.contents else { return MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0) }
        guard let color = RenderValues.linearColor(contents) else {
            unimplemented(case: "SCNScene.background with contents of type \(type(of: contents)), for a snapshot")
        }
        let alpha = Double(color.w)
        return MTLClearColor(red: Double(color.x) * alpha, green: Double(color.y) * alpha, blue: Double(color.z) * alpha,
                             alpha: alpha)
    }
}
