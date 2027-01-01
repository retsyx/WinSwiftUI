import ShimSupport
import WSUPlatform

// A view's drawing cached in a bitmap (`bitmapImageRepForCachingDisplay(in:)`,
// `cacheDisplay(in:to:)`).
//
// The view's drawing is what the platform shows of it: its element, with its
// subviews' elements and the hosted elements of controls and SwiftUI content,
// rendered by the platform into an image (`PlatformElement.renderImage`).
// Drawing it again through `draw(_:)` would leave out everything the platform
// draws itself, which is most of a window. The rendering has the platform's
// limits: no swap-chain content, stock controls perhaps simplified. A view in
// no window has no element, and is given one for the time of the rendering.
// Only the views of an alert's window, which the platform's dialog shows in
// their place, are drawn by themselves, over it (Panels/AlertViews.swift).

extension NSView {
    /// What `bitmapImageRepForCachingDisplay(in:)` does: a cleared bitmap of
    /// 8-bit sRGB with premultiplied alpha, `rect`'s size in points, at the
    /// window's backing scale (one pixel a point for a view in no window).
    /// Nil for an empty rectangle.
    func _bitmapForCachingDisplay(in rect: NSRect) -> NSBitmapImageRep? {
        let scale = window?.backingScaleFactor ?? 1
        let width = Int((rect.width * scale).rounded(.up)), height = Int((rect.height * scale).rounded(.up))
        guard width > 0, height > 0 else { return nil }
        let bitmap = NSBitmapImageRep(_premultipliedWidth: width, height: height)
        bitmap.size = rect.size
        return bitmap
    }

    /// What `cacheDisplay(in:to:)` does: the part of the view in `rect`, as
    /// the platform renders the view's element, fills the bitmap, scaled
    /// from the rectangle's points to the bitmap's pixels. The bitmap is
    /// cleared first, so where the view draws nothing it is transparent.
    func _cacheDisplay(in rect: NSRect, to bitmap: NSBitmapImageRep) {
        guard rect.width > 0, rect.height > 0, bitmap.pixelsWide > 0, bitmap.pixelsHigh > 0 else { return }
        _withElementsInNoWindow { _cacheElement(in: rect, to: bitmap) }
    }

    private func _cacheElement(in rect: NSRect, to bitmap: NSBitmapImageRep) {
        guard let element = _element else {
            unimplemented("NSView.cacheDisplay of a view without an element of its own")
        }
        // What hasn't been drawn yet, as in a window that was never on
        // screen, is drawn for this.
        _displayIfNeededInSubtree()
        _window?._commitLayers(in: self)
        // A view too large to draw whole shows only a part: the one asked for.
        _drawPartsShowing(rect)
        // The rectangle in the element's coordinates, from its top-left.
        let space = _NSGeometry.ViewSpace(bounds: bounds, elementSize: frame.size, isFlipped: isFlipped)
        let t = _NSGeometry.drawingTransform(for: space)
        let corners = [NSPoint(x: rect.minX, y: rect.minY), NSPoint(x: rect.maxX, y: rect.maxY)].map {
            CGPoint(x: t.a * Double($0.x) + t.c * Double($0.y) + t.tx, y: t.b * Double($0.x) + t.d * Double($0.y) + t.ty)
        }
        let area = CGRect(x: min(corners[0].x, corners[1].x), y: min(corners[0].y, corners[1].y),
                          width: abs(corners[1].x - corners[0].x), height: abs(corners[1].y - corners[0].y))
        // Pixels per point: as many as the bitmap has for the rectangle.
        let scale = max(CGFloat(bitmap.pixelsWide) / area.width, CGFloat(bitmap.pixelsHigh) / area.height)
        let rendered = element.renderImage(scale: Double(scale))
        NSView._draw(rendered.flatMap(NSImage._cgImage(of:)), ofElementSized: element.frame.size, area: area, into: bitmap)
        _drawViewsWithoutElements(in: rect, into: bitmap)
    }

    /// What `render(in:)` of the view's layer does: what the view's element
    /// shows now, as it was last drawn, in the layer's coordinates. A view
    /// that is in no window shows nothing.
    func _renderLayer(in context: CGContext) {
        guard let element = _element, let layer = _layer else { return }
        let size = element.frame.size, t = context.ctm
        let scale = abs(t.a * t.d - t.b * t.c).squareRoot()
        guard size.width > 0, size.height > 0, scale > 0,
              let image = element.renderImage(scale: Double(scale)).flatMap(NSImage._cgImage(of:)) else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: layer.bounds.minX, y: layer.bounds.minY)
        if layer.isGeometryFlipped {
            context.translateBy(x: 0, y: size.height)
            context.scaleBy(x: 1, y: -1)
        }
        context.draw(image, in: CGRect(origin: .zero, size: size))
    }

    /// Clears the bitmap and draws into it the part `area` (from the top
    /// left, in points) of an element's rendering, which is `size` points.
    static func _draw(_ image: CGImage?, ofElementSized size: CGSize, area: CGRect, into bitmap: NSBitmapImageRep) {
        guard let context = bitmap._makeCGContext() else {
            unimplemented("NSView.cacheDisplay into a bitmap of this layout: 8-bit RGB with premultiplied alpha is drawn into")
        }
        context.clear(CGRect(x: 0, y: 0, width: bitmap.pixelsWide, height: bitmap.pixelsHigh))
        if let image {
            // Core Graphics measures up from the bottom: the element's top
            // edge, `area.minY` above the area's top, goes that far above
            // the bitmap's top.
            let scaleX = CGFloat(bitmap.pixelsWide) / area.width, scaleY = CGFloat(bitmap.pixelsHigh) / area.height
            let destination = CGRect(x: -area.minX * scaleX,
                                     y: CGFloat(bitmap.pixelsHigh) + area.minY * scaleY - size.height * scaleY,
                                     width: size.width * scaleX, height: size.height * scaleY)
            context.draw(image, in: destination)
        }
        bitmap._concealMemory()
    }
}
