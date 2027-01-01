// WSUCoreText: stands in for Apple's Core Text.
//
// Lines of text: made from an attributed string, measured, truncated and
// drawn into a Core Graphics context. They are laid out and drawn by Core
// Graphics's text engine (WSUCoreGraphics's Text.swift), DirectWrite's, which
// agrees with what AppKit draws and the platform's text elements show.
//
// An attributed string's font is read from its font attribute, AppKit's
// `NSFont` (`kCTFontAttributeName` is `NSAttributedString.Key.font`), and its
// colour from `kCTForegroundColorAttributeName`, a `CGColor`. Other
// attributes do not change what is drawn. With no font a line is in the
// system's font at 12 points, where Apple's is Helvetica at 12; with no
// colour it is black, as Apple's is.

@_exported import Foundation
@_exported import WSUCoreFoundation
@_exported import WSUCoreGraphics
import ShimSupport

// MARK: Attributes

/// The font of a run of text: `NSAttributedString.Key.font`.
public let kCTFontAttributeName: CFString = "NSFont"
/// The colour of a run of text: a `CGColor`.
public let kCTForegroundColorAttributeName: CFString = "CTForegroundColor"

// MARK: Lines

/// A line of text: an attributed string laid out as one line, never wrapped.
public final class CTLine {
    let runs: [CGTextRun]
    static let options = CGTextOptions(lineLimit: 1)

    init(runs: [CGTextRun]) { self.runs = runs }

    /// The line's width, and from its baseline how far it reaches up and down.
    lazy var metrics: (width: CGFloat, ascent: CGFloat, descent: CGFloat) = {
        let proposed = CGSize(width: CGFloat.infinity, height: .infinity)
        let size = CGContext.measureText(runs, options: CTLine.options, proposed: proposed)
        let baseline = CGContext.textFirstBaseline(runs, options: CTLine.options, proposed: proposed)
        return (size.width, baseline, size.height - baseline)
    }()
}

/// Makes a line of an attributed string.
public func CTLineCreateWithAttributedString(_ attrString: CFAttributedString) -> CTLine {
    var runs: [CGTextRun] = []
    let text = attrString.string as NSString
    attrString.enumerateAttributes(in: NSRange(location: 0, length: attrString.length), options: []) { attributes, range, _ in
        let font = (attributes[NSAttributedString.Key(kCTFontAttributeName as String)] as? CGTextFontSource)?.cgTextFont
            ?? CGTextFont(size: 12)
        let color = attributes[NSAttributedString.Key(kCTForegroundColorAttributeName as String)] as? CGColor
            ?? CGColor(gray: 0, alpha: 1)
        runs.append(CGTextRun(text.substring(with: range), font: font, color: color))
    }
    return CTLine(runs: runs)
}

/// Where a line that is too long loses its text.
public enum CTLineTruncationType: UInt32, Sendable {
    case start = 0
    case end = 1
    case middle = 2
}

/// Makes a line that fits `width`: the line itself when it fits, otherwise
/// the line with as little of its text as need be taken away where
/// `truncationType` says, whole characters of it, and the token put in its
/// place. With no token the text is only taken away. Nil when the token is
/// wider than `width`.
public func CTLineCreateTruncatedLine(
    _ line: CTLine, _ width: Double, _ truncationType: CTLineTruncationType, _ truncationToken: CTLine?
) -> CTLine? {
    let limit = CGFloat(width)
    if line.metrics.width <= limit { return line }
    if let truncationToken, truncationToken.metrics.width > limit { return nil }
    let characters = line.runs.enumerated().flatMap { index, run in run.text.map { (character: $0, run: index) } }
    func runs(_ characters: some Sequence<(character: Character, run: Int)>) -> [CGTextRun] {
        var runs: [CGTextRun] = [], last: Int?
        for (character, index) in characters {
            if last != index {
                runs.append(line.runs[index])
                runs[runs.count - 1].text = ""
                last = index
            }
            runs[runs.count - 1].text.append(character)
        }
        return runs
    }
    /// The line with so many of its characters left.
    func truncated(keeping count: Int) -> CTLine {
        let head: Int
        switch truncationType {
        case .start: head = 0
        case .end: head = count
        case .middle: head = (count + 1) / 2
        }
        return CTLine(runs: runs(characters.prefix(head)) + (truncationToken?.runs ?? []) + runs(characters.suffix(count - head)))
    }
    var low = 0, high = max(0, characters.count - 1)
    while low < high {
        let middle = (low + high + 1) / 2
        if truncated(keeping: middle).metrics.width <= limit { low = middle } else { high = middle - 1 }
    }
    return truncated(keeping: low)
}

/// What `CTLineGetBoundsWithOptions` measures.
public struct CTLineBoundsOptions: OptionSet, Sendable {
    public let rawValue: CFOptionFlags
    public init(rawValue: CFOptionFlags) { self.rawValue = rawValue }

    public static let excludeTypographicLeading = CTLineBoundsOptions(rawValue: 1 << 0)
    public static let excludeTypographicShifts = CTLineBoundsOptions(rawValue: 1 << 1)
    public static let useHangingPunctuation = CTLineBoundsOptions(rawValue: 1 << 2)
    public static let useGlyphPathBounds = CTLineBoundsOptions(rawValue: 1 << 3)
    public static let useOpticalBounds = CTLineBoundsOptions(rawValue: 1 << 4)
    public static let includeLanguageExtents = CTLineBoundsOptions(rawValue: 1 << 5)
}

/// The line's bounds, with its origin on the baseline where it starts: as
/// wide as the line, and from its descent below the baseline to its ascent
/// above, as the platform's text lays the line out. Every option gives these
/// typographic bounds; none narrows them to the glyphs' ink.
public func CTLineGetBoundsWithOptions(_ line: CTLine, _ options: CTLineBoundsOptions) -> CGRect {
    let metrics = line.metrics
    return CGRect(x: 0, y: -metrics.descent, width: metrics.width, height: metrics.ascent + metrics.descent)
}

/// The line's width, and through the pointers that are not nil how far it
/// reaches above its baseline and below, as `CTLineGetBoundsWithOptions`
/// measures it. The descent is the platform's, which takes in the font's
/// line gap, so the leading is zero.
public func CTLineGetTypographicBounds(
    _ line: CTLine, _ ascent: UnsafeMutablePointer<CGFloat>?, _ descent: UnsafeMutablePointer<CGFloat>?,
    _ leading: UnsafeMutablePointer<CGFloat>?
) -> Double {
    let metrics = line.metrics
    ascent?.pointee = metrics.ascent
    descent?.pointee = metrics.descent
    leading?.pointee = 0
    return Double(metrics.width)
}

/// Draws the line in the context, its baseline starting at the text position,
/// through the text matrix and the context's transform, clip and alpha.
public func CTLineDraw(_ line: CTLine, _ context: CGContext) {
    let bounds = CTLineGetBoundsWithOptions(line, [])
    guard bounds.width > 0, bounds.height > 0 else { return }
    context.saveGState()
    defer { context.restoreGState() }
    context.concatenate(context.textMatrix)
    context.drawText(line.runs, options: CTLine.options, in: bounds, flipped: false)
}
