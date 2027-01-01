// What a font's own tables say of it, for AppKit's `NSFont`: how far its
// glyphs advance and reach, where its underline goes, and its name. The
// face is the one text is laid out in (`Engine.face`).

import WinSDK
import ShimSupport

/// Facts of a font as a whole. Lengths are in ems.
package struct CGFontFacts: Sendable {
    /// The longest horizontal advance of any glyph: for a fixed-pitch font,
    /// a column's width.
    package var maximumAdvance: CGFloat = 0
    /// The union of every glyph's bounding box, Y up from the baseline.
    package var boundingBox = CGRect.zero
    /// The middle of the underline, below the baseline and so negative.
    package var underlinePosition: CGFloat = 0
    package var underlineThickness: CGFloat = 0
    /// The heights of a flat capital and of a flat lowercase letter without
    /// an ascender, above the baseline.
    package var capHeight: CGFloat = 0
    package var xHeight: CGFloat = 0
    package var isFixedPitch = false
    /// The face's PostScript name, if it has one.
    package var postScriptName: String?
}

extension CGContext {
    /// The facts of the face text in the font is laid out in.
    package static func fontFacts(_ font: CGTextFont) -> CGFontFacts {
        Engine.run { try FontFacts.facts(Engine.face(font)) }
    }

    /// Whether the font's family is installed; the system's fonts are.
    package static func isInstalled(_ font: CGTextFont) -> Bool {
        guard let family = font.family else { return true }
        return Engine.run { try Engine.isInstalled(family) }
    }
}

private enum FontFacts {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var known: [String: CGFontFacts] = [:]

    static func facts(_ face: Engine.Face) throws -> CGFontFacts {
        let key = "\(face.family)|\(face.weight)|\(face.isItalic)"
        lock.lock()
        defer { lock.unlock() }
        if let facts = known[key] { return facts }
        let collection = try DWrite.factory().systemFontCollection()
        guard let index = try collection.findFamily(face.family) else {
            throw COMError(result: HResult.invalidArgument, call: "the font family \(face.family) is not installed")
        }
        let font = try collection.family(at: index).firstMatchingFont(weight: face.weight, italic: face.isItalic)
        var facts = try read(font.makeFace())
        // DirectWrite measures these in a font whose tables do not give them.
        let metrics = font.metrics()
        if metrics.designUnitsPerEm > 0 {
            facts.capHeight = CGFloat(metrics.capHeight) / CGFloat(metrics.designUnitsPerEm)
            facts.xHeight = CGFloat(metrics.xHeight) / CGFloat(metrics.designUnitsPerEm)
        }
        known[key] = facts
        return facts
    }

    private static func read(_ face: COMPointer<DWrite.FontFace>) throws -> CGFontFacts {
        var facts = CGFontFacts()
        // Offsets are those of the OpenType specification.
        guard let head = Table(try face.table("head")), let unitsPerEm = head.unsigned(18), unitsPerEm > 0 else { return facts }
        let em = CGFloat(unitsPerEm)
        func length(_ value: Int?) -> CGFloat { CGFloat(value ?? 0) / em }
        let left = length(head.signed(36)), bottom = length(head.signed(38))
        facts.boundingBox = CGRect(x: left, y: bottom, width: length(head.signed(40)) - left, height: length(head.signed(42)) - bottom)
        if let hhea = Table(try face.table("hhea")) { facts.maximumAdvance = length(hhea.unsigned(10)) }
        if let post = Table(try face.table("post")) {
            facts.underlinePosition = length(post.signed(8))
            facts.underlineThickness = length(post.signed(10))
            facts.isFixedPitch = post.unsigned(12) != 0 || post.unsigned(14) != 0
        }
        if let name = Table(try face.table("name")) { facts.postScriptName = postScriptName(in: name) }
        return facts
    }

    /// Name 6 of the `name` table, in its Windows (Unicode) form.
    private static func postScriptName(in table: Table) -> String? {
        guard let count = table.unsigned(2), let strings = table.unsigned(4) else { return nil }
        for record in 0..<count {
            let offset = 6 + record * 12
            guard table.unsigned(offset) == 3, table.unsigned(offset + 6) == 6, let length = table.unsigned(offset + 8),
                  let start = table.unsigned(offset + 10) else { continue }
            let units = (0..<(length / 2)).compactMap { table.unsigned(strings + start + $0 * 2).map(UInt16.init) }
            return units.isEmpty ? nil : String(decoding: units, as: UTF16.self)
        }
        return nil
    }

    /// An OpenType table: 16-bit numbers, the high byte first.
    private struct Table {
        private let bytes: [UInt8]

        init?(_ bytes: [UInt8]?) {
            guard let bytes else { return nil }
            self.bytes = bytes
        }

        func unsigned(_ offset: Int) -> Int? {
            offset + 2 <= bytes.count ? Int(bytes[offset]) << 8 | Int(bytes[offset + 1]) : nil
        }

        func signed(_ offset: Int) -> Int? { unsigned(offset).map { Int(Int16(truncatingIfNeeded: $0)) } }
    }
}
