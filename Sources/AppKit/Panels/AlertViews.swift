import WSUPlatform

// What the views in an alert's window look like, for code that draws the
// window into a bitmap (`cacheDisplay(in:to:)`). The platform's dialog shows
// the alert, so the views own no elements and nothing of them is on a screen
// (see the top of Panels/Alerts.swift): each draws itself, in AppKit's
// colours, when the window's content is asked for its picture. The accessory
// view has an element, which is in the dialog and not in the window's content,
// so it is drawn into the picture from there.

/// A view that owns no platform element and draws itself where
/// `cacheDisplay(in:to:)` draws a view it is in.
@MainActor
protocol _NSDrawnWithoutElement: NSView {
    /// Draws the whole view, in its own coordinates.
    func _drawWithoutElement()
}

/// An alert's message or informative text, as the alert's window holds it.
@MainActor
final class _NSAlertLabel: NSTextField, _NSDrawnWithoutElement {
    /// The platform's dialog shows the text; this view shows nothing.
    override var _ownsPlatformElement: Bool { false }
    override var acceptsFirstResponder: Bool { false }
    override func isAccessibilityElement() -> Bool { false }

    private var _text: NSAttributedString {
        NSAttributedString(string: stringValue, attributes: [
            .font: font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize), .foregroundColor: NSColor.labelColor,
        ])
    }

    /// The height of the text, wrapped to `width`.
    func _height(forWidth width: CGFloat) -> CGFloat {
        _text.boundingRect(with: NSSize(width: width, height: 0), options: .usesLineFragmentOrigin).height.rounded(.up)
    }

    func _drawWithoutElement() { _text.draw(in: bounds) }
}

extension _NSAlertButton: _NSDrawnWithoutElement {
    /// The bezel and the title: white on the accent colour for the default
    /// button, red with a destructive action. A check box is its box and its
    /// title.
    func _drawWithoutElement() {
        if _platformKind == .checkBox { return _drawCheckBox() }
        let isProminent = _prominence == .prominent
        let bezel = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        (isProminent && isEnabled ? NSColor.controlAccentColor : .controlColor).setFill()
        bezel.fill()
        NSColor.separatorColor.setStroke()
        bezel.stroke()
        let color: NSColor = !isEnabled ? .disabledControlTextColor
            : isProminent ? .alternateSelectedControlTextColor : hasDestructiveAction ? .systemRed : .controlTextColor
        let title = _title(in: color), size = title.size()
        title.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
    }

    private func _drawCheckBox() {
        let side: CGFloat = 14
        let box = NSRect(x: bounds.minX + 0.5, y: bounds.midY - side / 2, width: side, height: side)
        let bezel = NSBezierPath(roundedRect: box, xRadius: 3, yRadius: 3)
        (state == .off ? NSColor.controlColor : .controlAccentColor).setFill()
        bezel.fill()
        NSColor.separatorColor.setStroke()
        bezel.stroke()
        if state != .off {
            let mark = NSBezierPath()
            mark.move(to: NSPoint(x: box.minX + 3, y: box.midY))
            mark.line(to: NSPoint(x: box.minX + 6, y: box.minY + 3.5))
            mark.line(to: NSPoint(x: box.maxX - 3, y: box.maxY - 3.5))
            mark.lineWidth = 2
            NSColor.alternateSelectedControlTextColor.setStroke()
            mark.stroke()
        }
        let title = _title(in: isEnabled ? .controlTextColor : .disabledControlTextColor)
        title.draw(at: NSPoint(x: box.maxX + 6, y: bounds.midY - title.size().height / 2))
    }

    private func _title(in color: NSColor) -> NSAttributedString {
        NSAttributedString(string: title, attributes: [
            .font: font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize), .foregroundColor: color,
        ])
    }
}

extension NSView {
    /// Draws into the bitmap, which shows `rect` of this view, the views in
    /// it that own no element and draw themselves, and an alert's accessory
    /// view, whose element is in the platform's dialog.
    func _drawViewsWithoutElements(in rect: NSRect, into bitmap: NSBitmapImageRep) {
        var drawn: [any _NSDrawnWithoutElement] = []
        var accessory: NSView?
        let hosted = (window as? _NSAlertPanel)?._hostedAccessory
        func collect(_ view: NSView) {
            guard !view.isHidden else { return }
            if view === hosted {
                accessory = view
                return
            }
            if view._element == nil, let view = view as? any _NSDrawnWithoutElement { drawn.append(view) }
            for child in view.subviews { collect(child) }
        }
        for child in subviews { collect(child) }
        guard !drawn.isEmpty || accessory != nil, let context = bitmap._makeCGContext() else { return }

        // A point of a view in the bitmap's pixels, which count up from its bottom.
        let scaleX = CGFloat(bitmap.pixelsWide) / rect.width, scaleY = CGFloat(bitmap.pixelsHigh) / rect.height
        func place(_ point: NSPoint, of view: NSView) -> CGPoint {
            let here = convert(point, from: view)
            return CGPoint(x: (here.x - rect.minX) * scaleX, y: (isFlipped ? rect.maxY - here.y : here.y - rect.minY) * scaleY)
        }
        for view in drawn {
            let origin = place(.zero, of: view)
            let right = place(NSPoint(x: 1, y: 0), of: view), up = place(NSPoint(x: 0, y: 1), of: view)
            context.saveGState()
            context.concatenate(CGAffineTransform(a: right.x - origin.x, b: right.y - origin.y,
                                                  c: up.x - origin.x, d: up.y - origin.y, tx: origin.x, ty: origin.y))
            context.clip(to: view.bounds)
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                NSGraphicsContext._withCurrent(NSGraphicsContext(cgContext: context, flipped: view.isFlipped)) {
                    view._drawWithoutElement()
                }
            }
            context.restoreGState()
        }
        if let accessory, let element = accessory._element,
           let image = element.renderImage(scale: Double(max(scaleX, scaleY))).flatMap(NSImage._cgImage(of:)) {
            let size = element.frame.size, corner = place(accessory.isFlipped ? NSPoint(x: accessory.bounds.minX, y: accessory.bounds.maxY)
                                                                              : accessory.bounds.origin, of: accessory)
            context.draw(image, in: CGRect(x: corner.x, y: corner.y, width: size.width * scaleX, height: size.height * scaleY))
        }
        bitmap._concealMemory()
    }
}
