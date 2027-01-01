// Text in a bitmap context: laid out with DirectWrite, drawn with the
// context's Direct2D render target.
//
// Apple's Core Graphics has no such calls (its text comes from Core Text),
// so this is `package` API, for AppKit's string drawing into a Core Graphics
// context. It takes the few plain values below rather than the platform's
// (this module does not import WSUPlatform); AppKit converts its attributes
// to them.
//
// One text engine's answers. What is drawn and measured here agrees with
// what the native bridge shows and measures for the same text (Bridge/src/
// Text.cpp): the same family for each font, the same decisions about
// wrapping, line limits and truncation, and lines as high as a text element
// makes them, in points. The bridge decides with XAML's TextBlock; here the
// same decisions are made with DirectWrite's layout, which XAML's text is
// shaped and broken by, and the line heights XAML gives each font (see
// `Engine.lineMetrics`).

import WinSDK
import ShimSupport

// MARK: The values

/// A font as text drawing takes it. A family of nil is the system's UI font
/// in the given design; a family that is not installed is the system font
/// too.
package struct CGTextFont: Hashable, Sendable {
    package enum Design: Hashable, Sendable { case `default`, monospaced, rounded, serif }

    package var family: String?
    /// In points.
    package var size: CGFloat
    /// 100 to 900; 400 is regular, 700 bold.
    package var weight: Int
    package var isItalic: Bool
    package var design: Design
    /// Digits of equal width.
    package var hasMonospacedDigits: Bool

    package init(family: String? = nil, size: CGFloat, weight: Int = 400, isItalic: Bool = false,
                 design: Design = .default, hasMonospacedDigits: Bool = false) {
        self.family = family
        self.size = size
        self.weight = weight
        self.isItalic = isItalic
        self.design = design
        self.hasMonospacedDigits = hasMonospacedDigits
    }
}

/// A stretch of text with one font, colour and set of decorations.
package struct CGTextRun {
    package var text: String
    package var font: CGTextFont
    package var color: CGColor
    package var isUnderlined: Bool
    package var isStruckThrough: Bool
    /// Extra space after each character, in points.
    package var tracking: CGFloat
    /// What is filled behind the run on each line it is on, as high as the
    /// line; nil for nothing. It takes no space.
    package var backgroundColor: CGColor?

    package init(_ text: String, font: CGTextFont, color: CGColor, isUnderlined: Bool = false,
                 isStruckThrough: Bool = false, tracking: CGFloat = 0, backgroundColor: CGColor? = nil) {
        self.text = text
        self.font = font
        self.color = color
        self.isUnderlined = isUnderlined
        self.isStruckThrough = isStruckThrough
        self.tracking = tracking
        self.backgroundColor = backgroundColor
    }
}

/// A font object of a framework above this one (AppKit's `NSFont`), as text
/// drawing takes it. Core Text reads an attributed string's font through
/// this: on Apple's platforms that font is a `CTFont`, toll-free bridged with
/// `NSFont`, and Core Text does not depend on AppKit here either.
package protocol CGTextFontSource: AnyObject {
    var cgTextFont: CGTextFont { get }
}

/// How text is broken into lines and placed in its box.
package struct CGTextOptions: Equatable, Sendable {
    package enum Alignment: Sendable { case leading, center, trailing }

    /// What happens to text that does not fit: an ellipsis at its end, its
    /// start or its middle, or the text cut off at the box's edge with no
    /// ellipsis (which measures as tail truncation does).
    package enum Truncation: Sendable { case tail, head, middle, clip }

    package var alignment: Alignment
    /// The most lines shown; nil for no limit. One line does not wrap.
    package var lineLimit: Int?
    package var truncation: Truncation
    /// Extra space between lines, in points.
    package var lineSpacing: CGFloat

    package init(alignment: Alignment = .leading, lineLimit: Int? = nil, truncation: Truncation = .tail,
                 lineSpacing: CGFloat = 0) {
        self.alignment = alignment
        self.lineLimit = lineLimit
        self.truncation = truncation
        self.lineSpacing = lineSpacing
    }
}

// MARK: Measuring and drawing

extension CGContext {
    /// Where `drawText` fills behind the runs that have a background in a box
    /// of `size`: from its top-left corner, y growing downward.
    package static func textBackgrounds(_ runs: [CGTextRun], options: CGTextOptions, size: CGSize) -> [(rect: CGRect, color: CGColor)] {
        guard runs.contains(where: { $0.backgroundColor != nil }) else { return [] }
        guard let drawing = Engine.run({ try Engine.drawing(Engine.Spec(runs, options), size: size) }) else { return [] }
        guard drawing.clip else { return drawing.backgrounds }
        return drawing.backgrounds.compactMap { rect, color in
            let shown = rect.intersection(CGRect(origin: .zero, size: size))
            return shown.isEmpty ? nil : (shown, color)
        }
    }

    /// The size text takes when laid out in a proposed size, where an
    /// infinite dimension is unconstrained: as wide as its widest line
    /// (without trailing white space; the whole width when a single line is
    /// truncated), as high as the lines shown. Lines wrap at a finite width;
    /// a finite height shows only the lines that fit whole (always at least
    /// one). Rounded up to 1/256 point, as the bridge's measurement is.
    ///
    /// `countsTrailingWhitespace` counts the white space lines end in too.
    package static func measureText(_ runs: [CGTextRun], options: CGTextOptions, proposed: CGSize,
                                    countsTrailingWhitespace: Bool = false) -> CGSize {
        Engine.run {
            let spec = Engine.Spec(runs, options)
            guard !spec.isEmpty else { return .zero }
            let available = Engine.available(proposed, slack: 0)
            var plan = try Engine.decide(spec, available)
            plan.clip = false
            let size = try Engine.measure(plan.shown ?? spec, plan, width: available.width,
                                          countsTrailingWhitespace: countsTrailingWhitespace)
            return CGSize(width: Engine.roundUp(size.width), height: Engine.roundUp(size.height))
        }
    }

    /// The distance from the top of the text's box to its first line's
    /// baseline, laid out in a proposed size as `measureText` lays it out.
    package static func textFirstBaseline(_ runs: [CGTextRun], options: CGTextOptions, proposed: CGSize) -> CGFloat {
        Engine.run {
            let spec = Engine.Spec(runs, options)
            guard !spec.isEmpty else { return 0 }
            let available = Engine.available(proposed, slack: 0)
            var plan = try Engine.decide(spec, available)
            plan.clip = false
            let laidOut = try Engine.layout(plan.shown ?? spec, plan, width: available.width, trims: plan.trim)
            return laidOut.lines.first?.baseline ?? 0
        }
    }

    /// Draws text in a box, with the context's transform, clip and alpha.
    ///
    /// `rect` is the box in user space. `flipped` says which way is down in
    /// user space: Y increasing (an AppKit flipped context, whose transform
    /// turns the space over) or Y decreasing (Core Graphics's own). Lines
    /// run from the box's top edge, its `minY` when flipped and its `maxY`
    /// otherwise, and glyphs are upright either way: the choice of edge never
    /// mirrors them. The text is laid out as a text element of the box's size
    /// shows it: wrapped at its width, with as many lines as fit its height,
    /// aligned and truncated as the options say. Clipping truncation cuts the
    /// text off at the box; otherwise ink may reach past it, as a glyph's may
    /// on a Mac.
    package func drawText(_ runs: [CGTextRun], options: CGTextOptions, in rect: CGRect, flipped: Bool) {
        let box = rect.standardized
        guard box.width.isFinite, box.height.isFinite, !box.isNull else { return }
        let spec = Engine.Spec(runs, options)
        guard !spec.isEmpty else { return }
        guard let drawing = Engine.run({ try Engine.drawing(spec, size: box.size) }) else { return }
        // From the text's own space (origin at the box's top-left corner, Y
        // down) to user space.
        let textToUser = flipped
            ? CGAffineTransform(a: 1, b: 0, c: 0, d: 1, tx: box.minX, ty: box.minY)
            : CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: box.minX, ty: box.maxY)
        drawText(drawing, transform: textToUser, size: box.size)
    }
}

// MARK: The engine

/// The layout decisions of Bridge/src/Text.cpp, made with DirectWrite.
enum Engine {
    /// Runs `body`; a failed DirectWrite call stops the app with its
    /// message, as a failed Direct2D call does in a context.
    static func run<T>(_ body: () throws -> T) -> T {
        do {
            return try body()
        } catch {
            fatalError("WinSwiftUI: CGContext could not lay text out with DirectWrite: \(error)")
        }
    }

    /// A drawing gets this much more room than its box, as a text element
    /// does, so that rounding never wraps or trims text measured to fit.
    static let slack: CGFloat = 1.0 / 64.0

    static func available(_ proposed: CGSize, slack: CGFloat) -> CGSize {
        func clean(_ value: CGFloat) -> CGFloat {
            value.isNaN ? .infinity : (value.isInfinite ? value : max(0, value) + slack)
        }
        return CGSize(width: clean(proposed.width), height: clean(proposed.height))
    }

    /// To 1/256 point, which floats hold exactly.
    static func roundUp(_ value: CGFloat) -> CGFloat {
        (value * 256 - 1e-9).rounded(.up) / 256
    }

    // MARK: Fonts

    /// A font as DirectWrite takes it.
    struct Face: Hashable {
        var family: String
        var size: CGFloat
        var weight: Int
        var isItalic: Bool
        var hasMonospacedDigits: Bool
    }

    /// What a font gives a line, in ems: the part above the baseline and the
    /// part below it.
    struct LineMetrics {
        var ascent: CGFloat
        var descent: CGFloat
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var installed: [String: Bool] = [:]
    nonisolated(unsafe) private static var lineMetricsByFont: [String: LineMetrics] = [:]

    /// Whether the system has a font family of that name.
    static func isInstalled(_ family: String) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if let known = installed[family] { return known }
        let found = try DWrite.factory().systemFontCollection().findFamily(family) != nil
        installed[family] = found
        return found
    }

    private static func firstInstalled(_ names: [String]) throws -> String {
        for name in names where try isInstalled(name) { return name }
        return "Segoe UI"
    }

    /// The family the bridge shows for a font (Text.cpp's resolve_family;
    /// a family that is not installed gives the system font, as the bridge's
    /// Swift platform does).
    static func family(of font: CGTextFont) throws -> String {
        if let family = font.family, !family.isEmpty, try isInstalled(family) { return family }
        switch font.design {
        case .monospaced: return try firstInstalled(["Cascadia Mono", "Consolas", "Courier New"])
        case .serif: return try firstInstalled(["Cambria", "Georgia", "Times New Roman"])
        case .default, .rounded:
            // Windows 11's UI face, in its optical size for the point size.
            // Windows has no rounded system face.
            return font.size >= 20 ? try firstInstalled(["Segoe UI Variable Display", "Segoe UI"])
                                   : try firstInstalled(["Segoe UI Variable Text", "Segoe UI"])
        }
    }

    static func face(_ font: CGTextFont) throws -> Face {
        Face(family: try family(of: font), size: font.size, weight: min(999, max(1, font.weight == 0 ? 400 : font.weight)),
             isItalic: font.isItalic, hasMonospacedDigits: font.hasMonospacedDigits)
    }

    /// The height a text element gives a line of the font, in ems, as
    /// measured from XAML: a font with an optical-size axis (Segoe UI
    /// Variable, Sitka) has 0.9 em above the baseline and 0.3 em below it,
    /// whatever its tables say; any other font has DirectWrite's ascent
    /// above, and its descent and line gap below.
    static func lineMetrics(_ face: Face) throws -> LineMetrics {
        let key = "\(face.family)|\(face.weight)|\(face.isItalic)"
        lock.lock()
        let known = lineMetricsByFont[key]
        lock.unlock()
        if let known { return known }
        let font = try systemFont(face)
        let metrics: LineMetrics
        if try hasOpticalSizeAxis(font.makeFace()) {
            metrics = LineMetrics(ascent: 0.9, descent: 0.3)
        } else {
            let design = font.metrics()
            let em = CGFloat(max(1, design.designUnitsPerEm))
            metrics = LineMetrics(ascent: CGFloat(design.ascent) / em,
                                  descent: (CGFloat(design.descent) + CGFloat(design.lineGap)) / em)
        }
        lock.lock()
        lineMetricsByFont[key] = metrics
        lock.unlock()
        return metrics
    }

    static func systemFont(_ face: Face) throws -> COMPointer<DWrite.Font> {
        let collection = try DWrite.factory().systemFontCollection()
        guard let index = try collection.findFamily(face.family) else {
            throw COMError(result: HResult.invalidArgument, call: "the font family \(face.family) is not installed")
        }
        return try collection.family(at: index).firstMatchingFont(weight: face.weight, italic: face.isItalic)
    }

    static func fontFace(_ face: Face) throws -> COMPointer<DWrite.FontFace> { try systemFont(face).makeFace() }

    /// Whether the font's variation axes (its `fvar` table) include optical
    /// size.
    private static func hasOpticalSizeAxis(_ face: COMPointer<DWrite.FontFace>) throws -> Bool {
        guard let fvar = try face.table("fvar"), fvar.count >= 16 else { return false }
        func u16(_ offset: Int) -> Int { Int(fvar[offset]) << 8 | Int(fvar[offset + 1]) }
        let start = u16(4), count = u16(8), size = u16(10)
        for axis in 0..<count {
            let offset = start + axis * size
            guard offset + 4 <= fvar.count else { break }
            if Array(fvar[offset..<(offset + 4)]) == Array("opsz".utf8) { return true }
        }
        return false
    }

    // MARK: What is laid out

    /// Text and options with each run's face resolved. Text is in UTF-16
    /// units, as DirectWrite's positions count.
    struct Spec {
        struct Run {
            var text: [WCHAR]
            var face: Face
            var color: CGColor
            var isUnderlined: Bool
            var isStruckThrough: Bool
            var tracking: CGFloat
            var backgroundColor: CGColor?
        }

        var runs: [Run]
        var options: CGTextOptions

        init(runs: [Run], options: CGTextOptions) {
            self.runs = runs
            self.options = options
        }

        init(_ runs: [CGTextRun], _ options: CGTextOptions) {
            var cleaned = options
            if !(cleaned.lineSpacing >= 0) || !cleaned.lineSpacing.isFinite { cleaned.lineSpacing = 0 }
            self.options = cleaned
            self.runs = runs.compactMap { run in
                guard !run.text.isEmpty, run.font.size > 0, run.font.size.isFinite else { return nil }
                return Run(text: Array(run.text.utf16), face: Engine.run { try Engine.face(run.font) }, color: run.color,
                           isUnderlined: run.isUnderlined, isStruckThrough: run.isStruckThrough,
                           tracking: run.tracking.isFinite ? run.tracking : 0,
                           backgroundColor: run.backgroundColor.flatMap { $0.alpha > 0 ? $0 : nil })
            }
        }

        var isEmpty: Bool { runs.allSatisfy { $0.text.isEmpty } }
        var text: [WCHAR] { runs.flatMap(\.text) }
    }

    /// How the text is shown in a given size (Text.cpp's TextLayout).
    struct Plan {
        /// 0 for no limit.
        var maxLines = 0
        var singleLine = false
        /// The last line shown ends in an ellipsis where the text is cut.
        var trim = true
        /// Clipping truncation: decided as tail truncation, drawn with no
        /// ellipsis, cut off at the box.
        var clip = false
        /// Head or middle truncation's text, when it replaced the text.
        var shown: Spec?
    }

    /// A line's height and baseline in points for the runs given.
    static func line(_ runs: some Sequence<Spec.Run>) throws -> (height: CGFloat, baseline: CGFloat) {
        var ascent: CGFloat = 0, descent: CGFloat = 0
        for run in runs {
            let metrics = try lineMetrics(run.face)
            ascent = max(ascent, metrics.ascent * run.face.size)
            descent = max(descent, metrics.descent * run.face.size)
        }
        return (ascent + descent, ascent)
    }

    // MARK: DirectWrite layouts

    static let locale: String = {
        var name = [WCHAR](repeating: 0, count: Int(LOCALE_NAME_MAX_LENGTH))
        let length = GetUserDefaultLocaleName(&name, Int32(name.count))
        guard length > 1 else { return "en-US" }
        return String(decoding: name.prefix(Int(length) - 1), as: UTF16.self)
    }()

    /// Text laid out with DirectWrite, and where a text element puts each of
    /// its lines.
    ///
    /// DirectWrite breaks the lines and shapes them. It stacks them at one
    /// pitch, though, where a text element makes each line as high as the
    /// fonts on it need (with line spacing, every line is as high as the
    /// text's tallest font needs, plus the spacing). So the layout's own
    /// lines are a fixed `pitch` apart with the baseline `baseline` below
    /// each one's top, and `lines` says where each line goes instead.
    struct Layout {
        struct Line {
            /// From the text's top to the line's top, and to its baseline.
            var top: CGFloat
            var baseline: CGFloat
            var height: CGFloat
            var isTrimmed: Bool
        }

        var layout: COMPointer<DWrite.TextLayout>
        /// The lines shown.
        var lines: [Line]
        var pitch: CGFloat
        var baseline: CGFloat
        /// More lines than shown.
        var isCut: Bool
        /// The width of the ellipsis of a line that is cut.
        var ellipsisWidth: CGFloat = 0
        var height: CGFloat { lines.last.map { $0.top + $0.height } ?? 0 }

        /// Whether each line is where the layout itself puts it, so it can
        /// be drawn in one go.
        var isUniform: Bool {
            lines.enumerated().allSatisfy { abs($1.baseline - (CGFloat($0) * pitch + baseline)) < 1e-6 }
        }
    }

    static func layout(_ spec: Spec, _ plan: Plan, width: CGFloat, trims: Bool) throws -> Layout {
        let factory = try DWrite.factory()
        let text = spec.text
        let first = spec.runs[0].face
        let format = try factory.makeTextFormat(family: first.family, weight: first.weight, italic: first.isItalic,
                                                size: Float(first.size), locale: locale)
        switch spec.options.alignment {
        case .leading: try format.setTextAlignment(DWrite.alignmentLeading)
        case .center: try format.setTextAlignment(DWrite.alignmentCenter)
        case .trailing: try format.setTextAlignment(DWrite.alignmentTrailing)
        }
        // XAML's Wrap breaks a word that does not fit a line by itself.
        try format.setWordWrapping(plan.singleLine ? DWrite.wrappingNone : DWrite.wrappingEmergencyBreak)
        // An unlimited width: wide enough for any line.
        let maxWidth = width.isFinite ? Float(width) : 1.0e7
        let layout = try factory.makeTextLayout(text, format: format, maxWidth: maxWidth,
                                                maxHeight: Float.greatestFiniteMagnitude)
        let starts = try setRuns(spec.runs, on: layout, length: text.count)
        var ellipsisWidth: CGFloat = 0
        if trims {
            let sign = try factory.makeEllipsisTrimmingSign(format)
            ellipsisWidth = CGFloat(try sign.width())
            try layout.setTrimming(DWrite.Trimming(granularity: DWrite.trimmingCharacter, delimiter: 0, delimiterCount: 0),
                                   sign: sign)
        }

        // Where a text element puts each line. With line spacing every line
        // is the text's natural line (its tallest font's) plus the spacing,
        // the spacing between lines only; without, each line is as high as
        // its own fonts need.
        let natural = try line(spec.runs)
        let spacing = spec.options.lineSpacing
        var pitch = natural.height + spacing
        var baseline = natural.baseline
        try layout.setLineSpacing(DWrite.lineSpacingUniform, height: Float(pitch), baseline: Float(baseline))
        let metrics = try layout.lineMetrics()
        let count = plan.maxLines > 0 ? min(plan.maxLines, metrics.count) : metrics.count
        var lines: [Layout.Line] = []
        var top: CGFloat = 0, start = 0
        for index in 0..<count {
            let length = Int(metrics[index].length)
            var height = natural.height, ascent = natural.baseline
            if !(spacing > 0) {
                // The runs on the line; an empty last line has the last run's.
                let end = max(start + length, start + 1)
                let onLine = spec.runs.indices.filter { run in
                    let runStart = starts[run], runEnd = starts[run] + spec.runs[run].text.count
                    return runStart < end && runEnd > min(start, text.count - 1)
                }
                if !onLine.isEmpty { (height, ascent) = try line(onLine.map { spec.runs[$0] }) }
            }
            lines.append(Layout.Line(top: top, baseline: top + ascent, height: height,
                                     isTrimmed: metrics[index].isTrimmed != 0))
            top += height + spacing
            start += length
        }
        var laidOut = Layout(layout: layout, lines: lines, pitch: pitch, baseline: baseline,
                             isCut: count < metrics.count, ellipsisWidth: ellipsisWidth)
        if !laidOut.isUniform {
            // Lines of different heights are drawn one at a time, each clipped
            // to its own band of the layout: spread the layout's lines apart so
            // that no line's ink reaches into a neighbour's band.
            pitch = 2 * natural.height
            baseline = natural.baseline + natural.height / 2
            try layout.setLineSpacing(DWrite.lineSpacingUniform, height: Float(pitch), baseline: Float(baseline))
            laidOut.pitch = pitch
            laidOut.baseline = baseline
        }
        if laidOut.isCut {
            // The lines past the limit go, and the last line shown is trimmed.
            try layout.setMaxHeight(Float(CGFloat(count) * pitch + 0.01))
            let trimmed = try layout.lineMetrics()
            for index in laidOut.lines.indices where index < trimmed.count {
                laidOut.lines[index].isTrimmed = trimmed[index].isTrimmed != 0
            }
        }
        return laidOut
    }

    /// Gives each run's stretch of a layout of `length` UTF-16 units its
    /// font, decorations, tracking and figures; returns where each run
    /// starts.
    @discardableResult
    static func setRuns(_ runs: [Spec.Run], on layout: COMPointer<DWrite.TextLayout>, length total: Int) throws -> [Int] {
        let factory = try DWrite.factory()
        var starts: [Int] = []
        var position = 0
        for run in runs {
            let length = run.text.count
            starts.append(position)
            defer { position += length }
            guard length > 0 else { continue }
            let face = run.face
            try layout.setFontFamily(face.family, start: position, length: length)
            try layout.setFontSize(Float(face.size), start: position, length: length)
            try layout.setFontWeight(face.weight, start: position, length: length)
            try layout.setFontStyle(italic: face.isItalic, start: position, length: length)
            if run.isUnderlined { try layout.setUnderline(start: position, length: length) }
            if run.isStruckThrough { try layout.setStrikethrough(start: position, length: length) }
            // XAML spaces characters in whole thousandths of an em, and puts
            // no space after the text's last character.
            let spacing = (run.tracking / face.size * 1000).rounded() / 1000 * face.size
            let spaced = position + length == total ? length - 1 : length
            if spacing != 0, spaced > 0 {
                try layout.setCharacterSpacing(trailing: Float(spacing), start: position, length: spaced)
            }
            if face.hasMonospacedDigits {
                let typography = try factory.makeTypography()
                try typography.addFeature(DWrite.featureTabularFigures)
                try layout.setTypography(typography, start: position, length: length)
            }
        }
        return starts
    }

    /// The size of the text laid out as `plan` says at `width`.
    static func measure(_ spec: Spec, _ plan: Plan, width: CGFloat, countsTrailingWhitespace: Bool = false) throws -> CGSize {
        let laidOut = try layout(spec, plan, width: width, trims: plan.trim && !plan.clip)
        var widest: CGFloat
        if laidOut.isCut {
            widest = try lineWidths(laidOut, countsTrailingWhitespace: countsTrailingWhitespace).max() ?? 0
        } else {
            let metrics = try laidOut.layout.metrics()
            widest = CGFloat(countsTrailingWhitespace ? metrics.widthIncludingTrailingWhitespace : metrics.width)
        }
        if width.isFinite {
            // A single line cut short takes the whole width.
            if plan.singleLine, plan.trim, laidOut.lines.contains(where: \.isTrimmed) { widest = width }
            widest = min(widest, width)
        }
        return CGSize(width: widest, height: laidOut.height)
    }

    /// The width of each line shown, without its trailing white space unless
    /// that counts.
    static func lineWidths(_ laidOut: Layout, countsTrailingWhitespace: Bool = false) throws -> [CGFloat] {
        var widths: [CGFloat] = []
        var position = 0
        for line in try laidOut.layout.lineMetrics().prefix(laidOut.lines.count) {
            let unseen = countsTrailingWhitespace ? line.newlineLength : line.trailingWhitespaceLength
            let visible = Int(line.length) - min(Int(line.length), Int(unseen))
            var width: CGFloat = 0
            if visible > 0 {
                let ranges = try laidOut.layout.hitTest(start: position, length: visible)
                let left = ranges.map { CGFloat($0.left) }.min() ?? 0
                let right = ranges.map { CGFloat($0.left + $0.width) }.max() ?? 0
                width = max(0, right - left)
            }
            widths.append(width)
            position += Int(line.length)
        }
        return widths
    }

    /// Whether the whole text fits the size with the plan's line limit.
    static func fits(_ spec: Spec, _ plan: Plan, _ available: CGSize) throws -> Bool {
        var plan = plan
        plan.trim = false
        if plan.singleLine {
            return try measure(spec, plan, width: .infinity).width <= available.width + 1e-6
        }
        let limit = plan.maxLines
        plan.maxLines = 0
        let all = try measure(spec, plan, width: available.width)
        var allowed = available.height
        if limit > 0 {
            plan.maxLines = limit
            allowed = min(allowed, try measure(spec, plan, width: available.width).height)
        }
        return all.height <= allowed + 1e-6
    }

    /// Head or middle truncation of a single line: the longest version of
    /// the text with an ellipsis in place of what does not fit.
    static func truncate(_ spec: Spec, _ plan: Plan, width: CGFloat, head: Bool) throws -> Spec {
        // Pieces of the text: one character, or a surrogate pair.
        var pieces: [(text: [WCHAR], run: Int)] = []
        for (index, run) in spec.runs.enumerated() {
            var i = 0
            while i < run.text.count {
                let length = UTF16.isLeadSurrogate(run.text[i]) && i + 1 < run.text.count ? 2 : 1
                pieces.append((Array(run.text[i..<(i + length)]), index))
                i += length
            }
        }
        let total = pieces.count
        guard total > 0 else { return spec }
        func build(_ keep: Int) -> Spec {
            var result = Spec(runs: [], options: spec.options)
            var lastRun = -1
            func add(_ text: [WCHAR], _ run: Int) {
                if run == lastRun {
                    result.runs[result.runs.count - 1].text += text
                    return
                }
                var piece = spec.runs[run]
                piece.text = text
                result.runs.append(piece)
                lastRun = run
            }
            let headCount = head ? 0 : (keep + 1) / 2
            let tailCount = head ? keep : keep / 2
            for i in 0..<headCount { add(pieces[i].text, pieces[i].run) }
            // The ellipsis takes the attributes of the text beside it, but
            // the background of the text it stands for.
            let ellipsisRun = headCount > 0 ? pieces[headCount - 1].run
                : (tailCount > 0 ? pieces[total - tailCount].run : pieces[0].run)
            let behind = spec.runs[pieces[head ? total - tailCount - 1 : headCount].run].backgroundColor
            if behind != spec.runs[ellipsisRun].backgroundColor {
                lastRun = -1
                add([0x2026], ellipsisRun)
                result.runs[result.runs.count - 1].backgroundColor = behind
                lastRun = -1
            } else {
                add([0x2026], ellipsisRun)
            }
            for i in (total - tailCount)..<total { add(pieces[i].text, pieces[i].run) }
            return result
        }
        var trial = plan
        trial.trim = false
        trial.shown = nil
        var low = 0, high = total - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if try measure(build(middle), trial, width: .infinity).width <= width + 1e-6 {
                low = middle
            } else {
                high = middle - 1
            }
        }
        return build(low)
    }

    /// How the text is shown in `available` (Text.cpp's decide_layout,
    /// without shrinking, which string drawing never asks for).
    static func decide(_ spec: Spec, _ available: CGSize) throws -> Plan {
        var plan = Plan()
        let limit = max(0, spec.options.lineLimit ?? 0)
        plan.singleLine = limit == 1
        plan.maxLines = limit
        guard !spec.isEmpty else { return plan }

        // A finite height limits the lines shown, as AppKit leaves out text
        // that does not fit its box.
        if !plan.singleLine, available.height.isFinite {
            var all = plan
            all.trim = false
            all.maxLines = 0
            let full = try measure(spec, all, width: available.width).height
            if full > available.height + 1e-6 {
                var one = all
                one.maxLines = 1
                let single = max(1, try measure(spec, one, width: available.width).height)
                var low = 1, high = max(1, Int((full / single).rounded(.up)))
                if limit > 0 { high = min(high, limit) }
                while low < high {
                    let middle = (low + high + 1) / 2
                    var trial = all
                    trial.maxLines = middle
                    if try measure(spec, trial, width: available.width).height <= available.height + 1e-6 {
                        low = middle
                    } else {
                        high = middle - 1
                    }
                }
                plan.maxLines = low
                if low == 1 { plan.singleLine = true }
            }
        }

        let mode = spec.options.truncation
        plan.clip = mode == .clip
        if plan.singleLine, mode == .head || mode == .middle, available.width.isFinite {
            var natural = plan
            natural.trim = false
            if try measure(spec, natural, width: .infinity).width > available.width + 1e-6 {
                plan.shown = try truncate(spec, plan, width: available.width, head: mode == .head)
            }
        }
        return plan
    }

    // MARK: Drawing

    /// Text laid out for a box, ready to draw at the box's top-left corner.
    struct Drawing {
        var layout: Layout
        var spans: [(start: Int, length: Int, color: CGColor)]
        /// Filled behind the text, from the box's top-left corner.
        var backgrounds: [(rect: CGRect, color: CGColor)]
        var clip: Bool
    }

    /// The text laid out as a text element with a frame of `size` shows it
    /// (Canvas.cpp's text_layout); nil when there is nothing to show.
    static func drawing(_ spec: Spec, size: CGSize) throws -> Drawing? {
        let available = Engine.available(size, slack: slack)
        let plan = try decide(spec, available)
        let shown = plan.shown ?? spec
        guard !shown.isEmpty else { return nil }
        let laidOut = try layout(shown, plan, width: available.width, trims: plan.trim && !plan.clip)
        var spans: [(start: Int, length: Int, color: CGColor)] = []
        var position = 0
        for run in shown.runs {
            if !run.text.isEmpty { spans.append((position, run.text.count, run.color)) }
            position += run.text.count
        }
        return Drawing(layout: laidOut, spans: spans, backgrounds: try backgrounds(shown.runs, laidOut), clip: plan.clip)
    }

    /// What is filled behind the runs that have a background, as the bridge
    /// fills it (version 14's T1 to T3, Bridge/INTERFACE-RULINGS.md): on each
    /// line a run is on, as wide as the run is there and as high as the line,
    /// without the line spacing and without the white space the line ends in.
    /// The ellipsis of a line that is cut has the background of the text it
    /// stands for, the first character cut: an app's test requires that of a
    /// line cut just after a run with a background, and for a cut inside one
    /// nothing was compared with a Mac. What touches in one colour is one
    /// rectangle, without a seam.
    private static func backgrounds(_ runs: [Spec.Run], _ laidOut: Layout) throws -> [(rect: CGRect, color: CGColor)] {
        guard runs.contains(where: { $0.backgroundColor != nil }) else { return [] }
        let layout = laidOut.layout
        var result: [(rect: CGRect, color: CGColor)] = []
        var start = 0
        for (line, metrics) in zip(laidOut.lines, try layout.lineMetrics()) {
            var pieces: [(left: CGFloat, right: CGFloat, color: CGColor)] = []
            // What of the line is shown.
            var end = start + Int(metrics.length) - Int(min(metrics.length, metrics.trailingWhitespaceLength))
            if metrics.isTrimmed != 0, end > start, try layout.isTrimmed(at: end - 1) {
                var low = start, high = end - 1
                while low < high {
                    let middle = low + (high - low) / 2
                    if try layout.isTrimmed(at: middle) { high = middle } else { low = middle + 1 }
                }
                end = low
                var cut = 0, reached = runs[0].text.count
                while cut + 1 < runs.count, reached <= end {
                    cut += 1
                    reached += runs[cut].text.count
                }
                if let color = runs[cut].backgroundColor {
                    let left = CGFloat(try layout.caret(at: max(start, end - 1), trailing: end > start).x)
                    pieces.append((left, left + laidOut.ellipsisWidth, color))
                }
            }
            var runStart = 0
            for run in runs {
                let shown = max(runStart, start)..<max(runStart, start, min(runStart + run.text.count, end))
                runStart += run.text.count
                guard let color = run.backgroundColor, !shown.isEmpty else { continue }
                for stretch in try layout.hitTest(start: shown.lowerBound, length: shown.count) {
                    pieces.append((CGFloat(stretch.left), CGFloat(stretch.left + stretch.width), color))
                }
            }
            pieces.sort { $0.left < $1.left }
            let first = result.count
            for piece in pieces where piece.right > piece.left {
                if result.count > first, let last = result.last, last.color == piece.color, abs(last.rect.maxX - piece.left) < 0.02 {
                    result[result.count - 1].rect.size.width = piece.right - last.rect.minX
                } else {
                    result.append((CGRect(x: piece.left, y: line.top, width: piece.right - piece.left, height: line.height), piece.color))
                }
            }
            start += Int(metrics.length)
        }
        return result
    }
}

extension CGContext {
    /// Draws laid-out text whose space (origin at the box's top-left, Y
    /// down) `transform` maps to user space.
    fileprivate func drawText(_ drawing: Engine.Drawing, transform: CGAffineTransform, size: CGSize) {
        let laidOut = drawing.layout
        // Where ink can be, in the text's space: the box and the lines shown,
        // with a line's height around them for glyphs that reach past their
        // boxes.
        let reach = laidOut.pitch
        let extent = CGRect(x: 0, y: 0, width: size.width, height: max(size.height, laidOut.height))
            .insetBy(dx: -reach, dy: -reach)
        let toDevice = transform.concatenating(ctm)
        let colors = drawing.spans.map { surfaceColor($0.color) }
        let backgrounds = drawing.backgrounds.map { ($0.rect, surfaceColor($0.color)) }
        let antialias = drawsAntialiased
        render(bounds: extent.applying(toDevice)) { target in
            target.setTransform(self.surfaceTransform(toDevice))
            target.setTextAntialiasMode(antialias ? D2D.textAntialiasGrayscale : D2D.textAntialiasAliased)
            var brushes: [COMPointer<D2D.SolidColorBrush>] = []
            for (span, color) in zip(drawing.spans, colors) {
                let brush = try target.makeBrush(color)
                brushes.append(brush)
                try laidOut.layout.setDrawingEffect(brush.raw, start: span.start, length: span.length)
            }
            defer {
                for span in drawing.spans { try? laidOut.layout.setDrawingEffect(nil, start: span.start, length: span.length) }
            }
            guard let first = brushes.first else { return }
            // Clipping truncation cuts the text off at the box, whatever the
            // transform.
            let clip = drawing.clip ? try Engine.pushClip(CGRect(origin: .zero, size: size), on: target,
                                                          antialias: antialias) : nil
            defer { if let clip { withExtendedLifetime(clip) { target.popLayer() } } }
            for (rect, color) in backgrounds {
                target.fill(D2D.RectF(left: Float(rect.minX), top: Float(rect.minY), right: Float(rect.maxX),
                                      bottom: Float(rect.maxY)), brush: try target.makeBrush(color))
            }
            if laidOut.isUniform {
                target.draw(laidOut.layout, at: D2D1_POINT_2F(x: 0, y: 0), brush: first,
                            options: D2D.drawTextEnableColorFont)
                return
            }
            // Each line where a text element puts it, clipped to the band the
            // layout gives it.
            for (index, line) in laidOut.lines.enumerated() {
                let bandTop = CGFloat(index) * laidOut.pitch
                let offset = line.baseline - (bandTop + laidOut.baseline)
                let band = try Engine.pushClip(CGRect(x: -1.0e6, y: bandTop + offset, width: 2.0e6,
                                                      height: laidOut.pitch), on: target, antialias: false)
                target.draw(laidOut.layout, at: D2D1_POINT_2F(x: 0, y: Float(offset)), brush: first,
                            options: D2D.drawTextEnableColorFont)
                withExtendedLifetime(band) { target.popLayer() }
            }
            withExtendedLifetime(brushes) {}
        }
    }
}

extension Engine {
    /// Pushes a layer that shows only what is drawn inside `rect`, in the
    /// target's current transform. Keep what it returns until the layer is
    /// popped with `popLayer`.
    static func pushClip(_ rect: CGRect, on target: COMPointer<D2D.RenderTarget>, antialias: Bool) throws
        -> (COMPointer<D2D.PathGeometry>, COMPointer<D2D.Layer>) {
        let geometry = try D2D.factory().makePathGeometry()
        let sink = try geometry.open()
        sink.beginFigure(at: D2D1_POINT_2F(x: Float(rect.minX), y: Float(rect.minY)))
        sink.addLine(to: D2D1_POINT_2F(x: Float(rect.maxX), y: Float(rect.minY)))
        sink.addLine(to: D2D1_POINT_2F(x: Float(rect.maxX), y: Float(rect.maxY)))
        sink.addLine(to: D2D1_POINT_2F(x: Float(rect.minX), y: Float(rect.maxY)))
        sink.endFigure(closed: true)
        try sink.close()
        let layer = try target.makeLayer()
        target.pushLayer(D2D.LayerParameters(
            contentBounds: D2D.infiniteRect, geometricMask: geometry.raw,
            maskAntialiasMode: antialias ? D2D.antialiasPerPrimitive : D2D.antialiasAliased,
            maskTransform: D2D.identity, opacity: 1, opacityBrush: nil, layerOptions: 0), layer)
        return (geometry, layer)
    }
}
