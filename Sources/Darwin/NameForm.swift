// Names Windows refuses: Docs/path-form.md, "Names Windows refuses".
//
// A Mac's file name may hold any character but `/`. Windows refuses `"`,
// `*`, `?`, `<`, `>`, `|`, `\`, `:` and the control characters 1 to 31 in a
// name, drops the dots and spaces at a name's end, reads `a:b` as a stream
// `b` of a file `a`, and takes some names for devices (`NUL`). A Mac app
// names files after what its user typed, a design's title or a part's name,
// so such names are ordinary to it: `3" bracket.lad`, `Lid?.step`.
//
// So a name crosses into Windows with each such character written as another
// that looks like it, and comes back with the original: the app always sees
// its own name, and Explorer shows one that reads the same.
//
//     "  U+02BA  modifier letter double prime       <  U+02C2  modifier letter left arrowhead
//     *  U+2217  asterisk operator                  >  U+02C3  modifier letter right arrowhead
//     ?  U+097D  Devanagari letter glottal stop     |  U+239C  left parenthesis extension
//     \  U+29F5  reverse solidus operator           :  U+A789  modifier letter colon
//     U+0001 to U+001F  U+2401 to U+241F, the control pictures
//     a name's last `.`  U+2024  one dot leader     a name's last space  U+2004  three-per-em space
//
// Each was chosen from a picture of the candidates drawn with Segoe UI and
// the fonts GDI falls back to, which is what Explorer draws names with: it
// reads as the original at its size and in its place. None is a fullwidth or
// CJK form, which real names hold; each is unchanged by NFC, NFD and the case
// mappings, and was made on NTFS, listed back the same and found again in
// upper case. `?` has no look-alike with a dot outside those forms, so it is
// the dotless one of them that nobody types.
//
// One to one. A name that really holds one of those characters is written
// with U+2060 WORD JOINER before it, which shows nothing; and the joiners a
// name really holds before such a character, or before a forbidden one, are
// doubled. Every Mac name has one written name and every name Windows takes
// is the written form of one Mac name:
//
//     a:b        a꞉b            a:b is the only name written so
//     a꞉b        a<joiner>꞉b    the look-alike itself
//     a<joiner>:b    a<joiner><joiner>꞉b
//
// A device. A name this Windows takes for a device (`NUL` on Windows 11;
// `CON.txt` and the like besides on Windows 10) is written with a joiner
// before it, and one that really begins with joiners before such a name has
// those doubled first. Windows is asked, not a list: `GetFullPathNameW`
// answers `\\.\NUL` for a device's name, after a test of the name's first
// letters that nearly every name fails.
//
// Which strings hold Mac names. A path in a Mac app's form, which starts
// with `/`, and a relative path: only `/` separates there, and `\` and `:`
// are part of a name (the drive of `/C:/...` keeps its colon, and `.` and
// `..` are not names). `X:\...`, `\...` and `.\...` are Windows' own: they
// hold the names Windows gave, and are never touched. `X:/...` is Windows
// Foundation's spelling of a file URL's path, which the layer's own code
// holds: what Windows forbids is replaced there too, since no name Windows
// gave holds it, but `\` separates and a look-alike is left as it is, since
// such a path may as well hold names Windows gave.
//
// A path whose names were rewritten comes out in one of Windows' own forms,
// so that a second pass leaves it alone.
//
// Not Apple API.

import WinSDK

// MARK: The characters

private let joiner: UInt32 = 0x2060
private let lastDot: UInt32 = 0x2024, lastSpace: UInt32 = 0x2004
private let dot = UInt8(ascii: "."), space = UInt8(ascii: " ")
private let slash = UInt8(ascii: "/"), backslash = UInt8(ascii: "\\"), colon = UInt8(ascii: ":")

/// The character written for one that Windows forbids anywhere in a name.
@inline(__always)
private func written(for scalar: UInt32) -> UInt32? {
    switch scalar {
    case 0x01...0x1F: return 0x2400 + scalar
    case 0x22: return 0x02BA
    case 0x2A: return 0x2217
    case 0x3A: return 0xA789
    case 0x3C: return 0x02C2
    case 0x3E: return 0x02C3
    case 0x3F: return 0x097D
    case 0x5C: return 0x29F5
    case 0x7C: return 0x239C
    default: return nil
    }
}

/// The forbidden character that a written one stands for.
@inline(__always)
private func forbidden(for scalar: UInt32) -> UInt32? {
    switch scalar {
    case 0x2401...0x241F: return scalar - 0x2400
    case 0x02BA: return 0x22
    case 0x2217: return 0x2A
    case 0xA789: return 0x3A
    case 0x02C2: return 0x3C
    case 0x02C3: return 0x3E
    case 0x097D: return 0x3F
    case 0x29F5: return 0x5C
    case 0x239C: return 0x7C
    default: return nil
    }
}

/// Whether the bytes at `index` begin one of the written characters or the
/// joiner, in UTF-8: the only characters beyond ASCII that a Mac name's
/// reading or writing looks at.
@inline(__always)
private func beginsWrittenCharacter(_ bytes: UnsafeBufferPointer<UInt8>, at index: Int) -> Bool {
    let count = bytes.count
    switch bytes[index] {
    case 0xCA: return index + 1 < count && bytes[index + 1] == 0xBA                               // U+02BA
    case 0xCB: return index + 1 < count && (bytes[index + 1] == 0x82 || bytes[index + 1] == 0x83) // U+02C2, U+02C3
    case 0xE0: return index + 2 < count && bytes[index + 1] == 0xA5 && bytes[index + 2] == 0xBD   // U+097D
    case 0xEA: return index + 2 < count && bytes[index + 1] == 0x9E && bytes[index + 2] == 0x89   // U+A789
    case 0xE2:
        guard index + 2 < count else { return false }
        let third = bytes[index + 2]
        switch bytes[index + 1] {
        case 0x80: return third == 0x84 || third == 0xA4            // U+2004, U+2024
        case 0x81: return third == 0xA0                             // U+2060
        case 0x88: return third == 0x97                             // U+2217
        case 0x8E: return third == 0x9C                             // U+239C
        case 0x90: return third >= 0x81 && third <= 0x9F            // U+2401 to U+241F
        case 0xA7: return third == 0xB5                             // U+29F5
        default: return false
        }
    default: return false
    }
}

@inline(__always)
private func isASCIILetter(_ unit: UInt8) -> Bool {
    (unit >= UInt8(ascii: "a") && unit <= UInt8(ascii: "z")) || (unit >= UInt8(ascii: "A") && unit <= UInt8(ascii: "Z"))
}

// MARK: Devices

/// Whether a name may be a device's by its first letters: `NUL`, `CON`,
/// `PRN`, `AUX`, `COM` or `LPT` with no letter after them, or the console's
/// and the clock's names with `$`. Nearly every name fails this, and only one
/// that passes is put to Windows.
private func mayBeDevice(_ name: ArraySlice<UInt32>) -> Bool {
    guard name.count >= 3 else { return false }
    func letter(_ offset: Int) -> UInt32 {
        let value = name[name.startIndex + offset]
        return value >= 0x41 && value <= 0x5A ? value + 32 : value
    }
    let first = letter(0), second = letter(1), third = letter(2)
    let key = first << 16 | second << 8 | third
    switch key {
    case 0x6E756C, 0x636F6E, 0x70726E, 0x617578, 0x636F6D, 0x6C7074:    // nul con prn aux com lpt
        guard name.count > 3 else { return true }
        let next = letter(3)
        if next >= 0x61 && next <= 0x7A {
            // `CONIN$` and `CONOUT$` alone go on with a letter.
            return key == 0x636F6E && (next == 0x69 || next == 0x6F) && name.contains(0x24)
        }
        return true
    case 0x636C6F: return name.contains(0x24)                            // clock$
    default: return false
    }
}

/// Whether this Windows takes a name for a device: its full path in a folder
/// is a device's (`\\.\NUL`), not a file's in the folder.
private func isDevice(_ name: ArraySlice<UInt32>) -> Bool {
    guard mayBeDevice(name) else { return false }
    var source: [WCHAR] = [0x43, 0x3A, 0x5C, 0x5F, 0x5C]    // `C:\_\`
    for value in name {
        guard value < 0x10000 else { return false }
        source.append(WCHAR(value))
    }
    source.append(0)
    var buffer = [WCHAR](repeating: 0, count: source.count + 16)
    let length = Int(GetFullPathNameW(source, DWORD(buffer.count), &buffer, nil))
    guard length >= 4, length < buffer.count else { return false }
    return buffer[0] == 0x5C && buffer[1] == 0x5C && buffer[2] == 0x2E && buffer[3] == 0x5C
}

// MARK: One name

/// How the names of a path are read.
private enum NameRule {
    /// A Mac app's: every rule above.
    case mac
    /// Windows Foundation's spelling of a path, which may hold a Mac app's
    /// names or Windows' own: what Windows forbids is replaced, and a
    /// look-alike or a joiner already there is left as it is.
    case either
}

/// Appends a name as Windows takes it. Returns whether the name was written
/// otherwise than it stands where Windows would have read the name itself as
/// another item's: a dot or a space at its end, or a device's name.
///
/// With `asItStands` those two are left as the name has them: the very name,
/// which an item made by a program that goes past Win32 may have.
private func appendWindowsName(
    _ name: ArraySlice<UInt32>, to output: inout [UInt32], rule: NameRule, asItStands: Bool
) -> Bool {
    // `.` and `..` are not names.
    if name.count <= 2, name.allSatisfy({ $0 == 0x2E }) {
        output.append(contentsOf: name)
        return false
    }
    let start = output.count
    var run = 0, reread = false
    let lastIndex = name.endIndex - 1
    for index in name.indices {
        let scalar = name[index]
        if scalar == joiner, rule == .mac {
            run += 1
            continue
        }
        var replaced = written(for: scalar)
        if replaced == nil, index == lastIndex, scalar == 0x2E || scalar == 0x20 {
            if asItStands {
                reread = true
            } else {
                replaced = scalar == 0x2E ? lastDot : lastSpace
                reread = true
            }
        }
        if let replaced {
            output.append(contentsOf: repeatElement(joiner, count: 2 * run))
            output.append(replaced)
        } else if rule == .mac, forbidden(for: scalar) != nil || (index == lastIndex && (scalar == lastDot || scalar == lastSpace)) {
            output.append(contentsOf: repeatElement(joiner, count: 2 * run + 1))
            output.append(scalar)
        } else {
            output.append(contentsOf: repeatElement(joiner, count: run))
            output.append(scalar)
        }
        run = 0
    }
    output.append(contentsOf: repeatElement(joiner, count: run))

    // A device's name, after the joiners the name begins with.
    var leading = 0
    while start + leading < output.count, output[start + leading] == joiner { leading += 1 }
    if rule == .either, leading > 0 { return reread }
    if isDevice(output[(start + leading)...]) {
        if !asItStands { output.insert(contentsOf: repeatElement(joiner, count: leading + 1), at: start) }
        reread = true
    }
    return reread
}

/// Appends a name Windows gave as the Mac app has it.
///
/// Two names Windows takes are the written form of no name: a one dot leader
/// alone, and one after a dot, would be `.` and `..`, which are not names.
/// They are given as they are.
private func appendMacName(_ written: ArraySlice<UInt32>, to output: inout [UInt32]) {
    let start = output.count
    defer {
        let count = output.count - start
        if count <= 2, count > 0, output[start...].allSatisfy({ $0 == 0x2E }) {
            output.removeSubrange(start...)
            output.append(contentsOf: written)
        }
    }
    var name = written
    // A device's name, written with a joiner before it.
    var leading = 0
    while leading < name.count, name[name.startIndex + leading] == joiner { leading += 1 }
    if leading % 2 == 1, isDevice(name.dropFirst(leading)) { name = name.dropFirst((leading + 1) / 2) }

    var run = 0
    let lastIndex = name.endIndex - 1
    for index in name.indices {
        let scalar = name[index]
        if scalar == joiner {
            run += 1
            continue
        }
        var original = forbidden(for: scalar)
        if original == nil, index == lastIndex {
            if scalar == lastDot { original = 0x2E } else if scalar == lastSpace { original = 0x20 }
        }
        if let original {
            if run % 2 == 0 {
                output.append(contentsOf: repeatElement(joiner, count: run / 2))
                output.append(original)
            } else {
                output.append(contentsOf: repeatElement(joiner, count: (run - 1) / 2))
                output.append(scalar)
            }
        } else {
            output.append(contentsOf: repeatElement(joiner, count: run))
            output.append(scalar)
        }
        run = 0
    }
    output.append(contentsOf: repeatElement(joiner, count: run))
}

private func text(_ scalars: [UInt32]) -> String {
    var view = String.UnicodeScalarView()
    view.reserveCapacity(scalars.count)
    for value in scalars { if let scalar = Unicode.Scalar(value) { view.append(scalar) } }
    return String(view)
}

/// Calls `body` with a string's UTF-8 bytes.
@inline(__always)
private func withBytes<Result>(of text: String, _ body: (UnsafeBufferPointer<UInt8>) -> Result) -> Result {
    if let result = text.utf8.withContiguousStorageIfAvailable(body) { return result }
    return Array(text.utf8).withUnsafeBufferPointer(body)
}

/// A Mac app's name for a file as Windows takes it: each character Windows
/// forbids written as the one that looks like it, and the rest of the rules
/// at the top of this file. The name is one component, with no `/`.
///
/// For a name that goes to Windows by itself: the name a save dialog
/// suggests, the name of a file a drag hands over.
///
/// Not Apple API.
public func _wsuWindowsName(_ name: String) -> String {
    let needs = withBytes(of: name) { bytes in needsRewriting(bytes, from: 0, rule: .mac, separates: false) }
    guard needs else { return name }
    var output: [UInt32] = []
    _ = appendWindowsName(name.unicodeScalars.map(\.value)[...], to: &output, rule: .mac, asItStands: false)
    return text(output)
}

/// A name Windows gave, as the Mac app has it: the inverse of
/// `_wsuWindowsName`. For every name that comes from a listing, a dialog, a
/// drop or another program.
///
/// Not Apple API.
public func _wsuMacName(_ name: String) -> String {
    let holds = withBytes(of: name) { holdsWrittenCharacter($0) }
    guard holds else { return name }
    var output: [UInt32] = []
    appendMacName(name.unicodeScalars.map(\.value)[...], to: &output)
    return text(output)
}

// MARK: A path's names, into Windows

/// Which rule a path's names are read by, and where its first name begins;
/// nil for a path in one of Windows' own forms, whose names are Windows'.
private func nameRule(of bytes: UnsafeBufferPointer<UInt8>, ofURL: Bool = false) -> (rule: NameRule, start: Int)? {
    let count = bytes.count
    guard count > 0 else { return nil }
    let first = bytes[0]
    // `\x`, `\\server\share`, `\\?\...`, `\\.\...`.
    if first == backslash { return nil }
    if count >= 2, bytes[1] == colon, isASCIILetter(first) {
        // `X:` and `X:\...` are Windows' own; `X:/...` is Foundation's
        // spelling; `X:name` is a name, which Windows would read against the
        // drive's current directory, and nobody means that.
        if count == 2 || bytes[2] == backslash { return nil }
        // The path of a URL the app holds has the app's names and no others.
        return bytes[2] == slash ? (ofURL ? .mac : .either, 3) : (.mac, 0)
    }
    if first == slash {
        // `/X:` and `/X:\...` are the drive, in Windows' own form after it.
        if count >= 3, bytes[2] == colon, isASCIILetter(bytes[1]) {
            if count == 3 || bytes[3] == backslash { return nil }
            if bytes[3] == slash { return (.mac, 4) }
        }
        return (.mac, 1)
    }
    // `.\x` and `..\x`: Windows' own relative path.
    if first == dot {
        if count >= 2, bytes[1] == backslash { return nil }
        if count >= 3, bytes[1] == dot, bytes[2] == backslash { return nil }
    }
    return (.mac, 0)
}

/// What each byte may mean to a name, for one look per byte: 1, what Windows
/// forbids anywhere; 2, `/`; 3, `\`; 4, the first byte of a written character
/// or of the joiner; 0, nothing.
private let byteKinds: UnsafePointer<UInt8> = {
    let kinds = UnsafeMutablePointer<UInt8>.allocate(capacity: 256)
    kinds.initialize(repeating: 0, count: 256)
    for byte in 0x01...0x1F { kinds[byte] = 1 }
    for byte in [0x22, 0x2A, 0x3A, 0x3C, 0x3E, 0x3F, 0x7C] { kinds[byte] = 1 }
    kinds[0x2F] = 2
    kinds[0x5C] = 3
    for byte in [0xCA, 0xCB, 0xE0, 0xE2, 0xEA] { kinds[byte] = 4 }
    return UnsafePointer(kinds)
}()

/// Whether any name from `start` on is written otherwise than it stands.
/// One pass over the bytes, which is all a path costs whose names need
/// nothing.
private func needsRewriting(_ bytes: UnsafeBufferPointer<UInt8>, from start: Int, rule: NameRule, separates: Bool = true) -> Bool {
    guard let base = bytes.baseAddress else { return false }
    let count = bytes.count, kinds = byteKinds
    /// Whether the name that ends before `end` is one Windows would read otherwise.
    @inline(__always) func endsOddly(_ nameStart: Int, _ end: Int) -> Bool {
        let length = end - nameStart
        guard length > 0 else { return false }
        let last = base[end - 1]
        if last == space { return true }
        if last == dot, !(length == 1 || (length == 2 && base[nameStart] == dot)) { return true }
        return length >= 3 && mayBeDevice(bytes, at: nameStart, length: length)
    }
    var nameStart = start
    var index = start
    while index < count {
        let kind = kinds[Int(base[index])]
        if kind != 0 {
            switch kind {
            case 1:
                return true
            case 2:
                if separates {
                    if endsOddly(nameStart, index) { return true }
                    nameStart = index + 1
                }
            case 3:
                if rule == .mac || !separates { return true }
                if endsOddly(nameStart, index) { return true }
                nameStart = index + 1
            default:
                if rule == .mac, beginsWrittenCharacter(bytes, at: index) { return true }
            }
        }
        index += 1
    }
    return endsOddly(nameStart, count)
}

/// Whether any byte from `start` on begins a written character or the joiner.
private func holdsWrittenCharacter(_ bytes: UnsafeBufferPointer<UInt8>, from start: Int = 0) -> Bool {
    guard let base = bytes.baseAddress else { return false }
    let kinds = byteKinds
    var index = start
    while index < bytes.count {
        if kinds[Int(base[index])] == 4, beginsWrittenCharacter(bytes, at: index) { return true }
        index += 1
    }
    return false
}

/// `mayBeDevice` for a name's bytes: the first three letters of a device's
/// name in either case, with no letter after them unless the name holds `$`.
@inline(__always)
private func mayBeDevice(_ bytes: UnsafeBufferPointer<UInt8>, at index: Int, length: Int) -> Bool {
    let key = UInt32(bytes[index] | 0x20) << 16 | UInt32(bytes[index + 1] | 0x20) << 8 | UInt32(bytes[index + 2] | 0x20)
    switch key {
    case 0x6E756C, 0x636F6E, 0x70726E, 0x617578, 0x636F6D, 0x6C7074, 0x636C6F:
        guard length > 3 else { return key != 0x636C6F }
        guard key == 0x636C6F || isASCIILetter(bytes[index + 3]) else { return true }
        return (index..<(index + length)).contains { bytes[$0] == 0x24 }
    default:
        return false
    }
}

/// A path with its names as Windows takes them, and whether a name was
/// written otherwise where Windows would have read the name itself as
/// another item's (`appendWindowsName`); nil for a path that stays as it is.
///
/// The result is in one of Windows' own forms: `X:/...` for `/X:/...`,
/// backslashes for any other absolute path, and `.\...` for a relative one.
///
/// With `ofURL` the path is a file URL's as Windows Foundation gives it,
/// `X:/...`, whose names are the app's: only `/` separates them.
internal func windowsNames(in path: String, asItStands: Bool = false, ofURL: Bool = false) -> (path: String, reread: Bool)? {
    let found: (rule: NameRule, start: Int)? = withBytes(of: path) { bytes in
        guard let found = nameRule(of: bytes, ofURL: ofURL), needsRewriting(bytes, from: found.start, rule: found.rule) else { return nil }
        return found
    }
    guard let found else { return nil }
    let units = Array(path.utf8)
    var output: [UInt32] = []
    var reread = false, changed = false
    // What comes before the first name.
    let windowsSeparator: UInt32 = 0x5C
    var separator: UInt32 = 0x2F
    switch found.start {
    case 3:
        // `X:/`.
        for unit in units[..<3] { output.append(UInt32(unit)) }
    case 4:
        // `/X:/`: the drive, without its slash.
        output.append(UInt32(units[1])); output.append(0x3A); output.append(0x2F)
    case 1:
        output.append(windowsSeparator)
        separator = windowsSeparator
    default:
        output.append(0x2E); output.append(windowsSeparator)
        separator = windowsSeparator
    }
    var index = found.start
    var nameStart = index
    func flush(upTo end: Int) {
        guard end > nameStart else { return }
        let name = String(decoding: units[nameStart..<end], as: UTF8.self).unicodeScalars.map(\.value)
        let before = output.count
        if appendWindowsName(name[...], to: &output, rule: found.rule, asItStands: asItStands) { reread = true }
        if !changed, output.count - before != name.count || !output[before...].elementsEqual(name) { changed = true }
    }
    while index < units.count {
        let unit = units[index]
        if unit == slash || (found.rule == .either && unit == backslash) {
            flush(upTo: index)
            output.append(found.rule == .either ? UInt32(unit) : separator)
            nameStart = index + 1
        }
        index += 1
    }
    flush(upTo: units.count)
    guard changed else { return reread ? (path, true) : nil }
    return (text(output), reread)
}

/// A path with its names as Windows takes them, and nothing else about it
/// changed but its form (`windowsNames(in:)`): for a path that goes on to
/// `_wsuWin32Path`'s other rules or to Windows Foundation.
///
/// Not Apple API.
public func _wsuWindowsNames(inPath path: String) -> String {
    windowsNames(in: path)?.path ?? path
}

/// The path of a file URL the app holds, as Windows Foundation gives it
/// (`C:/Users/me/a:b`), with its names as Windows takes them, or nil when
/// they are so already: nearly always, at the cost of one pass over the
/// path. Only `/` separates in a URL's path, so a `\` is part of a name.
///
/// Not Apple API.
public func _wsuWindowsNames(inURLPath path: String) -> String? {
    windowsNames(in: path, ofURL: true)?.path
}

/// Whether a `\` in a path is part of a name: the path holds one, and is in
/// a Mac app's form or relative. In `X:\...`, `X:/...` and the other forms
/// Windows gives, a `\` separates.
///
/// Not Apple API.
public func _wsuBackslashIsInAName(_ path: String) -> Bool {
    withBytes(of: path) { bytes in
        guard bytes.contains(backslash), let found = nameRule(of: bytes) else { return false }
        return found.rule == .mac
    }
}

/// Whether a text holds any of the characters a name is written with in
/// place of those Windows forbids, or the joiner: whether reading its names
/// back could change it.
///
/// Not Apple API.
public func _wsuHoldsWrittenNames(_ text: String) -> Bool {
    withBytes(of: text) { holdsWrittenCharacter($0) }
}

// MARK: Names Windows gave, in a path

/// A path Windows gave, separated by `/`, with its names as the Mac app has
/// them. `from` is where the first name begins.
internal func macNames(inSlashedPath path: String, from start: Int = 0) -> String {
    let holds = withBytes(of: path) { holdsWrittenCharacter($0, from: start) }
    guard holds else { return path }
    let units = Array(path.utf8)
    var output: [UInt32] = []
    for unit in units[..<start] { output.append(UInt32(unit)) }
    var nameStart = start
    func flush(upTo end: Int) {
        guard end > nameStart else { return }
        let name = String(decoding: units[nameStart..<end], as: UTF8.self).unicodeScalars.map(\.value)
        appendMacName(name[...], to: &output)
    }
    for index in start..<units.count where units[index] == slash {
        flush(upTo: index)
        output.append(0x2F)
        nameStart = index + 1
    }
    flush(upTo: units.count)
    return text(output)
}

/// A relative path another Windows program or Windows itself gave, in a Mac
/// app's form: separated by `/` wherever it had `\`, with its names as the
/// Mac app has them. `Sources\App\x.swift` is `Sources/App/x.swift`.
///
/// For the place where such a path comes in and is known to be one: a
/// listing's relative paths, a link's destination, a path in another
/// program's answer. A relative path the app holds is never read this way.
///
/// Not Apple API.
public func _wsuMacNames(inRelativePath path: String) -> String {
    let slashed = path.utf8.contains(backslash)
        ? String(decoding: path.utf8.map { $0 == backslash ? slash : $0 }, as: UTF8.self) : path
    return macNames(inSlashedPath: slashed)
}
