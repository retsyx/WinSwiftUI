import WSUPlatform

// The one place where AppKit's coordinates meet the platform's.
//
// AppKit measures from the bottom left with y growing upward: screens from
// the bottom-left corner of the primary screen, a window from the bottom-left
// corner of its frame, a view from the bottom-left corner of its bounds unless
// it is flipped. The platform measures everything from the top left with y
// growing downward. Every conversion between the two is one of the functions
// below; nothing else in the module flips a y coordinate for the platform.

enum _NSGeometry {
    // MARK: Screens

    /// The primary screen's frame in the platform's coordinates. AppKit's
    /// screen coordinates are measured from its bottom-left corner.
    static func primaryScreenFrame(_ screens: [ScreenInfo]) -> CGRect {
        (screens.first(where: \.isPrimary) ?? screens.first)?.frame ?? .zero
    }

    /// A rectangle in the platform's screen coordinates, as AppKit places it.
    static func appKitScreenRect(_ rect: CGRect, primary: CGRect) -> NSRect {
        NSRect(x: rect.minX - primary.minX, y: primary.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    /// A rectangle in AppKit's screen coordinates, as the platform places it.
    static func platformScreenRect(_ rect: NSRect, primary: CGRect) -> CGRect {
        CGRect(x: rect.minX + primary.minX, y: primary.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    static func appKitScreenPoint(_ point: CGPoint, primary: CGRect) -> NSPoint {
        NSPoint(x: point.x - primary.minX, y: primary.maxY - point.y)
    }

    static func platformScreenPoint(_ point: NSPoint, primary: CGRect) -> CGPoint {
        CGPoint(x: point.x + primary.minX, y: primary.maxY - point.y)
    }

    // MARK: Windows

    /// A point in a platform window's content coordinates, in AppKit's window
    /// coordinates. AppKit's are the frame's, from its bottom-left corner;
    /// `contentArea` is where the content area is in them
    /// (`NSWindow._contentArea`): inside the border, below the title bar and
    /// the menu bar.
    static func windowPoint(fromContent point: CGPoint, contentArea: NSRect) -> NSPoint {
        NSPoint(x: contentArea.minX + point.x, y: contentArea.maxY - point.y)
    }

    static func contentPoint(fromWindow point: NSPoint, contentArea: NSRect) -> CGPoint {
        CGPoint(x: point.x - contentArea.minX, y: contentArea.maxY - point.y)
    }

    // MARK: Views

    /// The coordinate space a view gives its subviews, and the size of the
    /// element that shows it.
    struct ViewSpace: Equatable {
        /// The view's bounds: the rectangle its subviews' frames are measured in.
        var bounds: NSRect
        /// The size of the view's element, which is its frame's size.
        var elementSize: NSSize
        var isFlipped: Bool

        var scaleX: CGFloat { bounds.width != 0 ? elementSize.width / bounds.width : 1 }
        var scaleY: CGFloat { bounds.height != 0 ? elementSize.height / bounds.height : 1 }
    }

    /// Where an element goes in its parent element, and the transform that
    /// scales it when the parent view's bounds are scaled against its frame.
    struct Placement: Equatable {
        var frame: CGRect
        var transform: PlatformTransform
    }

    /// The placement of a subview's element inside its superview's element.
    ///
    /// The element's origin is the subview's top-left corner measured from
    /// the superview's top-left corner. In a flipped superview that is the
    /// frame's origin less the bounds' origin. In an unflipped one the frame's
    /// top edge is `maxY`, and its distance below the superview's top edge is
    /// `bounds.maxY - frame.maxY`: this is why a subview's element moves when
    /// its superview's height changes.
    static func placement(ofSubviewFrame frame: NSRect, in space: ViewSpace) -> Placement {
        let sx = space.scaleX, sy = space.scaleY
        let x = (frame.minX - space.bounds.minX) * sx
        let y = space.isFlipped ? (frame.minY - space.bounds.minY) * sy : (space.bounds.maxY - frame.maxY) * sy
        let transform = sx == 1 && sy == 1
            ? PlatformTransform.identity
            : PlatformTransform(a: Double(sx), b: 0, c: 0, d: Double(sy), tx: 0, ty: 0)
        return Placement(frame: CGRect(x: x, y: y, width: frame.width, height: frame.height), transform: transform)
    }

    /// The transform that takes a point in a view's own coordinates to its
    /// element's: what a view's drawing is transformed by on its canvas.
    static func drawingTransform(for space: ViewSpace) -> PlatformTransform {
        let sx = Double(space.scaleX), sy = Double(space.scaleY)
        if space.isFlipped {
            return PlatformTransform(a: sx, b: 0, c: 0, d: sy,
                                     tx: -Double(space.bounds.minX) * sx, ty: -Double(space.bounds.minY) * sy)
        }
        return PlatformTransform(a: sx, b: 0, c: 0, d: -sy,
                                 tx: -Double(space.bounds.minX) * sx, ty: Double(space.bounds.maxY) * sy)
    }

    /// A rectangle in a view's own coordinates, in its element's.
    static func elementRect(of rect: NSRect, in space: ViewSpace) -> CGRect {
        guard !rect.isNull else { return .null }
        let t = drawingTransform(for: space)
        let x0 = t.a * Double(rect.minX) + t.tx, x1 = t.a * Double(rect.maxX) + t.tx
        let y0 = t.d * Double(rect.minY) + t.ty, y1 = t.d * Double(rect.maxY) + t.ty
        return CGRect(x: min(x0, x1), y: min(y0, y1), width: abs(x1 - x0), height: abs(y1 - y0))
    }

    /// A rectangle of a view's element, in the view's own coordinates. The
    /// bounds, for a view scaled to nothing on either axis.
    static func viewRect(of rect: CGRect, in space: ViewSpace) -> NSRect {
        let t = drawingTransform(for: space)
        guard !rect.isNull, t.a != 0, t.d != 0 else { return space.bounds }
        let x0 = (Double(rect.minX) - t.tx) / t.a, x1 = (Double(rect.maxX) - t.tx) / t.a
        let y0 = (Double(rect.minY) - t.ty) / t.d, y1 = (Double(rect.maxY) - t.ty) / t.d
        return NSRect(x: min(x0, x1), y: min(y0, y1), width: abs(x1 - x0), height: abs(y1 - y0))
    }

    /// The transform that shows upright content in `rect` of a coordinate
    /// space whose y axis points up: it mirrors the space about the
    /// rectangle's horizontal midline. Text and images are stored top-down,
    /// so drawing them in an unflipped context needs this around them.
    static func uprightTransform(in rect: NSRect) -> PlatformTransform {
        PlatformTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: Double(rect.minY + rect.maxY))
    }
}

// MARK: Reaching the platform from code that is not on the main actor

/// Runs `body` on the main actor and returns its result.
///
/// Colours, images, pasteboards, screens and graphics contexts are not
/// main-actor types in AppKit, but the platform is. Their members come
/// through here. On the main thread the body runs in place; from another
/// thread it runs on the main queue while the caller waits, as AppKit's own
/// calls into the window server do.
func _onMain<T>(_ body: @MainActor () throws -> T) rethrows -> T {
    try withoutActuallyEscaping(body) { escaping in
        // A main-actor closure called from a function the compiler cannot
        // prove is on the main actor. The two branches make sure it is.
        let call = unsafeBitCast(escaping, to: (() throws -> T).self)
        if Thread.isMainThread { return try call() }
        return try DispatchQueue.main.sync { try call() }
    }
}
