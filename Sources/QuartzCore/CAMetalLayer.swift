// CAMetalLayer: a layer whose contents Metal renders.
//
// The layer's drawables come from a store on the Metal device
// (`_MTLDrawableStore`). While the view the layer backs is in a window, the
// AppKit shim gives the layer its platform swap-chain element with
// `_attach(to:)`: the store then makes a flip-model swap chain for
// composition, and the layer hands it to the element, on the main thread,
// with `PlatformSwapChainElement.setSwapChain(_:)`; the element only shows
// it. A layer in no window renders into textures of its own, so off-screen
// use and tests work the same way. See Docs/renderer-architecture.md.

import Dispatch
import ShimSupport
import WSUPlatform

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
        explicitDrawableSize = other.explicitDrawableSize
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

    private var explicitDrawableSize: CGSize?

    /// The size of the drawables' textures, in pixels. Until it is set, the
    /// layer's bounds times its contents scale.
    open var drawableSize: CGSize {
        get { explicitDrawableSize ?? CGSize(width: bounds.width * contentsScale, height: bounds.height * contentsScale) }
        set { explicitDrawableSize = newValue }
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

    // MARK: Drawables

    private let lock = NSLock()
    private var store: _MTLDrawableStore?
    private var element: (any PlatformSwapChainElement)?
    /// The swap chain the element was last given, by the store's count.
    private var handedGeneration: Int?
    private var drawableCount = 0

    /// Waits for a drawable to become available and returns it, or nil when
    /// the layer cannot provide one: it has no device or no size, or none
    /// became free within a second while `allowsNextDrawableTimeout` is set.
    open func nextDrawable() -> (any CAMetalDrawable)? {
        guard let store = prepareStore() else { return nil }
        let texture = store.acquire(timeout: allowsNextDrawableTimeout ? 1 : nil)
        // Resizing may have made a new swap chain.
        handNewSwapChain(of: store)
        guard let texture else { return nil }
        lock.lock()
        drawableCount += 1
        let identifier = drawableCount
        lock.unlock()
        return _CAMetalLayerDrawable(layer: self, store: store, texture: texture, drawableID: identifier,
                                     syncInterval: displaySyncEnabled ? 1 : 0)
    }

    /// Brings the store in line with the layer's settings, and hands a new
    /// swap chain to the element. Nil when the layer has no device or size.
    private func prepareStore() -> _MTLDrawableStore? {
        guard let device else { return nil }
        let size = drawableSize
        let width = Int(size.width.rounded()), height = Int(size.height.rounded())
        guard width >= 1, height >= 1 else { return nil }
        lock.lock()
        if store == nil || store!.metalDevice !== device { store = _MTLDrawableStore(device: device) }
        let store = self.store!
        let element = self.element
        lock.unlock()
        store.configure(_MTLDrawableStore.Configuration(
            width: width, height: height, pixelFormat: pixelFormat, framebufferOnly: framebufferOnly,
            bufferCount: max(2, min(3, maximumDrawableCount)), opaque: isOpaque, swapChain: element != nil,
            scale: Double(contentsScale)))
        handNewSwapChain(of: store)
        return store
    }

    /// Hands the store's swap chain to the element when the element has not
    /// been given that one yet.
    private func handNewSwapChain(of store: _MTLDrawableStore) {
        lock.lock()
        let generation = store.swapChainGeneration
        guard let element, handedGeneration != generation, let swapChain = store.retainedSwapChain() else {
            lock.unlock()
            return
        }
        handedGeneration = generation
        lock.unlock()
        hand(swapChain, to: element)
    }

    /// Gives `swapChain` (a reference the caller added, or nil) to the
    /// element, on the main thread.
    private func hand(_ swapChain: UnsafeMutableRawPointer?, to element: any PlatformSwapChainElement) {
        let box = _UncheckedSendable((element, swapChain))
        let give: @Sendable () -> Void = {
            MainActor.assumeIsolated { box.value.0.setSwapChain(box.value.1) }
            if let swapChain = box.value.1 { _MTLDrawableStore.releaseSwapChain(swapChain) }
        }
        if Thread.isMainThread { give() } else { DispatchQueue.main.async(execute: give) }
    }

    /// Connects the layer to the platform element that shows it, or
    /// disconnects it with nil. The AppKit shim calls this, on the main
    /// thread, when the view the layer backs enters or leaves a window. While
    /// connected the drawables are a swap chain's buffers, which the layer
    /// hands to the element; otherwise they are textures. Not Apple API.
    @MainActor
    public func _attach(to element: (any PlatformSwapChainElement)?) {
        lock.lock()
        let previous = self.element
        self.element = element
        handedGeneration = nil
        lock.unlock()
        if let previous, previous !== element { previous.setSwapChain(nil) }
        // Make the swap chain now when the layer can, so that the element
        // has it before the first frame.
        _ = prepareStore()
    }

    /// The platform element that shows the layer, while it has one. Not Apple API.
    public var _element: (any PlatformSwapChainElement)? {
        lock.lock()
        defer { lock.unlock() }
        return element
    }

    /// The texture of the drawable presented last, for a layer that no
    /// element shows; nil before the first presentation. Not Apple API: for
    /// tests and off-screen use.
    public var _lastPresentedTexture: (any MTLTexture)? {
        lock.lock()
        let store = self.store
        lock.unlock()
        return store?.lastPresented.texture
    }

    /// How many drawables have been presented. Not Apple API.
    public var _presentationCount: Int {
        lock.lock()
        let store = self.store
        lock.unlock()
        return store?.lastPresented.count ?? 0
    }
}

/// A value that crosses to another thread without a check, because the
/// receiver is known to be the right one.
struct _UncheckedSendable<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

/// A drawable of a CAMetalLayer. It holds one of the layer's places until it
/// is presented or let go.
final class _CAMetalLayerDrawable: NSObject, CAMetalDrawable, _MTLSubmissionPresentable, @unchecked Sendable {
    let texture: any MTLTexture
    let layer: CAMetalLayer
    let drawableID: Int
    private let store: _MTLDrawableStore
    private let syncInterval: Int
    private let lock = NSLock()
    private var handlers: [MTLDrawablePresentedHandler] = []
    private var shown = false
    private var presentRequested = false
    private var shownTime: TimeInterval = 0

    init(layer: CAMetalLayer, store: _MTLDrawableStore, texture: any MTLTexture, drawableID: Int, syncInterval: Int) {
        self.layer = layer
        self.store = store
        self.texture = texture
        self.drawableID = drawableID
        self.syncInterval = syncInterval
        super.init()
    }

    deinit {
        // Dropped without being presented: its place is free again.
        if !shown { store.relinquish() }
    }

    var presentedTime: TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return shownTime
    }

    func addPresentedHandler(_ block: @escaping MTLDrawablePresentedHandler) {
        lock.lock()
        handlers.append(block)
        lock.unlock()
    }

    /// Presents after every command already committed that renders into it.
    func present() {
        lock.lock()
        let first = !presentRequested
        presentRequested = true
        lock.unlock()
        guard first else { return }
        _MTLEnqueueOnSubmissionQueue(store.metalDevice) { [self] in _presentOnSubmissionQueue() }
    }

    func present(at presentationTime: TimeInterval) {
        let delay = presentationTime - CACurrentMediaTime()
        guard delay > 0 else { return present() }
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [self] in present() }
    }

    /// Presents no sooner than `duration` after the previous drawable was
    /// shown. Drawables are shown in order, one per refresh at most, so this
    /// presents as soon as the commands that render into it have run.
    func present(afterMinimumDuration duration: TimeInterval) {
        present()
    }

    func _presentOnSubmissionQueue() {
        lock.lock()
        guard !shown else {
            lock.unlock()
            return
        }
        shown = true
        presentRequested = true
        lock.unlock()
        store.presentOnSubmissionQueue(texture, syncInterval: syncInterval)
        let time = CACurrentMediaTime()
        lock.lock()
        shownTime = time
        let handlers = self.handlers
        self.handlers = []
        lock.unlock()
        store.relinquish()
        if !handlers.isEmpty {
            let box = _UncheckedSendable(handlers)
            DispatchQueue.global().async { [self] in for handler in box.value { handler(self) } }
        }
    }
}
