// The ICU that is part of Windows, for the direction a paragraph runs in,
// which DirectWrite asks for and does not work out. Its header is in no module
// of the toolchain's WinSDK, so its functions are looked up at run time: in
// icu.dll, or icuuc.dll before Windows 10 version 1903.

import WinSDK

/// ICU's bidirectional functions, from ubidi.h.
struct ICUBidi {
    private typealias Open = @convention(c) () -> UnsafeMutableRawPointer?
    private typealias Close = @convention(c) (UnsafeMutableRawPointer) -> Void
    private typealias SetParagraph = @convention(c) (UnsafeMutableRawPointer, UnsafePointer<WCHAR>?, Int32, UInt8,
                                                     UnsafeMutablePointer<UInt8>?, UnsafeMutablePointer<Int32>) -> Void
    private typealias ParagraphLevel = @convention(c) (UnsafeRawPointer) -> UInt8

    /// UBIDI_DEFAULT_LTR: by the first strong letter, or else left to right.
    private static let defaultLeftToRight: UInt8 = 0xFE

    private let open: Open
    private let close: Close
    private let setParagraph: SetParagraph
    private let paragraphLevel: ParagraphLevel

    static let shared: Result<ICUBidi, COMError> = {
        for name in ["icu.dll", "icuuc.dll"] {
            guard let library = LoadLibraryW(wideString(name)), let open = GetProcAddress(library, "ubidi_open"),
                  let close = GetProcAddress(library, "ubidi_close"),
                  let setParagraph = GetProcAddress(library, "ubidi_setPara"),
                  let paragraphLevel = GetProcAddress(library, "ubidi_getParaLevel") else { continue }
            return .success(ICUBidi(open: unsafeBitCast(open, to: Open.self), close: unsafeBitCast(close, to: Close.self),
                                    setParagraph: unsafeBitCast(setParagraph, to: SetParagraph.self),
                                    paragraphLevel: unsafeBitCast(paragraphLevel, to: ParagraphLevel.self)))
        }
        return .failure(COMError(result: HResult.fail, call: "LoadLibrary(icu.dll)"))
    }()

    /// Whether a paragraph runs from right to left by its first strong
    /// letter, outside isolates (rules P2 and P3 of the Unicode
    /// Bidirectional Algorithm); from left to right when it has none.
    func runsRightToLeft(_ text: [WCHAR]) throws -> Bool {
        guard let object = open() else { throw COMError(result: HResult.fail, call: "ubidi_open") }
        defer { close(object) }
        // A UErrorCode: an error above zero, a warning below it.
        var status: Int32 = 0
        text.withUnsafeBufferPointer {
            setParagraph(object, $0.baseAddress, Int32($0.count), ICUBidi.defaultLeftToRight, nil, &status)
        }
        guard status <= 0 else { throw COMError(result: HRESULT(status), call: "ubidi_setPara") }
        return paragraphLevel(object) & 1 == 1
    }
}
