// Paragraphs that hold right-to-left text, or run from right to left.
//
// DirectWrite resolves the directions of a layout's text and places its
// glyphs by the Unicode Bidirectional Algorithm (UAX #9), once it is told
// which way the paragraph itself runs. What a line shows is then read back
// from the layout, a cluster at a time: where each is, and its level, even
// where it runs to the right and odd where it runs to the left. The
// characters of a stretch of a line can so show in several places, and in
// another order than they are read.
//
// Only a paragraph with a character of a right-to-left script or a
// right-to-left control in it, or marked as running from right to left, is
// asked about this way. In every other each character is right of the one
// before it, and TextParagraph.swift answers from the layout's carets.

import WinSDK
import ShimSupport

/// The directions of a paragraph's text.
struct CGTextDirections {
    /// The paragraph's own level: 0 where it runs from left to right, 1
    /// where it runs from right to left.
    var baseLevel: UInt8
    /// The paragraph's text, without the line break that ends it.
    var text: [WCHAR]
}

/// Characters that show in one place: one, or several that make up one
/// glyph and are not told apart (a letter with its marks, a surrogate pair).
/// DirectWrite gives each letter of a ligature its share of the glyph.
struct CGTextCluster {
    /// In the paragraph's text.
    var range: Range<Int>
    /// From the left edge of the line's text, `CGTextParagraph.Line.x`.
    var left: CGFloat
    var width: CGFloat
    var level: UInt8

    var right: CGFloat { left + width }
    var runsLeft: Bool { level & 1 == 1 }
}

extension Engine {
    /// Whether text holds a character that can make some of it run to the
    /// left: one in the blocks Unicode keeps for right-to-left scripts, or a
    /// right-to-left control.
    static func holdsRightToLeft(_ text: some Sequence<WCHAR>) -> Bool {
        text.contains { unit in
            guard unit >= 0x0590 else { return false }
            switch unit {
            case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF: return true
            case 0x200F, 0x202B, 0x202E, 0x2067: return true // RLM, RLE, RLO, RLI
            case 0xD802, 0xD803, 0xD83A, 0xD83B: return true // U+10800 to U+10FFF, U+1E800 to U+1EFFF
            default: return false
            }
        }
    }

    /// The directions of a paragraph's text; nil where all of it runs from
    /// left to right.
    static func directions(of text: [WCHAR], base: CGTextParagraphOptions.Direction) throws -> CGTextDirections? {
        switch base {
        case .rightToLeft: return CGTextDirections(baseLevel: 1, text: text)
        case .leftToRight: return holdsRightToLeft(text) ? CGTextDirections(baseLevel: 0, text: text) : nil
        case .natural:
            guard holdsRightToLeft(text) else { return nil }
            return CGTextDirections(baseLevel: try ICUBidi.shared.get().runsRightToLeft(text) ? 1 : 0, text: text)
        }
    }

    /// The clusters of a line, in the order of its text, as a layout of the
    /// paragraph from `offset` shows them. `visibleEnd` is where the line's
    /// trailing white space starts.
    static func clusters(of range: Range<Int>, visibleEnd: Int, in layout: COMPointer<DWrite.TextLayout>, offset: Int,
                         directions: CGTextDirections) throws -> [CGTextCluster] {
        var clusters: [CGTextCluster] = []
        var position = range.lowerBound
        while position < range.upperBound {
            let box = try layout.box(at: position - offset)
            let end = min(range.upperBound, max(position + 1, offset + Int(box.textPosition + box.length)))
            clusters.append(CGTextCluster(range: position..<end, left: CGFloat(box.left), width: CGFloat(box.width),
                                          level: UInt8(truncatingIfNeeded: box.bidiLevel)))
            position = end
        }
        if directions.text[range].contains(9) { separate(&clusters, directions) }
        if directions.baseLevel == 1 {
            // The spaces that end a line of a right-to-left paragraph hang
            // where its leftmost letter shows, with no place of their own.
            let left = clusters.lazy.filter { $0.range.lowerBound < visibleEnd }.map(\.left).min() ?? 0
            for index in clusters.indices.reversed() {
                guard clusters[index].range.lowerBound >= visibleEnd else { break }
                clusters[index].left = left
                clusters[index].width = 0
            }
        }
        return clusters
    }

    /// Tabs separate what is on either side of them: each, and the spaces
    /// before it, are at the paragraph's own level (rule L1). The layout has
    /// a space in a tab's place, which takes the level of the text around
    /// it, as a tab does until that rule: so a line with tabs is put in
    /// order again at the levels it gives (rule L2).
    private static func separate(_ clusters: inout [CGTextCluster], _ directions: CGTextDirections) {
        var separates = false
        for index in clusters.indices.reversed() {
            let unit = directions.text[clusters[index].range.lowerBound]
            separates = unit == 9 || (separates && (unit == 0x20 || (0x2000...0x200A).contains(unit) || unit == 0x3000))
            if separates { clusters[index].level = directions.baseLevel }
        }
        var x = clusters.map(\.left).min() ?? 0
        var order = Array(clusters.indices)
        for level in stride(from: clusters.map(\.level).max() ?? 0, to: 0, by: -1) {
            var start = 0
            while start < order.count {
                guard clusters[order[start]].level >= level else { start += 1; continue }
                var end = start
                while end < order.count, clusters[order[end]].level >= level { end += 1 }
                order[start..<end].reverse()
                start = end
            }
        }
        for index in order {
            clusters[index].left = x
            x += clusters[index].width
        }
    }
}

// MARK: Where text shows

extension CGTextParagraph {
    /// Text of a line that shows in one piece and runs one way.
    package struct DirectionalRun: Equatable {
        /// In the paragraph's text.
        package var range: Range<Int>
        /// Even where it runs to the right, odd where it runs to the left.
        package var level: UInt8
        /// Its left edge, from the left edge of the paragraph's space.
        package var x: CGFloat
        package var width: CGFloat
    }

    /// Invisible characters that keep a run's text running its way when it
    /// is drawn by itself, whatever is at its ends: an override before it,
    /// and after text that runs to the left a mark, so that spaces at its
    /// end stay there. Text with nothing in it that could run to the left
    /// needs none.
    package func marks(around run: DirectionalRun) -> (before: String, after: String) {
        if run.level & 1 == 1 { return ("\u{202E}", "\u{200F}") }
        return (directions.map { Engine.holdsRightToLeft($0.text[run.range]) } ?? false ? "\u{202D}" : "", "")
    }

    /// Whether some of the paragraph runs from right to left, or it does
    /// itself.
    package var isBidirectional: Bool { directions != nil }

    /// Whether the paragraph itself runs from right to left.
    package var runsRightToLeft: Bool { directions?.baseLevel == 1 }

    /// The level of a character: even where it runs to the right, odd where
    /// it runs to the left. A line break is at the paragraph's own.
    package func bidiLevel(at position: Int) -> UInt8 {
        guard let directions else { return 0 }
        return cluster(at: position)?.cluster.level ?? directions.baseLevel
    }

    /// The left edge of a character's glyph. A position in a line's closing
    /// line break, or at the paragraph's end, is after the line's last
    /// character.
    package func glyphOffset(at position: Int) -> CGFloat {
        guard isBidirectional else { return caretOffset(at: position) }
        guard let (line, cluster) = cluster(at: position) else { return endOffset(of: lineIndex(containing: position)) }
        return lines[line].x + cluster.left
    }

    /// The left and the right edge of a line's text, its spaces included.
    func extent(of index: Int) -> (left: CGFloat, right: CGFloat) {
        let line = lines[index], clusters = clusters(of: index)
        return (line.x + (clusters.map(\.left).min() ?? 0), line.x + (clusters.map(\.right).max() ?? 0))
    }

    /// The caret's place before a character, in a bidirectional paragraph.
    func bidirectionalCaretOffset(at position: Int) -> CGFloat {
        guard let (line, cluster) = cluster(at: position) else { return endOffset(of: lineIndex(containing: position)) }
        return lines[line].x + (cluster.runsLeft ? cluster.right : cluster.left)
    }

    /// The runs of the characters of a line that are in `range`, in the
    /// order of the text. Every character of a cluster shows where it does.
    /// Spaces that hang at the end of a line, and take no room there, are a
    /// run of their own.
    package func directionalRuns(of range: Range<Int>, line index: Int) -> [DirectionalRun] {
        let x = lines[index].x, hanging = runsRightToLeft ? lines[index].visibleEnd : nil
        var runs: [DirectionalRun] = []
        for cluster in clusters(of: index) where cluster.range.overlaps(range) {
            let characters = cluster.range.clamped(to: range)
            if let last = runs.last, last.level == cluster.level, cluster.range.lowerBound != hanging {
                let left = min(last.x, x + cluster.left)
                runs[runs.count - 1].width = max(last.x + last.width, x + cluster.right) - left
                runs[runs.count - 1].x = left
                runs[runs.count - 1].range = last.range.lowerBound..<characters.upperBound
            } else {
                runs.append(DirectionalRun(range: characters, level: cluster.level, x: x + cluster.left, width: cluster.width))
            }
        }
        return runs
    }

    /// Where the characters of a line that are in `range` show across it,
    /// from left to right, those side by side as one.
    package func stretches(of range: Range<Int>, line index: Int) -> [(left: CGFloat, right: CGFloat)] {
        let runs = directionalRuns(of: range, line: index).filter { $0.width > 0 }.sorted { $0.x < $1.x }
        return runs.reduce(into: []) { joined, run in
            if let last = joined.last, run.x <= last.right + 0.01 {
                joined[joined.count - 1].right = max(last.right, run.x + run.width)
            } else {
                joined.append((run.x, run.x + run.width))
            }
        }
    }

    /// `character(atX:line:)` in a bidirectional paragraph. Beyond either
    /// end of the line's text it is the start or the end of the line,
    /// whichever the paragraph has there.
    func bidirectionalCharacter(atX x: CGFloat, line index: Int) -> (position: Int, fraction: CGFloat) {
        let line = lines[index], clusters = clusters(of: index)
        guard let last = clusters.last else { return (line.range.lowerBound, 0) }
        let (left, right) = extent(of: index)
        if runsRightToLeft ? x >= right : x < left { return (line.range.lowerBound, 0) }
        if runsRightToLeft ? x < left : x > right {
            return line.newlineLength > 0 ? (line.range.upperBound - line.newlineLength, 0) : (last.range.lowerBound, 1)
        }
        let local = x - line.x
        func distance(_ cluster: CGTextCluster) -> CGFloat { max(0, cluster.left - local, local - cluster.right) }
        guard let nearest = clusters.lazy.filter({ $0.width > 0 }).min(by: { distance($0) < distance($1) }) else {
            return (line.range.lowerBound, 0)
        }
        let through = min(1, max(0, (local - nearest.left) / nearest.width))
        return (nearest.range.lowerBound, nearest.runsLeft ? 1 - through : through)
    }

    /// The cluster a character is in and its line; nil for a line break or
    /// the paragraph's end.
    private func cluster(at position: Int) -> (line: Int, cluster: CGTextCluster)? {
        guard !lines.isEmpty else { return nil }
        let line = lineIndex(containing: position), clusters = clusters(of: line)
        var low = 0, high = clusters.count
        while low < high {
            let middle = (low + high) / 2
            if clusters[middle].range.upperBound <= position { low = middle + 1 } else { high = middle }
        }
        guard low < clusters.count, clusters[low].range.contains(position) else { return nil }
        return (line, clusters[low])
    }
}
