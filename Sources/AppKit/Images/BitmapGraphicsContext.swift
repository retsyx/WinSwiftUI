import ShimSupport
import WSUPlatform

// Drawing into bitmaps.
//
// A graphics context made over a bitmap (`NSGraphicsContext(bitmapImageRep:)`,
// an image's `lockFocus`) or over a caller's `CGContext` draws through Core
// Graphics: the drawing classes (NSBezierPath, NSColor, NSImage, NSRect's
// fill, NSAffineTransform) call the context's `CGContext`, whose every call
// has written its pixels to the bitmap's memory before it returns (see
// WSUCoreGraphics's Context.swift). The context a view draws in records
// instead (Runtime/GraphicsRecorder.swift). Strings drawn into a Core
// Graphics context are laid out and drawn by Core Graphics's text engine
// (WSUCoreGraphics's Text.swift), which agrees with the platform's text
// elements; their sizes, while such a context is current, come from it too.

/// How images are resampled when drawn.
public enum NSImageInterpolation: UInt, Sendable {
    case `default` = 0
    case none = 1
    case low = 2
    case medium = 4
    case high = 3
}

extension NSGraphicsContext {
    /// A context that draws into a bitmap, unflipped, or nil when the
    /// bitmap's format cannot be drawn into: planar data, alpha that is not
    /// premultiplied, grey with alpha, or RGB in other than 32 bits a pixel,
    /// as Apple's refuses. The context keeps the bitmap.
    public convenience init?(bitmapImageRep bitmapRep: NSBitmapImageRep) {
        guard let context = bitmapRep._makeCGContext() else { return nil }
        self.init(cgContext: context, flipped: false)
        _drawingTarget = bitmapRep
    }

    /// A context over a bitmap that AppKit made for itself (an image's
    /// focus), flipped or not.
    convenience init(_bitmap bitmap: NSBitmapImageRep, context: CGContext, flipped: Bool) {
        self.init(cgContext: context, flipped: flipped)
        _drawingTarget = bitmap
    }

    /// The Core Graphics context drawing goes to now, with whether the
    /// current context is flipped. Nil when there is no current context or
    /// it records instead.
    static var _drawingCG: (context: CGContext, isFlipped: Bool)? {
        guard let current = _current, let context = current._cgContext else { return nil }
        return (context, current.isFlipped)
    }
}

// MARK: The drawing classes, through Core Graphics

extension NSAttributedString {
    /// The string as Core Graphics draws text (WSUCoreGraphics's Text.swift):
    /// the runs and options the platform's text takes (`_NSTextLayout`), so
    /// the same attributes count, with each run in its foreground colour's
    /// Core Graphics colour, as the context's other drawing takes colours.
    var _cgText: (runs: [CGTextRun], options: CGTextOptions) {
        let layout = _NSTextLayout(self)
        var runs: [CGTextRun] = []
        var position = 0
        for run in layout.runs {
            let attributes = position < length ? attributes(at: position, effectiveRange: nil) : [:]
            let color = attributes[.foregroundColor] as? NSColor
            runs.append(CGTextRun(run.text, font: run.font._cgTextFont, color: color?.cgColor ?? CGColor(gray: 0, alpha: 1),
                                  isUnderlined: run.isUnderlined, isStruckThrough: run.isStruckThrough,
                                  tracking: CGFloat(run.tracking),
                                  backgroundColor: (attributes[.backgroundColor] as? NSColor)?.cgColor))
            position += run.text.utf16.count
        }
        return (runs, layout.options._cgTextOptions)
    }
}

/// The font an attributed string names, as Core Text reads it (WSUCoreText).
extension NSFont: CGTextFontSource {
    package var cgTextFont: CGTextFont { _platformFont._cgTextFont }
}

extension FontDescription {
    var _cgTextFont: CGTextFont {
        let design: CGTextFont.Design
        switch self.design {
        case .default: design = .default
        case .monospaced: design = .monospaced
        case .rounded: design = .rounded
        case .serif: design = .serif
        }
        return CGTextFont(family: family, size: CGFloat(size), weight: weight, isItalic: isItalic, design: design,
                          hasMonospacedDigits: hasMonospacedDigits)
    }
}

extension TextLayoutOptions {
    /// String drawing never shrinks text, so the scale factor has no
    /// counterpart.
    var _cgTextOptions: CGTextOptions {
        let alignment: CGTextOptions.Alignment
        switch self.alignment {
        case .leading: alignment = .leading
        case .center: alignment = .center
        case .trailing: alignment = .trailing
        }
        let truncation: CGTextOptions.Truncation
        switch self.truncation {
        case .tail: truncation = .tail
        case .head: truncation = .head
        case .middle: truncation = .middle
        case .clip: truncation = .clip
        }
        return CGTextOptions(alignment: alignment, lineLimit: lineLimit, truncation: truncation,
                             lineSpacing: CGFloat(lineSpacing))
    }
}

extension NSBezierPath {
    func _fill(in context: CGContext) {
        context.beginPath()
        context.addPath(cgPath)
        context.fillPath(using: windingRule == .evenOdd ? .evenOdd : .winding)
    }

    func _stroke(in context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.setLineWidth(lineWidth)
        context.setMiterLimit(miterLimit)
        switch lineCapStyle {
        case .butt: context.setLineCap(.butt)
        case .round: context.setLineCap(.round)
        case .square: context.setLineCap(.square)
        }
        switch lineJoinStyle {
        case .miter: context.setLineJoin(.miter)
        case .round: context.setLineJoin(.round)
        case .bevel: context.setLineJoin(.bevel)
        }
        var count = 0
        getLineDash(nil, count: &count, phase: nil)
        if count > 0 {
            var pattern = [CGFloat](repeating: 0, count: count)
            var phase: CGFloat = 0
            getLineDash(&pattern, count: &count, phase: &phase)
            context.setLineDash(phase: phase, lengths: pattern)
        }
        context.beginPath()
        context.addPath(cgPath)
        context.strokePath()
    }

    func _addClip(in context: CGContext) {
        context.beginPath()
        context.addPath(cgPath)
        context.clip(using: windingRule == .evenOdd ? .evenOdd : .winding)
    }
}

extension NSRect {
    /// Fills the rectangle in a Core Graphics context with its fill colour.
    /// Source-over draws over what is there; copy and clear replace it.
    func _fill(in context: CGContext, using operation: NSCompositingOperation) {
        switch operation {
        case .sourceOver:
            context.fill(self)
        case .copy:
            // The rectangle becomes the colour, alpha and all: cleared, then
            // filled over the cleared pixels.
            context.clear(self)
            context.fill(self)
        case .clear:
            context.clear(self)
        default:
            unimplemented("filling a rectangle with a compositing operation other than source-over, copy or clear")
        }
    }
}

extension NSImage {
    /// Draws the part `source` of the image (in its own space, from its
    /// bottom-left corner) scaled into `target` through Core Graphics.
    /// `upright` says whether the image is to come out the right way up in
    /// a flipped context.
    func _draw(in context: CGContext, isFlipped contextIsFlipped: Bool, target: NSRect, source: NSRect,
               operation: NSCompositingOperation, fraction: CGFloat, respectFlipped: Bool,
               hints: [NSImageRep.HintKey: Any]?) {
        guard operation == .sourceOver || operation == .copy else {
            unimplemented("drawing an image with a compositing operation other than source-over or copy")
        }
        let whole = NSRect(origin: .zero, size: size)
        let upright = !contextIsFlipped || respectFlipped
        let sx = target.width / source.width, sy = target.height / source.height
        let fullHeight = whole.height * sy
        // Where the whole image falls when `source` is scaled onto `target`;
        // as in the recording branch of `draw(in:from:operation:fraction:respectFlipped:hints:)`.
        let fullMinY = contextIsFlipped && upright
            ? target.maxY + source.minY * sy - fullHeight
            : target.minY - source.minY * sy
        let full = NSRect(x: target.minX - source.minX * sx, y: fullMinY, width: whole.width * sx, height: fullHeight)

        context.saveGState()
        defer { context.restoreGState() }
        if operation == .copy { context.clear(target) }
        if source != whole { context.clip(to: target) }
        if fraction < 1 { context.setAlpha(max(0, fraction)) }
        if let interpolation = hints?[.interpolation] as? NSImageInterpolation ?? (hints?[.interpolation] as? NSNumber)
            .flatMap({ NSImageInterpolation(rawValue: $0.uintValue) }),
           let quality = CGInterpolationQuality(rawValue: Int32(interpolation.rawValue)) {
            context.interpolationQuality = quality
        }

        if let handler = _drawingHandler {
            // The handler draws in a space of the image's size, flipped or
            // not as it asked; map that space onto where the image falls.
            let sameSense = handler.flipped == contextIsFlipped
            let transform = sameSense == upright
                ? CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: full.minX, ty: full.minY)
                : CGAffineTransform(a: sx, b: 0, c: 0, d: -sy, tx: full.minX, ty: full.maxY)
            context.concatenate(transform)
            NSGraphicsContext._withCurrent(NSGraphicsContext(cgContext: context, flipped: handler.flipped)) {
                _ = handler.draw(whole)
            }
            return
        }
        var proposed = target
        guard let image = cgImage(forProposedRect: &proposed, context: NSGraphicsContext.current, hints: hints) else {
            return
        }
        // Core Graphics puts an image's first row at the high-y side of the
        // rectangle: upright in an unflipped context. In a flipped one the
        // image is mirrored about its midline to come out upright.
        if contextIsFlipped && upright {
            context.concatenate(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: full.minY + full.maxY))
        }
        context.draw(image, in: full)
    }
}
