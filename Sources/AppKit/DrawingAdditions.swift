import ShimSupport

// Drawing conveniences that AppKit adds to other types.

// `NSGraphicsContext(bitmapImageRep:)` is in Images/BitmapGraphicsContext.swift.

extension NSRect {
    /// Fills the rectangle with the current fill colour in the current
    /// graphics context. A bitmap context takes source-over, copy and clear;
    /// a view's context, which records, source-over.
    public func fill(using operation: NSCompositingOperation = NSGraphicsContext.current?.compositingOperation ?? .sourceOver) {
        if let (context, _) = NSGraphicsContext._drawingCG { return _fill(in: context, using: operation) }
        guard NSGraphicsContext._recording != nil else { return }
        guard operation == .sourceOver else {
            unimplemented("filling a rectangle in a view's drawing with a compositing operation other than source-over")
        }
        NSBezierPath(rect: self).fill()
    }

    /// Draws a frame of `width` just inside the rectangle with the current
    /// fill colour in the current graphics context: four rectangles along
    /// its edges, the bottom and top ones the full width.
    public func frame(withWidth width: CGFloat = 1.0,
                      using operation: NSCompositingOperation = NSGraphicsContext.current?.compositingOperation ?? .sourceOver) {
        let rect = standardized
        let w = min(width, rect.width / 2), h = min(width, rect.height / 2)
        guard w > 0, h > 0 else { return }
        NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: h).fill(using: operation)
        NSRect(x: rect.minX, y: rect.maxY - h, width: rect.width, height: h).fill(using: operation)
        NSRect(x: rect.minX, y: rect.minY + h, width: w, height: rect.height - 2 * h).fill(using: operation)
        NSRect(x: rect.maxX - w, y: rect.minY + h, width: w, height: rect.height - 2 * h).fill(using: operation)
    }

    /// Intersects the current graphics context's clipping path with the rectangle.
    public func clip() { NSBezierPath.clip(self) }
}

// On a Mac, AppKit makes both of these modes common modes of the main run
// loop, so that a timer or source added for `.common` runs while the loop
// runs in either. Here they are not, and cannot be: Foundation on Windows
// keeps its Core Foundation private. `CFRunLoopAddCommonMode` is linked
// into Foundation.dll and not exported from it (no Core Foundation function
// is: none of the DLL's 13,449 exports, nor any other runtime DLL's), the
// SDK has no Core Foundation module to import, and `RunLoop` has no API for
// common modes (its `getCFRunLoop()` is unavailable). Linking the SDK's
// static Core Foundation would give a second copy with run loops of its
// own. So running the main loop in one of these modes runs only what was
// added for that mode by name: `RunLoop.main.run(mode: .eventTracking,
// before:)` returns false at once when nothing was.

extension RunLoop.Mode {
    /// The mode a run loop is in while the user drags, resizes or otherwise
    /// tracks with the pointer held down. Not a common mode here (see above).
    public static let eventTracking = RunLoop.Mode("NSEventTrackingRunLoopMode")

    /// The mode a run loop is in while it waits on a modal panel. Not a
    /// common mode here (see above).
    public static let modalPanel = RunLoop.Mode("NSModalPanelRunLoopMode")
}
