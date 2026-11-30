import ShimSupport
import WSUPlatform

// Cursors from images. A cursor made with `NSCursor(image:hotSpot:)` is shown
// as the platform's image cursor; a system cursor clears any image cursor and
// shows the platform's cursor of its kind. AppKit measures a cursor's hot spot
// from the top-left corner of its image, as the platform does, so it passes
// through unchanged.

extension NSCursor {
    /// Shows the cursor over an element: a window's root, whose cursor is the
    /// cursor wherever nothing inside it has its own.
    func _show(on root: any PlatformElement) {
        switch _kind {
        case .system:
            root.setCursorImage(nil, hotSpot: .zero)
            root.cursor = _platformCursor
        case .custom(let image, let hotSpot):
            guard let platformImage = image._platformImage() else {
                unimplemented("a cursor from an image that has no pixels the platform can show")
            }
            root.setCursorImage(platformImage, hotSpot: CGPoint(x: hotSpot.x, y: hotSpot.y))
        }
    }
}
