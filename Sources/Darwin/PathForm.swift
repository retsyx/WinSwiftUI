// Paths in a Mac app's form: Docs/path-form.md.
//
// On a Mac every absolute path starts with `/`, and Mac code relies on it.
// Every absolute path the shim gives app code is therefore written
// `/C:/Users/me/...`: the drive letter kept, forward slashes. That is a file
// URL's own path (`file:///C:/Users/me/...`). A UNC path is
// `//server/share/...`, which starts with `/` already.
//
// The two functions here are the whole of the conversion, in both
// directions. They live in this module, the lowest that handles paths,
// because its own calls need them; FoundationCompat re-exports this module,
// so the rest of the general layer uses the same two. Everything in
// `Sources/` that hands a path string to Win32 or to another program goes
// through `_wsuWin32Path`; everything that gives a path to app code in a
// Mac app's form goes through `_wsuMacPath`. Not Apple API.

/// The path in the form Win32 and a Windows program take.
///
/// A path in a Mac app's form loses its first slash: `/C:/Users/me` becomes
/// `C:/Users/me`, and `/C:\Users\me` becomes `C:\Users\me`. A string that is
/// exactly `/C:` names the drive, and becomes its root, `C:/`, as Windows
/// Foundation reads it (`URL(fileURLWithPath: "/C:").path` is `C:/`); `C:`
/// alone would be the drive's current directory. The letter is one ASCII
/// letter. Nothing else is changed: such a string cannot be a Windows path in
/// any other reading, because `:` cannot appear in a file's name.
public func _wsuWin32Path(_ path: String) -> String {
    let head = Array(path.utf8.prefix(4))
    guard head.count >= 3, head[0] == slash, isASCIILetter(head[1]), head[2] == colon else { return path }
    if head.count == 3 { return String(path.dropFirst()) + "/" }
    guard head[3] == slash || head[3] == backslash else { return path }
    return String(path.dropFirst())
}

/// A text with every path in a Mac app's form that it holds in the form a
/// Windows program takes: what the launcher passes a child for each argument
/// and environment value (Docs/path-form.md, "A child process is a Windows
/// program").
///
/// A path is recognised where it is embedded, not only as the whole text:
/// an occurrence of `/X:` (X one ASCII letter) followed by `/`, `\` or the
/// end of the text, whose `/` is at the start of the text or follows
/// whitespace, `"`, `'`, `=`, `,`, `(`, `[`, `{` or `:`. That occurrence
/// loses its `/`; at the end of the text it becomes `X:/`, the drive's root,
/// as `_wsuWin32Path` reads it. The separator after the drive is the path's
/// own, and does not start another (`/C:/a:/D:/b` is `C:/a:D:/b`, not
/// `C:a:D:/b`). JSON's escaped slash counts as a slash: `\/X:`
/// followed by `\/` loses its `\/` under the same condition on what comes
/// before the `\`. A `/` that follows a letter, a digit or another `/` is
/// left alone, so `file:///C:/x` and `http://host/C:/x` are not changed.
/// Nothing else in the text is changed.
public func _wsuWin32Text(_ text: String) -> String {
    let units = Array(text.utf8)
    guard units.contains(colon) else { return text }
    var result: [UInt8] = []
    result.reserveCapacity(units.count)
    var index = 0
    var changed = false
    while index < units.count {
        // A slash, written plainly or as JSON's escape `\/`.
        let width: Int
        if units[index] == slash {
            width = 1
        } else if units[index] == backslash, index + 1 < units.count, units[index + 1] == slash {
            width = 2
        } else {
            result.append(units[index])
            index += 1
            continue
        }
        let letter = index + width, after = index + width + 2
        if after <= units.count, isASCIILetter(units[letter]), units[letter + 1] == colon,
           after == units.count || isPathSeparator(units[after]),
           index == 0 || startsAPath(after: units[index - 1]) {
            result.append(units[letter])
            result.append(colon)
            changed = true
            guard after < units.count else {
                result.append(slash)
                break
            }
            // The path's own separator goes with it: after the drive's colon it
            // would otherwise read as the start of another (`/C:/a:/D:/b`).
            let separator = units[after] == backslash && after + 1 < units.count && units[after + 1] == slash ? 2 : 1
            result.append(contentsOf: units[after..<(after + separator)])
            index = after + separator
            continue
        }
        result.append(contentsOf: units[index..<(index + width)])
        index += width
    }
    return changed ? String(decoding: result, as: UTF8.self) : text
}

/// Whether a path in a Mac app's form may begin after this byte, inside a
/// longer text: whitespace, or a character that opens or separates a value.
private func startsAPath(after unit: UInt8) -> Bool {
    switch unit {
    case 0x20, 0x09, 0x0A, 0x0B, 0x0C, 0x0D: return true
    case UInt8(ascii: "\""), UInt8(ascii: "'"), UInt8(ascii: "="), UInt8(ascii: ","), UInt8(ascii: "("),
         UInt8(ascii: "["), UInt8(ascii: "{"), UInt8(ascii: ":"): return true
    default: return false
    }
}

/// The path in a Mac app's form, if it is an absolute drive or UNC path.
///
/// `C:\Users\me` and `C:/Users/me` become `/C:/Users/me`; `/C:\Users\me`
/// becomes `/C:/Users/me`; `\\server\share\x` becomes `//server/share/x`.
/// Separators are forward slashes and the drive letter keeps its case.
/// Anything else is returned as it is: a relative path; `C:` and `C:name`,
/// which are relative to the drive's current directory; a path in the Mac
/// form already; a Mac location such as `/usr/bin`; and a device name
/// (`\\?\...`, `\\.\pipe\...`), which is not a file's path.
public func _wsuMacPath(_ path: String) -> String {
    let head = Array(path.utf8.prefix(4))
    // `C:\...` or `C:/...`.
    if head.count >= 3, isASCIILetter(head[0]), head[1] == colon, isPathSeparator(head[2]) {
        return "/" + forwardSlashes(path)
    }
    // `/C:\...`: the Mac form, with Windows separators after the drive.
    if head.count >= 4, head[0] == slash, isASCIILetter(head[1]), head[2] == colon, isPathSeparator(head[3]) {
        return forwardSlashes(path)
    }
    // `\\server\share`, but not a device name.
    if head.count >= 3, head[0] == backslash, head[1] == backslash, head[2] != UInt8(ascii: "?"), head[2] != UInt8(ascii: ".") {
        return forwardSlashes(path)
    }
    return path
}

private let slash = UInt8(ascii: "/"), backslash = UInt8(ascii: "\\"), colon = UInt8(ascii: ":")

private func isASCIILetter(_ unit: UInt8) -> Bool {
    (unit >= UInt8(ascii: "a") && unit <= UInt8(ascii: "z")) || (unit >= UInt8(ascii: "A") && unit <= UInt8(ascii: "Z"))
}

private func isPathSeparator(_ unit: UInt8) -> Bool {
    unit == slash || unit == backslash
}

private func forwardSlashes(_ path: String) -> String {
    guard path.utf8.contains(backslash) else { return path }
    return String(decoding: path.utf8.map { $0 == backslash ? slash : $0 }, as: UTF8.self)
}
