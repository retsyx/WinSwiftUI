import Foundation

/// The headless platform's text layout. It is arithmetic, so that a test can
/// work out expected sizes by hand:
///
/// - A character (a Swift `Character`) is `characterWidthFactor × font size`
///   wide, plus its run's tracking. A newline has no width and ends its line.
/// - A line is `lineHeightFactor × the largest font size on it` high. An empty
///   line takes the size of the newline that ends the line before it (or, for
///   the first line, of the first run).
/// - When the proposed width is finite and smaller than the widest line, each
///   line wraps at whole characters: a line takes characters while they fit,
///   and always at least one.
/// - A line limit above zero keeps that many lines; zero or nil keeps all.
/// - The size is the widest kept line by the sum of the kept lines' heights,
///   plus `lineSpacing` between lines. The proposed height, alignment,
///   truncation and minimum scale factor do not change it.
/// - No runs at all measure as zero. Runs with no characters measure as one
///   empty line.
struct HeadlessTextLayout {
    struct Line: Equatable {
        var width: Double
        var height: Double
        var characterCount: Int
    }

    var characterWidthFactor: Double
    var lineHeightFactor: Double

    /// Allows for rounding in sums of character widths.
    private static let tolerance = 1e-9

    func lines(_ runs: [TextRun], options: TextLayoutOptions, width proposedWidth: Double) -> [Line] {
        guard !runs.isEmpty else { return [] }

        struct Glyph {
            var width: Double
            var fontSize: Double
        }
        var hardLines: [[Glyph]] = [[]]
        var emptyLineSizes: [Double] = [runs[0].font.size]
        for run in runs {
            let size = run.font.size
            for character in run.text {
                if character.isNewline {
                    hardLines[hardLines.count - 1].append(Glyph(width: 0, fontSize: size))
                    hardLines.append([])
                    emptyLineSizes.append(size)
                } else {
                    hardLines[hardLines.count - 1].append(
                        Glyph(width: characterWidthFactor * size + run.tracking, fontSize: size))
                }
            }
        }

        let unwrappedWidth = hardLines.map { $0.reduce(0) { $0 + $1.width } }.max() ?? 0
        let wrapWidth: Double? = proposedWidth.isFinite && proposedWidth < unwrappedWidth - Self.tolerance
            ? proposedWidth : nil

        var lines: [Line] = []
        for (index, glyphs) in hardLines.enumerated() {
            if glyphs.isEmpty {
                lines.append(Line(width: 0, height: lineHeightFactor * emptyLineSizes[index], characterCount: 0))
                continue
            }
            var line = Line(width: 0, height: 0, characterCount: 0)
            var largest = 0.0
            for glyph in glyphs {
                if let wrapWidth, line.characterCount > 0, glyph.width > 0,
                   line.width + glyph.width > wrapWidth + Self.tolerance {
                    line.height = lineHeightFactor * largest
                    lines.append(line)
                    line = Line(width: 0, height: 0, characterCount: 0)
                    largest = 0
                }
                line.width += glyph.width
                line.characterCount += 1
                largest = max(largest, glyph.fontSize)
            }
            line.height = lineHeightFactor * largest
            lines.append(line)
        }

        if let limit = options.lineLimit, limit > 0, lines.count > limit {
            lines = Array(lines.prefix(limit))
        }
        return lines
    }

    func size(_ runs: [TextRun], options: TextLayoutOptions, proposed: CGSize) -> CGSize {
        let lines = lines(runs, options: options, width: Double(proposed.width))
        guard !lines.isEmpty else { return .zero }
        let width = lines.map(\.width).max() ?? 0
        let height = lines.reduce(0) { $0 + $1.height } + options.lineSpacing * Double(lines.count - 1)
        return CGSize(width: width, height: height)
    }

    /// From the top of the laid-out text down to the first and last lines'
    /// baselines: each line's baseline is 3/4 of its height below its top
    /// (its largest font's ascent), and lines are stacked with `lineSpacing`
    /// between them. No lines give (0, 0).
    func baselines(_ runs: [TextRun], options: TextLayoutOptions, proposed: CGSize) -> (first: Double, last: Double) {
        let lines = lines(runs, options: options, width: Double(proposed.width))
        guard let firstLine = lines.first, let lastLine = lines.last else { return (0, 0) }
        let lastTop = lines.dropLast().reduce(0) { $0 + $1.height } + options.lineSpacing * Double(lines.count - 1)
        return (firstLine.height * 0.75, lastTop + lastLine.height * 0.75)
    }

    /// The rectangle of the line holding the character at the UTF-16 offset
    /// `index`. Lines are laid out as `size` lays them out; the text is as
    /// wide as a finite proposed width, or else its widest line, and a line
    /// narrower than that sits at its start, centre or end by the alignment.
    /// A character is on the line whose characters include it (a line
    /// break, on the line it ends); an offset inside a character counts as
    /// that character; the end of the text is on the last line; an offset in
    /// a line the limit dropped is on the last line kept. No runs give zero.
    func lineRect(_ runs: [TextRun], options: TextLayoutOptions, proposed: CGSize, index: Int) -> CGRect {
        let lines = lines(runs, options: options, width: Double(proposed.width))
        guard !lines.isEmpty else { return .zero }
        // The character the offset falls in, counted in Characters as the
        // lines count them: those that end at or before the offset come first.
        var character = 0
        var offset = 0
        counting: for run in runs {
            for c in run.text {
                offset += c.utf16.count
                if offset > index { break counting }
                character += 1
            }
        }
        let line = Self.line(holding: character, in: lines)
        let width = lines.map(\.width).max() ?? 0
        let container = proposed.width.isFinite ? Double(proposed.width) : width
        let top = lines.prefix(line).reduce(0) { $0 + $1.height } + options.lineSpacing * Double(line)
        let lineWidth = lines[line].width
        let x: Double
        switch options.alignment {
        case .leading: x = 0
        case .center: x = (container - lineWidth) / 2
        case .trailing: x = container - lineWidth
        }
        return CGRect(x: x, y: top, width: lineWidth, height: lines[line].height)
    }

    /// The index of the line holding the character with that index, or the
    /// last line for one past them all.
    static func line(holding character: Int, in lines: [Line]) -> Int {
        var start = 0
        for (i, line) in lines.enumerated() {
            if character < start + line.characterCount { return i }
            start += line.characterCount
        }
        return lines.count - 1
    }

    /// Metrics as fractions of the line height (`lineHeightFactor × size`):
    /// ascent 3/4, descent 1/4, no leading, cap height 1/2, x-height 3/8.
    func metrics(for font: FontDescription) -> FontMetrics {
        let line = lineHeightFactor * font.size
        return FontMetrics(ascent: line * 0.75, descent: line * 0.25, leading: 0, capHeight: line * 0.5,
                           xHeight: line * 0.375, lineHeight: line)
    }
}
