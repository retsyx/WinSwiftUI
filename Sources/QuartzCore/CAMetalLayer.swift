// CAMetalLayer: a layer whose contents Metal renders.

import ShimSupport

/// A displayable render target vended by a CAMetalLayer.
public protocol CAMetalDrawable: MTLDrawable {
    /// The texture to render the frame into.
    var texture: any MTLTexture { get }
    /// The layer that vended the drawable.
    var layer: CAMetalLayer { get }
}

/// What shows a `CAMetalLayer`'s drawables on screen: the swap chain of the
/// view the layer backs. The AppKit shim supplies one while that view is in a
/// window, and the Metal shim renders into it. Not Apple API.
public protocol _CAMetalLayerSurface: AnyObject, Sendable {
    /// Sets the size, in pixels, and the format of the swap chain's buffers.
    /// False when the swap chain cannot have them. Any thread.
    func configure(pixelWidth: Int, pixelHeight: Int, pixelFormat: MTLPixelFormat) -> Bool
    /// The swap chain as an `IDXGISwapChain1 *` with a reference added for
    /// the caller, or nil before it is configured. Any thread.
    var nativeSwapChain: UnsafeMutableRawPointer? { get }
    /// The Direct3D 11 device the swap chain is made on, as an
    /// `ID3D11Device *` with a reference added for the caller, or nil when
    /// there is none. Off the main thread this waits for it.
    var nativeDevice: UnsafeMutableRawPointer? { get }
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
        _explicitDrawableSize = other._explicitDrawableSize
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
    open var pixelFormat: MTLPixelFormat = .bgra8Unorm {
        didSet { _configureSurface() }
    }

    /// Whether the drawables' textures can only be render targets.
    open var framebufferOnly: Bool = true

    /// The size of the drawables' textures, in pixels. Until it is set it
    /// follows the layer: its bounds' size times its contents scale.
    open var drawableSize: CGSize {
        get {
            _explicitDrawableSize
                ?? CGSize(width: bounds.width * contentsScale, height: bounds.height * contentsScale)
        }
        set {
            _explicitDrawableSize = newValue
            _configureSurface()
        }
    }

    private var _explicitDrawableSize: CGSize?

    open override var bounds: CGRect {
        didSet { if _explicitDrawableSize == nil { _configureSurface() } }
    }

    open override var contentsScale: CGFloat {
        didSet { if _explicitDrawableSize == nil { _configureSurface() } }
    }

    /// The swap chain that shows the layer, while the view it backs is in a
    /// window. Set by the AppKit shim. Not Apple API.
    public weak var _surface: (any _CAMetalLayerSurface)? {
        didSet { _configureSurface() }
    }

    /// Makes a drawable for a layer from its surface. The Metal shim
    /// registers this once: the layer knows where its drawables are shown,
    /// and Metal knows how to make a texture of a swap chain's buffer. Not
    /// Apple API.
    public nonisolated(unsafe) static var _makeDrawable: ((CAMetalLayer, any _CAMetalLayerSurface) -> (any CAMetalDrawable)?)?

    /// Gives the surface the size and format the drawables are to have.
    private func _configureSurface() {
        guard let surface = _surface else { return }
        let size = drawableSize
        guard size.width >= 1, size.height >= 1 else { return }
        _ = surface.configure(pixelWidth: Int(size.width.rounded()), pixelHeight: Int(size.height.rounded()),
                              pixelFormat: pixelFormat)
    }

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
    ///
    /// A layer that no window shows has nowhere to present, and gives nil.
    open func nextDrawable() -> (any CAMetalDrawable)? {
        guard let surface = _surface else { return nil }
        guard let make = CAMetalLayer._makeDrawable else {
            unimplemented("CAMetalLayer.nextDrawable(): no Metal implementation has registered how to make a drawable")
        }
        return make(self, surface)
    }
}
