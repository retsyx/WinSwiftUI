import ShimSupport

// Drawing conveniences that AppKit adds to other types.

extension NSGraphicsContext {
    /// A context that draws into a bitmap, or nil when the bitmap's format
    /// cannot be drawn into.
    public convenience init?(bitmapImageRep bitmapRep: NSBitmapImageRep) { unimplemented() }
}

extension NSRect {
    /// Fills the rectangle with the current fill colour in the current
    /// graphics context.
    public func fill(using operation: NSCompositingOperation = NSGraphicsContext.current?.compositingOperation ?? .sourceOver) {
        unimplemented()
    }

    /// Draws a frame of `width` just inside the rectangle with the current
    /// fill colour in the current graphics context.
    public func frame(withWidth width: CGFloat = 1.0,
                      using operation: NSCompositingOperation = NSGraphicsContext.current?.compositingOperation ?? .sourceOver) {
        unimplemented()
    }

    /// Intersects the current graphics context's clipping path with the rectangle.
    public func clip() { unimplemented() }
}

extension RunLoop.Mode {
    /// The mode a run loop is in while the user drags, resizes or otherwise
    /// tracks with the pointer held down.
    public static let eventTracking = RunLoop.Mode("NSEventTrackingRunLoopMode")

    /// The mode a run loop is in while it waits on a modal panel.
    public static let modalPanel = RunLoop.Mode("NSModalPanelRunLoopMode")
}
