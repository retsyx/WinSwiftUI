import ShimSupport
import WSUPlatform

// Drawing is recorded, not rasterized. While a view's `draw(_:)` runs, the
// current graphics context has a recorder, and the drawing classes
// (NSBezierPath, NSColor, NSImage, string drawing, NSAffineTransform) append
// the platform's draw commands to it. The view's canvas element then shows
// the list.

/// Collects the draw commands of one drawing pass, with the part of the
/// graphics state that commands do not carry themselves: the fill and stroke
/// colours.
final class _NSDrawingRecorder {
    struct State {
        var fill = PlatformColor.black
        var stroke = PlatformColor.black
    }

    private(set) var commands: [DrawCommand] = []
    var state = State()
    private var saved: [State] = []

    func append(_ command: DrawCommand) {
        commands.append(command)
    }

    func saveState() {
        saved.append(state)
        commands.append(.saveState)
    }

    /// Restores the most recently saved state. An unmatched restore is
    /// ignored, as Core Graphics ignores it.
    func restoreState() {
        guard let previous = saved.popLast() else { return }
        state = previous
        commands.append(.restoreState)
    }

    /// The commands recorded, with every state that was saved and not
    /// restored closed, so that the list leaves the canvas as it found it.
    func finish() -> [DrawCommand] {
        while !saved.isEmpty { restoreState() }
        return commands
    }

    /// Records commands that show content stored top-down (text, an image)
    /// in `rect`. In a context whose y axis points up the content is turned
    /// the right way up first.
    func appendUpright(in rect: NSRect, contextIsFlipped: Bool, _ command: DrawCommand) {
        if contextIsFlipped {
            commands.append(command)
        } else {
            commands.append(.saveState)
            commands.append(.concatenate(_NSGeometry.uprightTransform(in: rect)))
            commands.append(command)
            commands.append(.restoreState)
        }
    }
}

/// The graphics contexts of one thread: the current one, and those saved by
/// `NSGraphicsContext.saveGraphicsState()`.
private final class _NSGraphicsContextStack {
    var current: NSGraphicsContext?
    var saved: [NSGraphicsContext?] = []

    static var forThisThread: _NSGraphicsContextStack {
        let key = "WSUAppKit.NSGraphicsContext"
        if let stack = Thread.current.threadDictionary[key] as? _NSGraphicsContextStack { return stack }
        let stack = _NSGraphicsContextStack()
        Thread.current.threadDictionary[key] = stack
        return stack
    }
}

extension NSGraphicsContext {
    static var _current: NSGraphicsContext? {
        get { _NSGraphicsContextStack.forThisThread.current }
        set { _NSGraphicsContextStack.forThisThread.current = newValue }
    }

    /// Saves the current context's state and remembers which context is
    /// current, so that the matching restore brings both back.
    static func _saveCurrent() {
        let stack = _NSGraphicsContextStack.forThisThread
        stack.current?.saveGraphicsState()
        stack.saved.append(stack.current)
    }

    static func _restoreCurrent() {
        let stack = _NSGraphicsContextStack.forThisThread
        guard let context = stack.saved.popLast() else { return }
        stack.current = context
        context?.restoreGraphicsState()
    }

    /// Runs `body` with `context` as the thread's current context.
    static func _withCurrent(_ context: NSGraphicsContext, _ body: () -> Void) {
        let stack = _NSGraphicsContextStack.forThisThread
        let outer = stack.current
        let depth = stack.saved.count
        stack.current = context
        body()
        // Saves the body left open do not outlive it.
        if stack.saved.count > depth { stack.saved.removeLast(stack.saved.count - depth) }
        stack.current = outer
    }

    /// The recorder that drawing goes to now, with whether the context is
    /// flipped. Nil when there is no current context or it does not record:
    /// drawing then goes nowhere, as it does on macOS without a context.
    static var _recording: (recorder: _NSDrawingRecorder, isFlipped: Bool)? {
        guard let context = _current, let recorder = context._recorder else { return nil }
        return (recorder, context.isFlipped)
    }
}

// MARK: Conversions to the platform's drawing values

extension NSBezierPath {
    /// The path as the platform takes it.
    var _platformPath: PlatformPath {
        var elements: [PlatformPath.Element] = []
        elements.reserveCapacity(elementCount)
        var points = [NSPoint](repeating: .zero, count: 3)
        for index in 0..<elementCount {
            switch element(at: index, associatedPoints: &points) {
            case .moveTo: elements.append(.move(to: points[0]))
            case .lineTo: elements.append(.line(to: points[0]))
            case .curveTo: elements.append(.curve(to: points[2], control1: points[0], control2: points[1]))
            case .closePath: elements.append(.closeSubpath)
            }
        }
        return PlatformPath(elements)
    }

    var _strokeStyle: StrokeStyle {
        var count = 0
        getLineDash(nil, count: &count, phase: nil)
        var pattern = [CGFloat](repeating: 0, count: count)
        var phase: CGFloat = 0
        if count > 0 { getLineDash(&pattern, count: &count, phase: &phase) }
        let cap: LineCap
        switch lineCapStyle {
        case .butt: cap = .butt
        case .round: cap = .round
        case .square: cap = .square
        }
        let join: LineJoin
        switch lineJoinStyle {
        case .miter: join = .miter
        case .round: join = .round
        case .bevel: join = .bevel
        }
        return StrokeStyle(lineWidth: Double(lineWidth), cap: cap, join: join, miterLimit: Double(miterLimit),
                           dashes: pattern.map { Double($0) }, dashPhase: Double(phase))
    }
}

extension NSFont {
    /// The font as the platform describes fonts.
    var _platformFont: FontDescription {
        // AppKit's weights run from -1 to 1 with regular at 0; the platform's
        // from 100 to 900 with regular at 400. The named weights map to
        // their namesakes, and a weight between two of them to the nearer.
        let named: [(CGFloat, Int)] = [
            (Weight.ultraLight.rawValue, 100), (Weight.thin.rawValue, 200), (Weight.light.rawValue, 300),
            (Weight.regular.rawValue, 400), (Weight.medium.rawValue, 500), (Weight.semibold.rawValue, 600),
            (Weight.bold.rawValue, 700), (Weight.heavy.rawValue, 800), (Weight.black.rawValue, 900),
        ]
        let weight = named.min { abs($0.0 - _weight.rawValue) < abs($1.0 - _weight.rawValue) }?.1 ?? 400
        switch _face {
        case .system:
            return FontDescription(size: Double(pointSize), weight: weight, isItalic: _isItalic)
        case .systemMonospacedDigit:
            return FontDescription(size: Double(pointSize), weight: weight, isItalic: _isItalic, hasMonospacedDigits: true)
        case .systemMonospaced:
            return FontDescription(size: Double(pointSize), weight: weight, isItalic: _isItalic, design: .monospaced)
        case .named(let name):
            return FontDescription(family: name, size: Double(pointSize), weight: weight, isItalic: _isItalic)
        }
    }

    var _platformMetrics: FontMetrics {
        let font = _platformFont
        return _onMain { Platform.current.metrics(for: font) }
    }
}

/// An attributed string as the platform lays text out: runs of one font and
/// colours, and the options of its first paragraph style. An offset from the
/// baseline, and the pattern and colour of an underline or a strikethrough,
/// have no place in a run and are not shown.
struct _NSTextLayout {
    var runs: [TextRun] = []
    var options = TextLayoutOptions()

    init(_ string: NSAttributedString) {
        let whole = NSRange(location: 0, length: string.length)
        var paragraph: NSParagraphStyle?
        string.enumerateAttributes(in: whole, options: []) { attributes, range, _ in
            // AppKit's defaults: Helvetica 12 and black. The system font
            // stands in for Helvetica.
            let font = attributes[.font] as? NSFont ?? NSFont.systemFont(ofSize: 12)
            let color = (attributes[.foregroundColor] as? NSColor)?._platformColor ?? .black
            var run = TextRun(string.attributedSubstring(from: range).string, font: font._platformFont, color: color)
            run.isUnderlined = _NSTextLayout.isSet(attributes[.underlineStyle])
            run.isStruckThrough = _NSTextLayout.isSet(attributes[.strikethroughStyle])
            if let kern = attributes[.kern] as? NSNumber { run.tracking = kern.doubleValue }
            if let tracking = attributes[.tracking] as? NSNumber { run.tracking = tracking.doubleValue }
            run.backgroundColor = (attributes[.backgroundColor] as? NSColor)?._platformColor
            runs.append(run)
            if paragraph == nil { paragraph = attributes[.paragraphStyle] as? NSParagraphStyle }
        }
        guard let paragraph else { return }
        switch paragraph.alignment {
        case .center: options.alignment = .center
        case .right: options.alignment = .trailing
        case .left, .natural, .justified: options.alignment = .leading
        }
        options.lineSpacing = Double(paragraph.lineSpacing)
        switch paragraph.lineBreakMode {
        case .byTruncatingTail: (options.lineLimit, options.truncation) = (1, .tail)
        case .byTruncatingHead: (options.lineLimit, options.truncation) = (1, .head)
        case .byTruncatingMiddle: (options.lineLimit, options.truncation) = (1, .middle)
        case .byClipping: (options.lineLimit, options.truncation) = (1, .clip)
        case .byWordWrapping, .byCharWrapping: break
        }
    }

    private static func isSet(_ value: Any?) -> Bool {
        if let number = value as? NSNumber { return number.intValue != 0 }
        if let style = value as? NSUnderlineStyle { return !style.isEmpty }
        return false
    }

    /// The size the text takes in a proposed size, where an infinite
    /// dimension means unconstrained.
    func size(proposed: CGSize) -> CGSize {
        let runs = self.runs, options = self.options
        return _onMain { Platform.current.measureText(runs, options: options, proposed: proposed) }
    }

    static let unconstrained = CGSize(width: CGFloat.infinity, height: CGFloat.infinity)
}
