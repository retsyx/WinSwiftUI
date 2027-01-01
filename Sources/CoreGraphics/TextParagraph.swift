// One paragraph of text laid out line by line, for AppKit's text system.
//
// Package API beside Text.swift's, which measures and draws whole texts:
// here a paragraph's lines are laid out with the same DirectWrite breaking
// and the same line heights (`Engine.lineMetrics`), and are kept, so that
// AppKit's layout manager can place them, find where each character is and
// which character is at a point. Lines are as high as the fonts on them
// need, the line spacing between them, as a text element stacks its lines.
//
// What a text element does not do is done here: a first line that starts
// and ends somewhere other than the lines after it (AppKit's first-line head
// indent), and tab stops. The first line is broken at its own width and the
// rest of the paragraph laid out again at theirs. A tab is laid out as a
// space whose advance is then stretched to reach its tab stop: the stop
// after where the tab starts, aligned as the stop says on the text that
// follows the tab on its line; a line broken differently after the
// stretching is stretched again.
//
// A paragraph with right-to-left text in it, or that runs from right to left
// itself, is laid out by its direction (TextDirection.swift). In one that runs
// from right to left, everything is from the other side: the lines start at
// its right edge, and its starts, end and tab stops are measured from there.

import WinSDK
import ShimSupport

/// A tab stop as paragraph layout takes it.
package struct CGTextTab: Equatable, Sendable {
    package enum Alignment: Sendable { case left, right, center }

    /// From the edge of the paragraph's space its lines start at.
    package var location: CGFloat
    /// How the text after the tab sits on the stop: starting at it, ending
    /// at it, or centred on it (its left, right and middle in a paragraph
    /// that runs from left to right).
    package var alignment: Alignment

    package init(location: CGFloat, alignment: Alignment) {
        self.location = location
        self.alignment = alignment
    }
}

/// Where a paragraph's lines go and how they are spaced.
package struct CGTextParagraphOptions: Equatable, Sendable {
    package enum Alignment: Sendable {
        /// Where the paragraph's lines start: left, or right in one that
        /// runs from right to left.
        case natural
        case left, center, right
    }

    /// Which way the paragraph runs.
    package enum Direction: Sendable {
        /// As its first strong letter does.
        case natural
        case leftToRight, rightToLeft
    }

    package var alignment: Alignment
    package var direction: Direction
    /// The width of the paragraph's space, which places a paragraph that
    /// runs from right to left: its lines start from the right edge.
    /// Infinite for a space with none, where such lines have the places of
    /// left-to-right ones.
    package var width: CGFloat
    /// Extra space between lines, in points.
    package var lineSpacing: CGFloat
    /// Where the first line starts and where the lines after it start, from
    /// the left edge of the paragraph's space (from its right edge in a
    /// paragraph that runs from right to left, and so on for the rest).
    package var firstLineStart: CGFloat
    package var lineStart: CGFloat
    /// Where every line ends: lines wrap there. Infinite for no wrapping.
    package var lineEnd: CGFloat
    /// In order of location.
    package var tabStops: [CGTextTab]
    /// The distance between the tab stops after the last of `tabStops`;
    /// zero for none, when a tab past them is as wide as a space.
    package var defaultTabInterval: CGFloat

    package init(alignment: Alignment = .natural, direction: Direction = .natural, width: CGFloat = .infinity,
                 lineSpacing: CGFloat = 0, firstLineStart: CGFloat = 0, lineStart: CGFloat = 0,
                 lineEnd: CGFloat = .infinity, tabStops: [CGTextTab] = [], defaultTabInterval: CGFloat = 0) {
        self.alignment = alignment
        self.direction = direction
        self.width = width
        self.lineSpacing = lineSpacing
        self.firstLineStart = firstLineStart
        self.lineStart = lineStart
        self.lineEnd = lineEnd
        self.tabStops = tabStops
        self.defaultTabInterval = defaultTabInterval
    }
}

/// A paragraph laid out into lines.
///
/// Positions are UTF-16 offsets into the paragraph's text, which is the
/// runs' text joined. A line break that ends the text (a line feed, a
/// carriage return, both, or a paragraph separator) is not laid out: it
/// belongs to the last line. Horizontal positions are from the left edge of
/// the paragraph's space; vertical ones from the top of its first line.
package final class CGTextParagraph {
    package struct Line: Equatable {
        /// The line's characters, with its trailing white space and line break.
        package var range: Range<Int>
        package var trailingWhitespaceLength: Int
        /// The line break at its end, in UTF-16 units: none, a line or
        /// paragraph separator, or a carriage return and line feed.
        package var newlineLength: Int
        /// Where its trailing white space starts, or its line break.
        package var visibleEnd: Int
        /// The left edge of the line's text, with its alignment.
        package var x: CGFloat
        /// The width of its text without its trailing white space.
        package var width: CGFloat
        package var top: CGFloat
        package var baseline: CGFloat
        /// Without the line spacing after it.
        package var height: CGFloat
        package var ascent: CGFloat { baseline - top }
        package var descent: CGFloat { top + height - baseline }
    }

    package let lines: [Line]
    /// The UTF-16 length of the paragraph's text.
    package let length: Int

    /// A DirectWrite layout of some of the paragraph's lines.
    fileprivate struct Piece {
        var layout: COMPointer<DWrite.TextLayout>
        /// Where its text starts in the paragraph's, and how long it is.
        var offset: Int
        var length: Int
        /// The indexes in `lines` of the lines it lays out.
        var lines: Range<Int>
        /// The top of each of those lines in the layout's own space.
        var layoutTops: [CGFloat]
        var layoutHeights: [CGFloat]
    }

    private let pieces: [Piece]
    /// Set for a paragraph with text that runs from right to left, or that
    /// does itself.
    let directions: CGTextDirections?
    /// What the lines asked about show, in such a paragraph.
    private var clustersByLine: [Int: [CGTextCluster]] = [:]

    fileprivate init(lines: [Line], length: Int, pieces: [Piece], directions: CGTextDirections? = nil) {
        self.lines = lines
        self.length = length
        self.pieces = pieces
        self.directions = directions
    }

    /// What a line shows, in a bidirectional paragraph: the clusters of its
    /// characters but its line break, in the order of the text.
    func clusters(of index: Int) -> [CGTextCluster] {
        guard let directions, let piece = piece(of: index) else { return [] }
        if let known = clustersByLine[index] { return known }
        let line = lines[index]
        let clusters = Engine.run {
            try Engine.clusters(of: line.range.lowerBound..<(line.range.upperBound - line.newlineLength),
                                visibleEnd: line.visibleEnd, in: piece.layout, offset: piece.offset, directions: directions)
        }
        clustersByLine[index] = clusters
        return clusters
    }

    /// From the first line's top to the last line's bottom.
    package var height: CGFloat { lines.last.map { $0.top + $0.height } ?? 0 }

    /// The index of the line holding a position; the last line for the
    /// paragraph's end.
    package func lineIndex(containing position: Int) -> Int {
        var low = 0, high = lines.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if lines[middle].range.lowerBound <= position { low = middle } else { high = middle - 1 }
        }
        return max(0, low)
    }

    private func piece(of line: Int) -> Piece? {
        pieces.first { $0.lines.contains(line) }
    }

    /// The caret's place before the character at a position, on the line
    /// that holds it. A position in a line's closing line break, or at the
    /// paragraph's end, is after the line's last character.
    package func caretOffset(at position: Int) -> CGFloat {
        guard !lines.isEmpty else { return 0 }
        if isBidirectional { return bidirectionalCaretOffset(at: position) }
        let index = lineIndex(containing: position)
        let line = lines[index]
        guard let piece = piece(of: index) else { return line.x }
        let contentEnd = line.range.upperBound - line.newlineLength
        guard position < contentEnd else { return endOffset(of: index) }
        return line.x + CGFloat(Engine.run { try piece.layout.caret(at: max(0, position - piece.offset), trailing: false).x })
    }

    /// Where a line ends, after its last character but a line break: right of
    /// its text, or left of it in a paragraph that runs from right to left.
    package func endOffset(of index: Int) -> CGFloat {
        let line = lines[index]
        let contentEnd = line.range.upperBound - line.newlineLength
        guard let piece = piece(of: index), contentEnd > line.range.lowerBound else { return line.x }
        if isBidirectional { return runsRightToLeft ? extent(of: index).left : extent(of: index).right }
        return line.x + CGFloat(Engine.run { try piece.layout.caret(at: contentEnd - 1 - piece.offset, trailing: true).x })
    }

    /// The character on a line nearest `x`, and how far `x` is through it,
    /// from 0 at its leading edge to 1 at its trailing edge. Past the end of
    /// a line that ends in a line break, the line break, at 0.
    package func character(atX x: CGFloat, line index: Int) -> (position: Int, fraction: CGFloat) {
        guard lines.indices.contains(index) else { return (length, 0) }
        if isBidirectional { return bidirectionalCharacter(atX: x, line: index) }
        let line = lines[index]
        let contentEnd = line.range.upperBound - line.newlineLength
        guard let piece = piece(of: index), contentEnd > line.range.lowerBound else {
            return (line.range.lowerBound, 0)
        }
        let local = index - piece.lines.lowerBound
        let y = piece.layoutTops[local] + piece.layoutHeights[local] / 2
        let (hit, _) = Engine.run { try piece.layout.hitTest(x: Float(x - line.x), y: Float(y)) }
        var position = piece.offset + Int(hit.textPosition)
        let left = CGFloat(hit.left), width = CGFloat(hit.width)
        var fraction = width > 0 ? min(1, max(0, (x - line.x - left) / width)) : 0
        position = min(max(position, line.range.lowerBound), contentEnd - 1)
        if line.newlineLength > 0, position == contentEnd - 1, fraction >= 1, x - line.x > left + width {
            return (contentEnd, 0)
        }
        if x - line.x < left { fraction = 0 }
        return (position, fraction)
    }

    /// The width of the widest piece of the paragraph that cannot be broken.
    package func minimumWidth() -> CGFloat {
        guard let first = pieces.first else { return 0 }
        return Engine.run { CGFloat(try first.layout.minimumWidth()) }
    }
}

extension CGContext {
    /// Lays out one paragraph of runs (see `CGTextParagraph`). The decisions
    /// are those of `measureText`: a paragraph whose lines all start at 0
    /// and end at a width, laid out with no tabs, has the lines a text
    /// element of that width shows, and the height `measureText` gives.
    package static func layoutParagraph(_ runs: [CGTextRun], options: CGTextParagraphOptions) -> CGTextParagraph {
        Engine.run { try Engine.paragraph(runs, options) }
    }

    /// The part of a line a font needs above its baseline and below it, in
    /// points: what `layoutParagraph` and `measureText` give a line of it.
    package static func textLineMetrics(_ font: CGTextFont) -> (ascent: CGFloat, descent: CGFloat) {
        Engine.run {
            let face = try Engine.face(font)
            let metrics = try Engine.lineMetrics(face)
            return (metrics.ascent * face.size, metrics.descent * face.size)
        }
    }

    /// The font's own metrics, from its tables, in points.
    package static func textFontMetrics(_ font: CGTextFont)
        -> (ascent: CGFloat, descent: CGFloat, leading: CGFloat, capHeight: CGFloat, xHeight: CGFloat) {
        Engine.run {
            let face = try Engine.face(font)
            let design = try Engine.systemFont(face).metrics()
            let scale = face.size / CGFloat(max(1, design.designUnitsPerEm))
            return (CGFloat(design.ascent) * scale, CGFloat(design.descent) * scale, CGFloat(design.lineGap) * scale,
                    CGFloat(design.capHeight) * scale, CGFloat(design.xHeight) * scale)
        }
    }
}

extension CGContext {
    /// The glyph of a font for each UTF-16 unit of a text by itself, before
    /// any shaping: 0 for a character the font has no glyph for, and for the
    /// second unit of a surrogate pair, whose first has the pair's.
    package static func nominalGlyphs(_ text: [UInt16], font: CGTextFont) -> [CGGlyph] {
        var characters: [UInt32] = []
        var positions: [Int] = []
        var position = 0
        for scalar in String(decoding: text, as: UTF16.self).unicodeScalars {
            characters.append(scalar.value)
            positions.append(position)
            position += UTF16.width(scalar)
        }
        var result = [CGGlyph](repeating: 0, count: text.count)
        for (position, glyph) in zip(positions, Engine.run({ try Engine.fontFace(Engine.face(font)).glyphIndices(characters) })) {
            result[position] = glyph
        }
        return result
    }
}

extension Engine {
    fileprivate static func paragraph(_ runs: [CGTextRun], _ options: CGTextParagraphOptions) throws -> CGTextParagraph {
        // Every character keeps its place: a run with no usable size is laid
        // out at a point.
        let specRuns = try runs.filter { !$0.text.isEmpty }.map { run -> Spec.Run in
            var font = run.font
            if !(font.size > 0) || !font.size.isFinite { font.size = 1 }
            return Spec.Run(text: Array(run.text.utf16), face: try face(font), color: run.color,
                            isUnderlined: false, isStruckThrough: false,
                            tracking: run.tracking.isFinite ? run.tracking : 0)
        }
        let text = specRuns.flatMap(\.text)
        guard !specRuns.isEmpty else { return CGTextParagraph(lines: [], length: 0, pieces: []) }
        var starts: [Int] = []
        var position = 0
        for run in specRuns {
            starts.append(position)
            position += run.text.count
        }
        // The line break that ends the paragraph.
        var terminator = 0
        if text.count >= 2, text[text.count - 2] == 13, text[text.count - 1] == 10 {
            terminator = 2
        } else if let last = text.last, last == 10 || last == 13 || last == 0x2029 {
            terminator = 1
        }
        let bodyLength = text.count - terminator
        let body = Array(text.prefix(bodyLength))
        let directions = try directions(of: body, base: options.direction)
        let runsRightToLeft = directions?.baseLevel == 1
        let spacing = options.lineSpacing.isFinite ? max(0, options.lineSpacing) : 0

        /// The height and baseline of a line holding `range`: as high as
        /// the fonts of its characters, or of the one after it when empty.
        func vertical(_ range: Range<Int>) throws -> (height: CGFloat, baseline: CGFloat) {
            let low = min(range.lowerBound, text.count - 1)
            let high = min(max(range.upperBound, low + 1), text.count)
            let onLine = specRuns.indices.filter { starts[$0] < high && starts[$0] + specRuns[$0].text.count > low }
            return try line(onLine.map { specRuns[$0] })
        }

        var lines: [CGTextParagraph.Line] = []
        var pieces: [CGTextParagraph.Piece] = []
        if bodyLength == 0 {
            lines.append(CGTextParagraph.Line(range: 0..<text.count, trailingWhitespaceLength: 0, newlineLength: terminator,
                                              visibleEnd: 0,
                                              x: leftEdge(options.firstLineStart, width: 0, end: options.lineEnd, options,
                                                          runsRightToLeft: runsRightToLeft),
                                              width: 0, top: 0, baseline: 0, height: 0))
        } else {
            let firstWidth = options.lineEnd - options.firstLineStart
            var first = try piece(body, runs: specRuns, offset: 0, width: firstWidth, start: options.firstLineStart,
                                  options: options, directions: directions)
            let firstMetrics = try first.layout.lineMetrics()
            var restOffset = bodyLength
            if options.firstLineStart != options.lineStart, firstMetrics.count > 1 {
                restOffset = Int(firstMetrics[0].length)
            }
            var laidOut = try add(first, metrics: restOffset < bodyLength ? [firstMetrics[0]] : firstMetrics,
                                  start: options.firstLineStart, width: firstWidth, options: options,
                                  runsRightToLeft: runsRightToLeft, to: &lines)
            first.lines = laidOut.lines
            first.layoutTops = laidOut.tops
            first.layoutHeights = laidOut.heights
            pieces.append(first)
            if restOffset < bodyLength {
                let restWidth = options.lineEnd - options.lineStart
                var rest = try piece(Array(body[restOffset...]), runs: specRuns, offset: restOffset, width: restWidth,
                                     start: options.lineStart, options: options, directions: directions)
                laidOut = try add(rest, metrics: try rest.layout.lineMetrics(), start: options.lineStart,
                                  width: restWidth, options: options, runsRightToLeft: runsRightToLeft, to: &lines)
                rest.lines = laidOut.lines
                rest.layoutTops = laidOut.tops
                rest.layoutHeights = laidOut.heights
                pieces.append(rest)
            }
            // The paragraph's line break belongs to its last line.
            if terminator > 0, !lines.isEmpty {
                lines[lines.count - 1].range = lines[lines.count - 1].range.lowerBound..<text.count
                lines[lines.count - 1].newlineLength += terminator
            }
        }
        var top: CGFloat = 0
        for index in lines.indices {
            let (height, baseline) = try vertical(lines[index].range)
            lines[index].top = top
            lines[index].baseline = top + baseline
            lines[index].height = height
            top += height + spacing
        }
        return CGTextParagraph(lines: lines, length: text.count, pieces: pieces, directions: directions)
    }

    /// The left edge of a line of `width`, aligned between `start` and `end`.
    private static func leftEdge(_ start: CGFloat, width: CGFloat, end: CGFloat, _ options: CGTextParagraphOptions,
                                 runsRightToLeft: Bool) -> CGFloat {
        let alignment: CGTextOptions.Alignment
        switch options.alignment {
        case .natural: alignment = .leading
        case .left: alignment = runsRightToLeft ? .trailing : .leading
        case .right: alignment = runsRightToLeft ? .leading : .trailing
        case .center: alignment = .center
        }
        let x = aligned(start, width: width, end: end, alignment)
        return runsRightToLeft && options.width.isFinite ? options.width - x - width : x
    }

    /// Where a line of `width` starts, aligned between `start` and `end`.
    private static func aligned(_ start: CGFloat, width: CGFloat, end: CGFloat,
                                _ alignment: CGTextOptions.Alignment) -> CGFloat {
        guard end.isFinite, end - start > width else { return start }
        switch alignment {
        case .leading: return start
        case .center: return start + (end - start - width) / 2
        case .trailing: return end - width
        }
    }

    /// A DirectWrite layout of `text`, the paragraph's from `offset`, broken
    /// at `width`, its tabs stretched to their stops.
    private static func piece(_ text: [WCHAR], runs: [Spec.Run], offset: Int, width: CGFloat, start: CGFloat,
                              options: CGTextParagraphOptions, directions: CGTextDirections?) throws -> CGTextParagraph.Piece {
        let factory = try DWrite.factory()
        // The runs' parts in this text.
        var pieceRuns: [Spec.Run] = []
        var position = 0
        for run in runs {
            let runStart = position, runEnd = position + run.text.count
            position = runEnd
            let low = max(runStart, offset), high = min(runEnd, offset + text.count)
            guard low < high else { continue }
            var part = run
            part.text = Array(run.text[(low - runStart)..<(high - runStart)])
            pieceRuns.append(part)
        }
        let firstFace = pieceRuns[0].face
        let format = try factory.makeTextFormat(family: firstFace.family, weight: firstFace.weight,
                                                italic: firstFace.isItalic, size: Float(firstFace.size), locale: locale)
        if directions?.baseLevel == 1 {
            // From right to left, against the layout's left edge: where a
            // line's text shows from 0, as it does from left to right.
            try format.setReadingDirection(DWrite.readingRightToLeft)
            try format.setTextAlignment(DWrite.alignmentTrailing)
        } else {
            try format.setTextAlignment(DWrite.alignmentLeading)
        }
        // As XAML's Wrap does, a word that does not fit a line by itself is broken.
        try format.setWordWrapping(DWrite.wrappingEmergencyBreak)
        let maxWidth = width.isFinite ? Float(max(0.01, width)) : 1.0e7
        // A tab is laid out as a space and stretched below.
        let laidOutText = text.map { $0 == 9 ? 32 : $0 }
        let layout = try factory.makeTextLayout(laidOutText, format: format, maxWidth: maxWidth,
                                                maxHeight: Float.greatestFiniteMagnitude)
        try setRuns(pieceRuns, on: layout, length: laidOutText.count)
        let tabs = text.indices.filter { text[$0] == 9 }
        if !tabs.isEmpty, let layout1 = layout.asLayout1() {
            try stretch(tabs, in: layout, layout1, start: start, options: options, isBidirectional: directions != nil)
        }
        return CGTextParagraph.Piece(layout: layout, offset: offset, length: text.count, lines: 0..<0, layoutTops: [],
                                     layoutHeights: [])
    }

    /// Stretches each tab, laid out as a space, to its tab stop. Across a
    /// bidirectional line, the text between two tabs, which separate it, is
    /// as wide as its characters together, whatever their order.
    private static func stretch(_ tabs: [Int], in layout: COMPointer<DWrite.TextLayout>,
                                _ layout1: COMPointer<DWrite.TextLayout>, start: CGFloat,
                                options: CGTextParagraphOptions, isBidirectional: Bool) throws {
        func advance(_ range: Range<Int>) throws -> CGFloat {
            guard !range.isEmpty else { return 0 }
            return try layout.hitTest(start: range.lowerBound, length: range.count).reduce(0) { $0 + CGFloat($1.width) }
        }
        for tab in tabs { try layout1.setCharacterSpacing1(trailing: 0, start: tab, length: 1) }
        var natural: [Int: CGFloat] = [:]
        for tab in tabs { natural[tab] = CGFloat(try layout.hitTest(start: tab, length: 1).first?.width ?? 0) }
        let stops = options.tabStops.sorted { $0.location < $1.location }
        func stop(after x: CGFloat) -> CGTextTab? {
            if let stop = stops.first(where: { $0.location > x + 0.001 }) { return stop }
            let interval = options.defaultTabInterval
            guard interval > 0, interval.isFinite else { return nil }
            return CGTextTab(location: ((x + 0.001) / interval).rounded(.down) * interval + interval, alignment: .left)
        }
        var breaks = try layout.lineMetrics().map(\.length)
        for _ in 0..<4 {
            for tab in tabs {
                // The tab's line, and the text after it up to the next tab
                // or the line's last visible character.
                var lineStart = 0, contentEnd = 0
                for line in try layout.lineMetrics() {
                    let end = lineStart + Int(line.length)
                    if tab < end {
                        contentEnd = end - Int(line.trailingWhitespaceLength)
                        break
                    }
                    lineStart = end
                }
                let segmentEnd = tabs.first { $0 > tab && $0 < contentEnd } ?? contentEnd
                var segment: CGFloat = 0
                if isBidirectional {
                    segment = try advance((tab + 1)..<max(tab + 1, segmentEnd))
                } else if segmentEnd > tab + 1 {
                    let from = try layout.caret(at: tab + 1, trailing: false).x
                    let to = try layout.caret(at: segmentEnd - 1, trailing: true).x
                    segment = CGFloat(max(0, to - from))
                }
                let x = start + (isBidirectional ? try advance(lineStart..<tab)
                                                 : CGFloat(try layout.caret(at: tab, trailing: false).x))
                let width: CGFloat
                if let stop = stop(after: x) {
                    switch stop.alignment {
                    case .left: width = stop.location - x
                    case .right: width = stop.location - x - segment
                    case .center: width = stop.location - x - segment / 2
                    }
                } else {
                    width = natural[tab] ?? 0
                }
                try layout1.setCharacterSpacing1(trailing: Float(max(0, width) - (natural[tab] ?? 0)), start: tab,
                                                 length: 1)
            }
            let now = try layout.lineMetrics().map(\.length)
            if now == breaks { break }
            breaks = now
        }
    }

    /// Adds the lines of a piece to `lines`: their ranges in the
    /// paragraph's text, widths and places along the line.
    private static func add(_ piece: CGTextParagraph.Piece, metrics: [DWrite.LineMetrics], start: CGFloat,
                            width: CGFloat, options: CGTextParagraphOptions, runsRightToLeft: Bool,
                            to lines: inout [CGTextParagraph.Line])
        throws -> (lines: Range<Int>, tops: [CGFloat], heights: [CGFloat]) {
        let first = lines.count
        var tops: [CGFloat] = [], heights: [CGFloat] = []
        var position = 0, top: CGFloat = 0
        for metric in metrics {
            let length = Int(metric.length)
            let visible = length - min(length, Int(metric.trailingWhitespaceLength))
            var used: CGFloat = 0
            if visible > 0 {
                let ranges = try piece.layout.hitTest(start: position, length: visible)
                let left = ranges.map { CGFloat($0.left) }.min() ?? 0
                let right = ranges.map { CGFloat($0.left + $0.width) }.max() ?? 0
                used = max(0, right - min(0, left))
            }
            lines.append(CGTextParagraph.Line(
                range: (piece.offset + position)..<(piece.offset + position + length),
                trailingWhitespaceLength: Int(metric.trailingWhitespaceLength), newlineLength: Int(metric.newlineLength),
                visibleEnd: piece.offset + position + visible,
                x: leftEdge(start, width: used, end: start + width, options, runsRightToLeft: runsRightToLeft),
                width: used,
                top: 0, baseline: 0, height: 0))
            tops.append(top)
            heights.append(CGFloat(metric.height))
            top += CGFloat(metric.height)
            position += length
        }
        return (first..<lines.count, tops, heights)
    }
}
