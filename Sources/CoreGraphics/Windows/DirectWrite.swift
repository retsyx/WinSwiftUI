// DirectWrite, called through its vtables.
//
// `dwrite.h` is in no module of the toolchain's WinSDK, and it declares its
// interfaces for C++ alone, so DirectWrite is used as Direct2D is (see
// Direct2D.swift): the factory function is looked up in dwrite.dll at run
// time, and methods are called by their slot in the method table, with
// function types written from the order of the methods in dwrite.h and
// dwrite_1.h. A slot is 3 for IUnknown plus the methods of each base
// interface plus the method's index in its own interface.
//
// The function types use only pointers and plain numbers. The two small
// structures DirectWrite takes by value, DWRITE_TEXT_RANGE and
// DWRITE_FONT_FEATURE, are two 32-bit numbers each: Windows passes such a
// structure as one 64-bit integer, its first member in the low half, so they
// are passed as UInt64. Structures DirectWrite fills in are the mirrors below.

import WinSDK

/// Placeholders naming the DirectWrite interfaces in COMPointer.
package enum DWrite {
    package enum Factory {}
    package enum FontCollection {}
    package enum FontFamily {}
    package enum Font {}
    package enum FontFace {}
    package enum TextFormat {}
    package enum TextLayout {}
    package enum Typography {}
    package enum InlineObject {}

    // MARK: Structures, mirrored

    package struct FontMetrics {
        var designUnitsPerEm: UInt16 = 0, ascent: UInt16 = 0, descent: UInt16 = 0, lineGap: Int16 = 0
        var capHeight: UInt16 = 0, xHeight: UInt16 = 0, underlinePosition: Int16 = 0
        var underlineThickness: UInt16 = 0, strikethroughPosition: Int16 = 0, strikethroughThickness: UInt16 = 0
    }

    package struct LineMetrics {
        var length: UInt32 = 0, trailingWhitespaceLength: UInt32 = 0, newlineLength: UInt32 = 0
        var height: Float = 0, baseline: Float = 0
        var isTrimmed: Int32 = 0
    }

    package struct TextMetrics {
        var left: Float = 0, top: Float = 0, width: Float = 0, widthIncludingTrailingWhitespace: Float = 0
        var height: Float = 0, layoutWidth: Float = 0, layoutHeight: Float = 0
        var maxBidiReorderingDepth: UInt32 = 0, lineCount: UInt32 = 0
    }

    package struct HitTestMetrics {
        var textPosition: UInt32 = 0, length: UInt32 = 0
        var left: Float = 0, top: Float = 0, width: Float = 0, height: Float = 0
        var bidiLevel: UInt32 = 0, isText: Int32 = 0, isTrimmed: Int32 = 0
    }

    package struct Trimming {
        var granularity: UInt32, delimiter: UInt32, delimiterCount: UInt32
    }

    /// The sizes the C structures have, from their declarations in dwrite.h.
    package static var mirrorsHaveTheSDKSizes: Bool {
        MemoryLayout<FontMetrics>.stride == 20 && MemoryLayout<LineMetrics>.stride == 24
            && MemoryLayout<TextMetrics>.stride == 36 && MemoryLayout<HitTestMetrics>.stride == 36
            && MemoryLayout<Trimming>.stride == 12
    }

    /// A DWRITE_TEXT_RANGE as Windows passes it by value.
    static func range(_ start: Int, _ length: Int) -> UInt64 {
        UInt64(UInt32(start)) | UInt64(UInt32(length)) << 32
    }

    // MARK: Constants

    static let factoryShared: UInt32 = 0                 // DWRITE_FACTORY_TYPE_SHARED
    static let fontStretchNormal: UInt32 = 5             // DWRITE_FONT_STRETCH_NORMAL
    static let fontStyleNormal: UInt32 = 0               // DWRITE_FONT_STYLE_NORMAL
    static let fontStyleItalic: UInt32 = 2               // DWRITE_FONT_STYLE_ITALIC
    static let alignmentLeading: UInt32 = 0              // DWRITE_TEXT_ALIGNMENT_LEADING
    static let alignmentTrailing: UInt32 = 1             // DWRITE_TEXT_ALIGNMENT_TRAILING
    static let alignmentCenter: UInt32 = 2               // DWRITE_TEXT_ALIGNMENT_CENTER
    static let readingRightToLeft: UInt32 = 1            // DWRITE_READING_DIRECTION_RIGHT_TO_LEFT
    static let wrappingWrap: UInt32 = 0                  // DWRITE_WORD_WRAPPING_WRAP
    static let wrappingNone: UInt32 = 1                  // DWRITE_WORD_WRAPPING_NO_WRAP
    static let wrappingEmergencyBreak: UInt32 = 2        // DWRITE_WORD_WRAPPING_EMERGENCY_BREAK
    static let lineSpacingDefault: UInt32 = 0            // DWRITE_LINE_SPACING_METHOD_DEFAULT
    static let lineSpacingUniform: UInt32 = 1            // DWRITE_LINE_SPACING_METHOD_UNIFORM
    static let trimmingNone: UInt32 = 0                  // DWRITE_TRIMMING_GRANULARITY_NONE
    static let trimmingCharacter: UInt32 = 1             // DWRITE_TRIMMING_GRANULARITY_CHARACTER
    /// DWRITE_FONT_FEATURE_TAG_TABULAR_FIGURES: 'tnum', first letter lowest.
    static let featureTabularFigures: UInt32 = 0x6D75_6E74

    // MARK: The factory

    private static let sharedFactory: Result<COMPointer<Factory>, COMError> = {
        typealias Create = @convention(c) (UInt32, UnsafePointer<IID>, UnsafeMutablePointer<UnsafeMutableRawPointer?>)
            -> HRESULT
        let name = wideString("dwrite.dll")
        guard let library = LoadLibraryW(name),
              let address = GetProcAddress(library, "DWriteCreateFactory") else {
            return .failure(COMError(result: HResult.fail, call: "LoadLibrary(dwrite.dll)"))
        }
        let create = unsafeBitCast(address, to: Create.self)
        // IID_IDWriteFactory, b859ee5a-d838-4b5b-a2e8-1adc7d93db48.
        var iid = IID(Data1: 0xB859_EE5A, Data2: 0xD838, Data3: 0x4B5B,
                      Data4: (0xA2, 0xE8, 0x1A, 0xDC, 0x7D, 0x93, 0xDB, 0x48))
        var result: UnsafeMutableRawPointer?
        let status = create(factoryShared, &iid, &result)
        guard status >= 0, let result else {
            return .failure(COMError(result: status < 0 ? status : HResult.pointer, call: "DWriteCreateFactory"))
        }
        return .success(COMPointer(owning: result))
    }()

    /// The process's shared DirectWrite factory. It and what it makes may be
    /// used from any thread.
    package static func factory() throws -> COMPointer<Factory> {
        try sharedFactory.get()
    }

    /// IID_IDWriteTextLayout1, 9064d822-80a7-465c-a986-df65f78b8feb.
    static let textLayout1 = IID(Data1: 0x9064_D822, Data2: 0x80A7, Data3: 0x465C,
                                 Data4: (0xA9, 0x86, 0xDF, 0x65, 0xF7, 0x8B, 0x8F, 0xEB))
}

// MARK: IDWriteFactory

extension COMPointer where Interface == DWrite.Factory {
    /// IDWriteFactory::GetSystemFontCollection, slot 3.
    func systemFontCollection() throws -> COMPointer<DWrite.FontCollection> {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<UnsafeMutableRawPointer?>, Int32)
            -> HRESULT
        return try comCreateRaw("IDWriteFactory::GetSystemFontCollection") { comMethod(raw, 3, Method.self)(raw, $0, 0) }
    }

    /// IDWriteFactory::CreateTextFormat, slot 15, from the system's fonts.
    func makeTextFormat(family: String, weight: Int, italic: Bool, size: Float, locale: String) throws
        -> COMPointer<DWrite.TextFormat> {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UnsafePointer<WCHAR>, UnsafeMutableRawPointer?,
                                           UInt32, UInt32, UInt32, Float, UnsafePointer<WCHAR>,
                                           UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> HRESULT
        let family = wideString(family), locale = wideString(locale)
        return try comCreateRaw("IDWriteFactory::CreateTextFormat") { out in
            comMethod(raw, 15, Method.self)(raw, family, nil, UInt32(weight),
                                            italic ? DWrite.fontStyleItalic : DWrite.fontStyleNormal,
                                            DWrite.fontStretchNormal, size, locale, out)
        }
    }

    /// IDWriteFactory::CreateTypography, slot 16.
    func makeTypography() throws -> COMPointer<DWrite.Typography> {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<UnsafeMutableRawPointer?>)
            -> HRESULT
        return try comCreateRaw("IDWriteFactory::CreateTypography") { comMethod(raw, 16, Method.self)(raw, $0) }
    }

    /// IDWriteFactory::CreateTextLayout, slot 18.
    func makeTextLayout(_ text: [WCHAR], format: COMPointer<DWrite.TextFormat>, maxWidth: Float, maxHeight: Float)
        throws -> COMPointer<DWrite.TextLayout> {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UnsafePointer<WCHAR>, UInt32, UnsafeMutableRawPointer,
                                           Float, Float, UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> HRESULT
        return try text.withUnsafeBufferPointer { buffer in
            try comCreateRaw("IDWriteFactory::CreateTextLayout") { out in
                comMethod(raw, 18, Method.self)(raw, buffer.baseAddress!, UInt32(buffer.count), format.raw, maxWidth,
                                                maxHeight, out)
            }
        }
    }

    /// IDWriteFactory::CreateEllipsisTrimmingSign, slot 20.
    func makeEllipsisTrimmingSign(_ format: COMPointer<DWrite.TextFormat>) throws -> COMPointer<DWrite.InlineObject> {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer,
                                           UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> HRESULT
        return try comCreateRaw("IDWriteFactory::CreateEllipsisTrimmingSign") {
            comMethod(raw, 20, Method.self)(raw, format.raw, $0)
        }
    }
}

extension COMPointer where Interface == DWrite.InlineObject {
    /// How much of a line the object takes: IDWriteInlineObject::GetMetrics,
    /// slot 4, which fills a DWRITE_INLINE_OBJECT_METRICS (three floats, the
    /// width first, and a BOOL).
    func width() throws -> Float {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer) -> HRESULT
        var metrics: (width: Float, height: Float, baseline: Float, supportsSideways: Int32) = (0, 0, 0, 0)
        try comCheck(comMethod(raw, 4, Method.self)(raw, &metrics), "IDWriteInlineObject::GetMetrics")
        return metrics.width
    }
}

// MARK: Fonts

extension COMPointer where Interface == DWrite.FontCollection {
    /// IDWriteFontCollection::FindFamilyName, slot 5: the family's index, or
    /// nil when no installed family has the name.
    func findFamily(_ name: String) throws -> UInt32? {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UnsafePointer<WCHAR>, UnsafeMutablePointer<UInt32>,
                                           UnsafeMutablePointer<Int32>) -> HRESULT
        var index: UInt32 = 0, exists: Int32 = 0
        try comCheck(comMethod(raw, 5, Method.self)(raw, wideString(name), &index, &exists),
                     "IDWriteFontCollection::FindFamilyName")
        return exists != 0 ? index : nil
    }

    /// IDWriteFontCollection::GetFontFamily, slot 4.
    func family(at index: UInt32) throws -> COMPointer<DWrite.FontFamily> {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UInt32, UnsafeMutablePointer<UnsafeMutableRawPointer?>)
            -> HRESULT
        return try comCreateRaw("IDWriteFontCollection::GetFontFamily") { comMethod(raw, 4, Method.self)(raw, index, $0) }
    }
}

extension COMPointer where Interface == DWrite.FontFamily {
    /// IDWriteFontFamily::GetFirstMatchingFont, slot 7.
    func firstMatchingFont(weight: Int, italic: Bool) throws -> COMPointer<DWrite.Font> {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UInt32, UInt32, UInt32,
                                           UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> HRESULT
        return try comCreateRaw("IDWriteFontFamily::GetFirstMatchingFont") {
            comMethod(raw, 7, Method.self)(raw, UInt32(weight), DWrite.fontStretchNormal,
                                           italic ? DWrite.fontStyleItalic : DWrite.fontStyleNormal, $0)
        }
    }
}

extension COMPointer where Interface == DWrite.Font {
    /// IDWriteFont::GetMetrics, slot 11.
    func metrics() -> DWrite.FontMetrics {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer) -> Void
        var metrics = DWrite.FontMetrics()
        comMethod(raw, 11, Method.self)(raw, &metrics)
        return metrics
    }

    /// IDWriteFont::CreateFontFace, slot 13.
    func makeFace() throws -> COMPointer<DWrite.FontFace> {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<UnsafeMutableRawPointer?>)
            -> HRESULT
        return try comCreateRaw("IDWriteFont::CreateFontFace") { comMethod(raw, 13, Method.self)(raw, $0) }
    }
}

extension COMPointer where Interface == DWrite.FontFace {
    /// A copy of one of the font's OpenType tables, or nil when it has none
    /// by that tag: IDWriteFontFace::TryGetFontTable, slot 12, and
    /// ReleaseFontTable, slot 13.
    func table(_ tag: String) throws -> [UInt8]? {
        typealias Get = @convention(c) (UnsafeMutableRawPointer, UInt32, UnsafeMutablePointer<UnsafeRawPointer?>,
                                        UnsafeMutablePointer<UInt32>, UnsafeMutablePointer<UnsafeMutableRawPointer?>,
                                        UnsafeMutablePointer<Int32>) -> HRESULT
        typealias Release = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer?) -> Void
        // DWRITE_MAKE_OPENTYPE_TAG: the first letter in the lowest byte.
        let tag = tag.utf8.reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        var data: UnsafeRawPointer?, size: UInt32 = 0, context: UnsafeMutableRawPointer?, exists: Int32 = 0
        try comCheck(comMethod(raw, 12, Get.self)(raw, tag, &data, &size, &context, &exists),
                     "IDWriteFontFace::TryGetFontTable")
        guard exists != 0 else { return nil }
        defer { comMethod(raw, 13, Release.self)(raw, context) }
        guard let data else { return [] }
        return Array(UnsafeRawBufferPointer(start: data, count: Int(size)))
    }
}

extension COMPointer where Interface == DWrite.FontFace {
    /// IDWriteFontFace::GetGlyphIndices, slot 11: the glyph each character
    /// has by itself, 0 for one the font has none for.
    func glyphIndices(_ characters: [UInt32]) throws -> [UInt16] {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UnsafePointer<UInt32>, UInt32,
                                           UnsafeMutablePointer<UInt16>) -> HRESULT
        guard !characters.isEmpty else { return [] }
        var glyphs = [UInt16](repeating: 0, count: characters.count)
        try comCheck(comMethod(raw, 11, Method.self)(raw, characters, UInt32(characters.count), &glyphs),
                     "IDWriteFontFace::GetGlyphIndices")
        return glyphs
    }
}

// MARK: IDWriteTextFormat

extension COMPointer where Interface == DWrite.TextFormat {
    /// IDWriteTextFormat::SetTextAlignment, slot 3.
    func setTextAlignment(_ alignment: UInt32) throws {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UInt32) -> HRESULT
        try comCheck(comMethod(raw, 3, Method.self)(raw, alignment), "IDWriteTextFormat::SetTextAlignment")
    }

    /// IDWriteTextFormat::SetWordWrapping, slot 5.
    func setWordWrapping(_ wrapping: UInt32) throws {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UInt32) -> HRESULT
        try comCheck(comMethod(raw, 5, Method.self)(raw, wrapping), "IDWriteTextFormat::SetWordWrapping")
    }

    /// IDWriteTextFormat::SetReadingDirection, slot 6.
    func setReadingDirection(_ direction: UInt32) throws {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UInt32) -> HRESULT
        try comCheck(comMethod(raw, 6, Method.self)(raw, direction), "IDWriteTextFormat::SetReadingDirection")
    }
}

// MARK: IDWriteTextLayout

extension COMPointer where Interface == DWrite.TextLayout {
    /// IDWriteTextFormat::SetTrimming, slot 9.
    func setTrimming(_ trimming: DWrite.Trimming, sign: COMPointer<DWrite.InlineObject>?) throws {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UnsafeRawPointer, UnsafeMutableRawPointer?) -> HRESULT
        var trimming = trimming
        try comCheck(comMethod(raw, 9, Method.self)(raw, &trimming, sign?.raw), "IDWriteTextLayout::SetTrimming")
    }

    /// IDWriteTextFormat::SetLineSpacing, slot 10.
    func setLineSpacing(_ method: UInt32, height: Float, baseline: Float) throws {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UInt32, Float, Float) -> HRESULT
        try comCheck(comMethod(raw, 10, Method.self)(raw, method, height, baseline), "IDWriteTextLayout::SetLineSpacing")
    }

    /// IDWriteTextLayout::SetMaxWidth, slot 28.
    func setMaxWidth(_ width: Float) throws {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, Float) -> HRESULT
        try comCheck(comMethod(raw, 28, Method.self)(raw, width), "IDWriteTextLayout::SetMaxWidth")
    }

    /// IDWriteTextLayout::SetMaxHeight, slot 29.
    func setMaxHeight(_ height: Float) throws {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, Float) -> HRESULT
        try comCheck(comMethod(raw, 29, Method.self)(raw, height), "IDWriteTextLayout::SetMaxHeight")
    }

    /// IDWriteTextLayout::SetFontFamilyName, slot 31.
    func setFontFamily(_ family: String, start: Int, length: Int) throws {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UnsafePointer<WCHAR>, UInt64) -> HRESULT
        try comCheck(comMethod(raw, 31, Method.self)(raw, wideString(family), DWrite.range(start, length)),
                     "IDWriteTextLayout::SetFontFamilyName")
    }

    /// IDWriteTextLayout::SetFontWeight, slot 32.
    func setFontWeight(_ weight: Int, start: Int, length: Int) throws {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UInt32, UInt64) -> HRESULT
        try comCheck(comMethod(raw, 32, Method.self)(raw, UInt32(weight), DWrite.range(start, length)),
                     "IDWriteTextLayout::SetFontWeight")
    }

    /// IDWriteTextLayout::SetFontStyle, slot 33.
    func setFontStyle(italic: Bool, start: Int, length: Int) throws {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UInt32, UInt64) -> HRESULT
        try comCheck(comMethod(raw, 33, Method.self)(raw, italic ? DWrite.fontStyleItalic : DWrite.fontStyleNormal,
                                                     DWrite.range(start, length)), "IDWriteTextLayout::SetFontStyle")
    }

    /// IDWriteTextLayout::SetFontSize, slot 35.
    func setFontSize(_ size: Float, start: Int, length: Int) throws {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, Float, UInt64) -> HRESULT
        try comCheck(comMethod(raw, 35, Method.self)(raw, size, DWrite.range(start, length)),
                     "IDWriteTextLayout::SetFontSize")
    }

    /// IDWriteTextLayout::SetUnderline, slot 36.
    func setUnderline(start: Int, length: Int) throws {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, Int32, UInt64) -> HRESULT
        try comCheck(comMethod(raw, 36, Method.self)(raw, 1, DWrite.range(start, length)),
                     "IDWriteTextLayout::SetUnderline")
    }

    /// IDWriteTextLayout::SetStrikethrough, slot 37.
    func setStrikethrough(start: Int, length: Int) throws {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, Int32, UInt64) -> HRESULT
        try comCheck(comMethod(raw, 37, Method.self)(raw, 1, DWrite.range(start, length)),
                     "IDWriteTextLayout::SetStrikethrough")
    }

    /// IDWriteTextLayout::SetDrawingEffect, slot 38: the brush a range is
    /// drawn with, or nil for the default.
    func setDrawingEffect(_ effect: UnsafeMutableRawPointer?, start: Int, length: Int) throws {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer?, UInt64) -> HRESULT
        try comCheck(comMethod(raw, 38, Method.self)(raw, effect, DWrite.range(start, length)),
                     "IDWriteTextLayout::SetDrawingEffect")
    }

    /// IDWriteTextLayout::SetTypography, slot 40.
    func setTypography(_ typography: COMPointer<DWrite.Typography>, start: Int, length: Int) throws {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, UInt64) -> HRESULT
        try comCheck(comMethod(raw, 40, Method.self)(raw, typography.raw, DWrite.range(start, length)),
                     "IDWriteTextLayout::SetTypography")
    }

    /// IDWriteTextLayout::GetLineMetrics, slot 59.
    func lineMetrics() throws -> [DWrite.LineMetrics] {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer?, UInt32,
                                           UnsafeMutablePointer<UInt32>) -> HRESULT
        var count: UInt32 = 0
        // Asked with no room, it says how many lines there are.
        _ = comMethod(raw, 59, Method.self)(raw, nil, 0, &count)
        guard count > 0 else { return [] }
        var lines = [DWrite.LineMetrics](repeating: DWrite.LineMetrics(), count: Int(count))
        try lines.withUnsafeMutableBytes {
            try comCheck(comMethod(raw, 59, Method.self)(raw, $0.baseAddress, count, &count),
                         "IDWriteTextLayout::GetLineMetrics")
        }
        return Array(lines.prefix(Int(count)))
    }

    /// IDWriteTextLayout::GetMetrics, slot 60.
    func metrics() throws -> DWrite.TextMetrics {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer) -> HRESULT
        var metrics = DWrite.TextMetrics()
        try comCheck(comMethod(raw, 60, Method.self)(raw, &metrics), "IDWriteTextLayout::GetMetrics")
        return metrics
    }

    /// IDWriteTextLayout::DetermineMinWidth, slot 63: the width of the
    /// widest piece of text the layout cannot break.
    func minimumWidth() throws -> Float {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<Float>) -> HRESULT
        var width: Float = 0
        try comCheck(comMethod(raw, 63, Method.self)(raw, &width), "IDWriteTextLayout::DetermineMinWidth")
        return width
    }

    /// IDWriteTextLayout::HitTestPoint, slot 64: the character at a point
    /// in the layout, whether the point is past its middle, and the
    /// character's box.
    func hitTest(x: Float, y: Float) throws -> (metrics: DWrite.HitTestMetrics, isTrailing: Bool) {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, Float, Float, UnsafeMutablePointer<Int32>,
                                           UnsafeMutablePointer<Int32>, UnsafeMutableRawPointer) -> HRESULT
        var trailing: Int32 = 0, inside: Int32 = 0
        var metrics = DWrite.HitTestMetrics()
        try comCheck(comMethod(raw, 64, Method.self)(raw, x, y, &trailing, &inside, &metrics),
                     "IDWriteTextLayout::HitTestPoint")
        return (metrics, trailing != 0)
    }

    /// IDWriteTextLayout::HitTestTextPosition, slot 65: where the caret is
    /// at the leading or the trailing edge of a character.
    func caret(at position: Int, trailing: Bool) throws -> (x: Float, y: Float) {
        let (x, y, _) = try hitTest(position: position, trailing: trailing)
        return (x, y)
    }

    /// The box of the character at a position, or of the characters it
    /// shares one with, and its level: IDWriteTextLayout::HitTestTextPosition.
    func box(at position: Int) throws -> DWrite.HitTestMetrics {
        try hitTest(position: position, trailing: false).metrics
    }

    private func hitTest(position: Int, trailing: Bool) throws -> (x: Float, y: Float, metrics: DWrite.HitTestMetrics) {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UInt32, Int32, UnsafeMutablePointer<Float>,
                                           UnsafeMutablePointer<Float>, UnsafeMutableRawPointer) -> HRESULT
        var x: Float = 0, y: Float = 0
        var metrics = DWrite.HitTestMetrics()
        try comCheck(comMethod(raw, 65, Method.self)(raw, UInt32(position), trailing ? 1 : 0, &x, &y, &metrics),
                     "IDWriteTextLayout::HitTestTextPosition")
        return (x, y, metrics)
    }

    /// Whether an ellipsis is shown in place of a character.
    func isTrimmed(at position: Int) throws -> Bool {
        try hitTest(position: position, trailing: false).metrics.isTrimmed != 0
    }

    /// IDWriteTextLayout::HitTestTextRange, slot 66, at the layout's origin.
    func hitTest(start: Int, length: Int) throws -> [DWrite.HitTestMetrics] {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UInt32, UInt32, Float, Float, UnsafeMutableRawPointer?,
                                           UInt32, UnsafeMutablePointer<UInt32>) -> HRESULT
        var count: UInt32 = 0
        _ = comMethod(raw, 66, Method.self)(raw, UInt32(start), UInt32(length), 0, 0, nil, 0, &count)
        guard count > 0 else { return [] }
        var ranges = [DWrite.HitTestMetrics](repeating: DWrite.HitTestMetrics(), count: Int(count))
        try ranges.withUnsafeMutableBytes {
            try comCheck(comMethod(raw, 66, Method.self)(raw, UInt32(start), UInt32(length), 0, 0, $0.baseAddress, count,
                                                         &count), "IDWriteTextLayout::HitTestTextRange")
        }
        return Array(ranges.prefix(Int(count)))
    }

    /// IDWriteTextLayout1::SetCharacterSpacing, slot 69, when the layout
    /// has that interface (Windows 8.1 and later).
    func setCharacterSpacing(trailing: Float, start: Int, length: Int) throws {
        guard let layout1: COMPointer<DWrite.TextLayout> = query(DWrite.textLayout1) else { return }
        try layout1.setCharacterSpacing1(trailing: trailing, start: start, length: length)
    }

    /// SetCharacterSpacing on a pointer that is already the layout's
    /// IDWriteTextLayout1, which `asLayout1()` gives.
    func setCharacterSpacing1(trailing: Float, start: Int, length: Int) throws {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, Float, Float, Float, UInt64) -> HRESULT
        try comCheck(comMethod(raw, 69, Method.self)(raw, 0, trailing, 0, DWrite.range(start, length)),
                     "IDWriteTextLayout1::SetCharacterSpacing")
    }

    /// The layout's IDWriteTextLayout1 interface, when it has one.
    func asLayout1() -> COMPointer<DWrite.TextLayout>? {
        query(DWrite.textLayout1)
    }
}

extension COMPointer where Interface == DWrite.Typography {
    /// IDWriteTypography::AddFontFeature, slot 3.
    func addFeature(_ tag: UInt32, parameter: UInt32 = 1) throws {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UInt64) -> HRESULT
        try comCheck(comMethod(raw, 3, Method.self)(raw, UInt64(tag) | UInt64(parameter) << 32),
                     "IDWriteTypography::AddFontFeature")
    }
}

// MARK: Drawing text with Direct2D

extension COMPointer where Interface == D2D.RenderTarget {
    /// ID2D1RenderTarget::DrawTextLayout, slot 28: the layout's top-left
    /// corner at `origin`, in `brush` where no range says otherwise.
    func draw(_ layout: COMPointer<DWrite.TextLayout>, at origin: D2D1_POINT_2F, brush: COMPointer<D2D.SolidColorBrush>,
              options: UInt32) {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, D2D1_POINT_2F, UnsafeMutableRawPointer,
                                           UnsafeMutableRawPointer, UInt32) -> Void
        comMethod(raw, 28, Method.self)(raw, origin, layout.raw, brush.raw, options)
    }

    /// ID2D1RenderTarget::SetTextAntialiasMode, slot 34.
    func setTextAntialiasMode(_ mode: UInt32) {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UInt32) -> Void
        comMethod(raw, 34, Method.self)(raw, mode)
    }
}

extension D2D {
    static let textAntialiasGrayscale: UInt32 = 2       // D2D1_TEXT_ANTIALIAS_MODE_GRAYSCALE
    static let textAntialiasAliased: UInt32 = 3         // D2D1_TEXT_ANTIALIAS_MODE_ALIASED
    static let drawTextNone: UInt32 = 0                 // D2D1_DRAW_TEXT_OPTIONS_NONE
    static let drawTextEnableColorFont: UInt32 = 4      // D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT
}
