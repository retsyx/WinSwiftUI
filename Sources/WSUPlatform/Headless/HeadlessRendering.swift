import Foundation
import WSUCoreGraphics

/// The headless platform's drawing of an element and its children into a
/// bitmap (`HeadlessElement.renderImage`), with the Core Graphics shim, which
/// draws in software and needs no window.
///
/// Text is drawn as the bridge shows it, whether or not the platform measures
/// it that way (`HeadlessPlatform.measuresTextWithDirectWrite`).
///
/// What an element holds is drawn as the bridge's own rendering
/// (`wsu_element_render_image`) draws it, so far as it goes: frames,
/// transforms, opacity and clips; background colours; shapes' fills and
/// strokes; images, stretched to the element and tinted when they are
/// templates; text; a canvas's commands; a scroll element's content at its
/// offset, cut at the viewport; a symbol named by its code point, as that
/// glyph of Segoe Fluent Icons; what a field or an editor holds, a picker's
/// choice and a segmented control's titles, without the control. Not
/// drawn: anything else of a stock control, shadows,
/// materials, swap-chain content, symbols that font lacks or named
/// otherwise, and other images without pixels (file icons, snapshots,
/// encoded formats other than PNG and JPEG).
/// A gradient is drawn in the colour halfway along it.
@MainActor
enum HeadlessRendering {
    /// Premultiplied B, G, R, A, as the platform keeps pixels.
    private static let pixelLayout = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

    /// The element's frame, in its own coordinates, at `scale` pixels per
    /// point. Nil for an element with no area.
    static func bitmap(of element: HeadlessElement, scale: Double) -> PlatformBitmap? {
        let width = Int((Double(element.frame.width) * scale).rounded(.up))
        let height = Int((Double(element.frame.height) * scale).rounded(.up))
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: space, bitmapInfo: pixelLayout),
              let memory = context.data
        else { return nil }
        // Points from the top left, y growing downward, as the platform has them.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: CGFloat(scale), y: CGFloat(-scale))
        draw(element, in: context, opacity: 1, isTop: true)
        let data = Data(bytes: memory, count: width * 4 * height)
        return PlatformBitmap(width: width, height: height, bytesPerRow: width * 4, data: data, scale: scale)
    }

    /// Draws an element and its children. The top element is drawn in its
    /// own coordinates; every other at its place in its parent's.
    private static func draw(_ element: HeadlessElement, in context: CGContext, opacity inherited: Double, isTop: Bool) {
        guard !element.isHidden, element.opacity > 0 else { return }
        let opacity = inherited * element.opacity
        context.saveGState()
        defer { context.restoreGState() }
        if !isTop {
            let origin = element.originInParent
            context.translateBy(x: origin.x, y: origin.y)
            context.concatenate(transform(element.transform))
        }
        if let clip = element.clip {
            context.addPath(path(clip))
            context.clip()
        }
        context.setAlpha(CGFloat(opacity))
        if element.background.alpha > 0 {
            context.setFillColor(color(element.background))
            context.fill(element.bounds)
        }

        switch element {
        case let shape as HeadlessShapeElement:
            if let fill = shape.fill { fillPath(shape.path, with: fill, evenOdd: shape.usesEvenOddFill, in: context) }
            if let stroke = shape.stroke { strokePath(shape.path, with: stroke, style: shape.strokeStyle, in: context) }
        case let image as HeadlessImageElement:
            if let shown = image.image {
                drawImage(shown, in: image.bounds, interpolation: image.interpolation, tint: image.tint, in: context)
            }
        case let text as HeadlessTextElement:
            drawText(text.runs, options: text.options, in: text.bounds, context: context)
        case let canvas as HeadlessCanvasElement:
            context.saveGState()
            replay(canvas.commands, in: context, opacity: opacity)
            context.restoreGState()
        case let control as HeadlessControl:
            drawText(of: control, in: context)
        default:
            break
        }

        if element.clipsChildrenToBounds { context.clip(to: element.bounds) }
        let shift = element.childCoordinateShift
        context.translateBy(x: -shift.x, y: -shift.y)
        for child in element.children { draw(child, in: context, opacity: opacity, isTop: false) }
    }

    /// A canvas's commands. Its own opacity is relative to the element's.
    private static func replay(_ commands: [DrawCommand], in context: CGContext, opacity: Double) {
        var opacities: [Double] = []
        var current = opacity
        for command in commands {
            switch command {
            case .saveState:
                context.saveGState()
                opacities.append(current)
            case .restoreState:
                // A restore with nothing saved by the commands changes nothing.
                guard let saved = opacities.popLast() else { continue }
                context.restoreGState()
                current = saved
            case .concatenate(let t):
                context.concatenate(transform(t))
            case .clip(let clip, let evenOdd):
                context.addPath(path(clip))
                context.clip(using: evenOdd ? .evenOdd : .winding)
            case .setOpacity(let value):
                current = opacity * value
                context.setAlpha(CGFloat(current))
            case .fill(let shape, let paint, let evenOdd):
                fillPath(shape, with: paint, evenOdd: evenOdd, in: context)
            case .stroke(let shape, let paint, let style):
                strokePath(shape, with: paint, style: style, in: context)
            case .image(let image, let rect, let interpolation, let tint):
                drawImage(image, in: rect, interpolation: interpolation, tint: tint, in: context)
            case .text(let runs, let options, let rect):
                drawText(runs, options: options, in: rect, context: context)
            }
        }
        // Whatever the commands left saved is not the element's to keep.
        for _ in opacities { context.restoreGState() }
    }

    // MARK: Painting

    private static func fillPath(_ shape: PlatformPath, with paint: Paint, evenOdd: Bool, in context: CGContext) {
        guard let fill = paintColor(paint) else { return }
        context.setFillColor(color(fill))
        context.addPath(path(shape))
        context.fillPath(using: evenOdd ? .evenOdd : .winding)
    }

    private static func strokePath(_ shape: PlatformPath, with paint: Paint, style: StrokeStyle, in context: CGContext) {
        guard let stroke = paintColor(paint), style.lineWidth > 0 else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.setStrokeColor(color(stroke))
        context.setLineWidth(CGFloat(style.lineWidth))
        context.setLineCap(CGLineCap(rawValue: style.cap.rawValue) ?? .butt)
        context.setLineJoin(CGLineJoin(rawValue: style.join.rawValue) ?? .miter)
        context.setMiterLimit(CGFloat(style.miterLimit))
        if !style.dashes.isEmpty { context.setLineDash(phase: CGFloat(style.dashPhase), lengths: style.dashes.map { CGFloat($0) }) }
        context.addPath(path(shape))
        context.strokePath()
    }

    /// The colour a paint is drawn in: a colour as it is, a gradient as the
    /// colour halfway along it, a material not at all.
    private static func paintColor(_ paint: Paint) -> PlatformColor? {
        switch paint {
        case .color(let color):
            return color
        case .linearGradient(let stops, _, _), .radialGradient(let stops, _, _, _), .angularGradient(let stops, _, _, _):
            return color(of: stops, at: 0.5)
        case .material:
            return nil
        }
    }

    private static func color(of stops: [GradientStop], at location: Double) -> PlatformColor? {
        let sorted = stops.sorted { $0.location < $1.location }
        guard let first = sorted.first, let last = sorted.last else { return nil }
        if location <= first.location { return first.color }
        if location >= last.location { return last.color }
        for (before, after) in zip(sorted, sorted.dropFirst()) where location <= after.location {
            let span = after.location - before.location
            let f = Float(span > 0 ? (location - before.location) / span : 0)
            func mix(_ a: Float, _ b: Float) -> Float { a + (b - a) * f }
            return PlatformColor(red: mix(before.color.red, after.color.red), green: mix(before.color.green, after.color.green),
                                 blue: mix(before.color.blue, after.color.blue), alpha: mix(before.color.alpha, after.color.alpha))
        }
        return last.color
    }

    /// Text laid out in a box, as a text element of its size shows it.
    private static func drawText(_ runs: [TextRun], options: TextLayoutOptions, in rect: CGRect, context: CGContext) {
        let text = HeadlessPlatform.coreGraphicsText(runs, options)
        context.drawText(text.runs, options: text.options, in: rect, flipped: true)
    }

    /// The text of a field or an editor, or its placeholder, or a picker's
    /// selected item, or a segmented control's titles, each in the middle of
    /// its share of the width. A colour the control was not given is the theme's.
    private static func drawText(of control: HeadlessControl, in context: CGContext) {
        let theme = control.headlessWindow?.effectiveTheme ?? control.platform.theme
        let isDark = theme == .dark || theme == .system && control.platform.appearance.isDark
        /// Black in the light theme and white in the dark one.
        func shade(_ light: Float, _ dark: Float) -> PlatformColor {
            let level: Float = isDark ? 1 : 0
            return PlatformColor(red: level, green: level, blue: level, alpha: isDark ? dark : light)
        }
        let primary = shade(0.89, 1), secondary = shade(0.62, 0.77), disabled = shade(0.36, 0.36)
        /// One line, half way down the box.
        func drawLine(_ run: TextRun, _ alignment: TextAlignment, in box: CGRect) {
            let options = TextLayoutOptions(alignment: alignment, lineLimit: 1, truncation: .clip)
            let height = coreGraphicsSize([run], options, width: .infinity).height
            drawText([run], options: options, in: CGRect(x: box.minX, y: box.midY - height / 2, width: box.width, height: height), context: context)
        }
        if let field = control as? HeadlessField {
            let held = field.controlKind == .secureField ? String(repeating: "\u{2022}", count: field.text.count) : field.text
            let color = !field.isEffectivelyEnabled ? disabled : held.isEmpty ? secondary : field.textColor ?? primary
            let run = TextRun(held.isEmpty ? field.placeholder : held, font: field.effectiveFont, color: color)
            let insets = field.contentInsets
            let box = CGRect(x: insets.leading, y: insets.top, width: Double(field.bounds.width) - insets.leading - insets.trailing,
                             height: Double(field.bounds.height) - insets.top - insets.bottom)
            guard !run.text.isEmpty, box.width > 0, box.height > 0 else { return }
            guard field.controlKind == .textEditor else { return drawLine(run, field.alignment, in: box) }
            let options = TextLayoutOptions(alignment: field.alignment)
            let size = coreGraphicsSize([run], options, width: field.wrapsLines ? box.width : .infinity)
            context.saveGState()
            context.clip(to: box)
            drawText([run], options: options, in: CGRect(origin: box.origin, size: CGSize(width: max(box.width, size.width), height: size.height)),
                     context: context)
            context.restoreGState()
            return
        }
        let font = FontDescription(size: HeadlessControl.sizeMetrics(control.controlSize).fontSize)
        if control.controlKind == .picker, control.value >= 0, Int(control.value) < control.items.count {
            let insets = control.contentInsets
            drawLine(TextRun(control.items[Int(control.value)], font: font, color: control.isEffectivelyEnabled ? primary : disabled), .leading,
                     in: CGRect(x: insets.leading, y: 0, width: Double(control.bounds.width) - insets.leading - insets.trailing,
                                height: Double(control.bounds.height)))
        } else if control.controlKind == .segmented, !control.items.isEmpty {
            let width = control.bounds.width / CGFloat(control.items.count)
            for (index, title) in control.items.enumerated() where !title.isEmpty {
                let isEnabled = control.isEffectivelyEnabled && !control.disabledItems.contains(index)
                drawLine(TextRun(title, font: font, color: isEnabled ? primary : disabled), .center,
                         in: CGRect(x: CGFloat(index) * width, y: 0, width: width, height: control.bounds.height))
            }
        }
    }

    private static func coreGraphicsSize(_ runs: [TextRun], _ options: TextLayoutOptions, width: CGFloat) -> CGSize {
        let text = HeadlessPlatform.coreGraphicsText(runs, options)
        return CGContext.measureText(text.runs, options: text.options, proposed: CGSize(width: width, height: .infinity))
    }

    // MARK: Images

    /// An image stretched to `rect`. A template with a tint is drawn in the
    /// tint, with the image's coverage.
    private static func drawImage(_ image: any PlatformImage, in rect: CGRect, interpolation: ImageInterpolation,
                                  tint: PlatformColor?, in context: CGContext) {
        guard rect.width > 0, rect.height > 0 else { return }
        if let symbol = image as? HeadlessImage, let glyph = glyph(of: symbol) {
            drawGlyph(glyph, sized: symbol.size, in: rect, color: image.isTemplate ? tint : nil, context: context)
            return
        }
        guard var picture = cgImage(of: image) else { return }
        if image.isTemplate, let tint, let tinted = tinted(picture, with: tint) { picture = tinted }
        context.saveGState()
        defer { context.restoreGState() }
        switch interpolation {
        case .none: context.interpolationQuality = .none
        case .high: context.interpolationQuality = .high
        case .default: break
        }
        // Core Graphics draws an image's first row at the top of its
        // rectangle in its own space, where y grows upward.
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(picture, in: CGRect(origin: .zero, size: rect.size))
    }

    private static func iconFont(_ size: CGFloat) -> CGTextFont { CGTextFont(family: "Segoe Fluent Icons", size: size) }

    /// The character of the icon font a symbol ("U+E710") is, if it is
    /// named by its code point and the font has it.
    private static func glyph(of image: HeadlessImage) -> String? {
        guard case .symbol(let name, _) = image.source, name.hasPrefix("U+"), let code = UInt32(name.dropFirst(2), radix: 16),
              let scalar = Unicode.Scalar(code) else { return nil }
        let character = String(scalar)
        return CGContext.nominalGlyphs(Array(character.utf16), font: iconFont(1)).contains { $0 != 0 } ? character : nil
    }

    /// A symbol's glyph as the bridge makes its image: in the middle of a box
    /// of the symbol's size, at that point size whatever the weight, which
    /// is then stretched to `rect`. Without a colour it is black.
    private static func drawGlyph(_ glyph: String, sized size: CGSize, in rect: CGRect, color tint: PlatformColor?, context: CGContext) {
        guard size.width > 0, size.height > 0 else { return }
        let ink = color(tint ?? PlatformColor(red: 0, green: 0, blue: 0, alpha: 1))
        let runs = [CGTextRun(glyph, font: iconFont(size.width), color: ink)]
        let options = CGTextOptions(alignment: .center, lineLimit: 1, truncation: .clip)
        let height = CGContext.measureText(runs, options: options, proposed: CGSize(width: CGFloat.infinity, height: .infinity)).height
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: rect.width / size.width, y: rect.height / size.height)
        context.drawText(runs, options: options, in: CGRect(x: 0, y: (size.height - height) / 2, width: size.width, height: height), flipped: true)
    }

    /// The pixels of a platform image, decoding PNG and JPEG data.
    private static func cgImage(of image: any PlatformImage) -> CGImage? {
        if let bitmap = image.pixels, let space = CGColorSpace(name: CGColorSpace.sRGB) {
            return CGImage(width: bitmap.width, height: bitmap.height, bitsPerComponent: 8, bitsPerPixel: 32,
                           bytesPerRow: bitmap.bytesPerRow, space: space, bitmapInfo: CGBitmapInfo(rawValue: pixelLayout),
                           provider: CGDataProvider(bytes: bitmap.data), decode: nil, shouldInterpolate: true,
                           intent: .defaultIntent)
        }
        guard let headless = image as? HeadlessImage, case .encoded(let type) = headless.source,
              let data = headless.encodedData else { return nil }
        let provider = CGDataProvider(bytes: data)
        switch type {
        case "public.png":
            return CGImage(pngDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        case "public.jpeg":
            return CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        default:
            return nil
        }
    }

    /// The image in one colour, with its coverage.
    private static func tinted(_ image: CGImage, with tint: PlatformColor) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: image.width * 4, space: space, bitmapInfo: pixelLayout),
              let memory = context.data
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let count = image.width * image.height
        let pixels = memory.bindMemory(to: UInt8.self, capacity: count * 4)
        let components = [tint.blue, tint.green, tint.red].map { min(max($0, 0), 1) }
        let tintAlpha = min(max(tint.alpha, 0), 1)
        for index in 0..<count {
            let coverage = Float(pixels[index * 4 + 3]) / 255 * tintAlpha
            for channel in 0..<3 { pixels[index * 4 + channel] = UInt8((components[channel] * coverage * 255).rounded()) }
            pixels[index * 4 + 3] = UInt8((coverage * 255).rounded())
        }
        return context.makeImage()
    }

    // MARK: Conversions

    private static func transform(_ t: PlatformTransform) -> CGAffineTransform {
        CGAffineTransform(a: CGFloat(t.a), b: CGFloat(t.b), c: CGFloat(t.c), d: CGFloat(t.d), tx: CGFloat(t.tx), ty: CGFloat(t.ty))
    }

    static func color(_ c: PlatformColor) -> CGColor {
        CGColor(srgbRed: CGFloat(c.red), green: CGFloat(c.green), blue: CGFloat(c.blue), alpha: CGFloat(c.alpha))
    }

    private static func path(_ platformPath: PlatformPath) -> CGPath {
        let result = CGMutablePath()
        for element in platformPath.elements {
            switch element {
            case .move(let point):
                result.move(to: point)
            case .line(let point):
                result.addLine(to: point)
            case .quadCurve(let point, let control):
                result.addQuadCurve(to: point, control: control)
            case .curve(let point, let control1, let control2):
                result.addCurve(to: point, control1: control1, control2: control2)
            case .closeSubpath:
                result.closeSubpath()
            case .rect(let rect):
                result.addRect(rect)
            case .roundedRect(let rect, let corner, _):
                // Core Graphics takes corners no larger than half the rectangle.
                let width = min(max(0, corner.width), rect.width / 2), height = min(max(0, corner.height), rect.height / 2)
                if width > 0, height > 0 {
                    result.addRoundedRect(in: rect, cornerWidth: width, cornerHeight: height)
                } else {
                    result.addRect(rect)
                }
            case .ellipse(let rect):
                result.addEllipse(in: rect)
            case .arc(let center, let radius, let start, let end, let clockwise):
                // The platform's `clockwise` is Core Graphics's: towards decreasing angles.
                result.addArc(center: center, radius: CGFloat(radius), startAngle: CGFloat(start), endAngle: CGFloat(end),
                              clockwise: clockwise)
            }
        }
        return result
    }
}
