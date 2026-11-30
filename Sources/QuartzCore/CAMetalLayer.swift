// CAMetalLayer: a layer whose contents Metal renders.

import ShimSupport

/// A displayable render target vended by a CAMetalLayer.
public protocol CAMetalDrawable: MTLDrawable {
    /// The texture to render the frame into.
    var texture: any MTLTexture { get }
    /// The layer that vended the drawable.
    var layer: CAMetalLayer { get }
}

/// A layer that vends drawables: textures that Metal renders into and that
/// the layer then shows.
open class CAMetalLayer: CALayer {
    public override init() {
        super.init()
    }

    public override init(layer: Any) {
        super.init(layer: layer)
        guard let other = layer as? CAMetalLayer else { return }
        device = other.device
        pixelFormat = other.pixelFormat
        framebufferOnly = other.framebufferOnly
        drawableSize = other.drawableSize
        maximumDrawableCount = other.maximumDrawableCount
        presentsWithTransaction = other.presentsWithTransaction
        colorspace = other.colorspace
        wantsExtendedDynamicRangeContent = other.wantsExtendedDynamicRangeContent
        displaySyncEnabled = other.displaySyncEnabled
        allowsNextDrawableTimeout = other.allowsNextDrawableTimeout
    }

    /// The device that creates the drawables' textures.
    open var device: (any MTLDevice)?

    /// The pixel format of the drawables' textures.
    open var pixelFormat: MTLPixelFormat = .bgra8Unorm

    /// Whether the drawables' textures can only be render targets.
    open var framebufferOnly: Bool = true

    /// The size of the drawables' textures, in pixels.
    open var drawableSize: CGSize = .zero

    /// How many drawables the layer keeps: two or three.
    open var maximumDrawableCount: Int = 3

    /// Whether a drawable is shown with the layer transaction that is current
    /// when it is presented, instead of as soon as it is ready.
    open var presentsWithTransaction: Bool = false

    /// The colour space of the rendered content, or nil for the display's.
    open var colorspace: CGColorSpace?

    open var wantsExtendedDynamicRangeContent: Bool = false

    /// Whether presenting waits for the display's refresh.
    open var displaySyncEnabled: Bool = true

    /// Whether `nextDrawable()` gives up after a second with none available.
    open var allowsNextDrawableTimeout: Bool = true

    /// Waits for a drawable to become available and returns it, or nil when
    /// the layer cannot provide one.
    open func nextDrawable() -> (any CAMetalDrawable)? {
        unimplemented()
    }
}
