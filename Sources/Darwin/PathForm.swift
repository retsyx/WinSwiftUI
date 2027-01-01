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
//
// A Mac's shared temporary folder, `/tmp`, is the third: a path inside it is
// a path inside the user's temporary folder here (Docs/path-form.md, "A
// Mac's /tmp"). It is converted where a path reaches the file system or
// another program, and nowhere else, as a symbolic link is followed there on
// a Mac and not before. A path in one of a Mac's own applications,
// `/System/Applications/TextEdit.app`, names the bundle of the Windows
// program that plays its part, converted at the same places
// (Docs/applications.md, "A Mac's applications").

import WinSDK

/// The path in the form Win32 and a Windows program take.
///
/// A path in a Mac app's form loses its first slash (`_wsuWin32DrivePath`),
/// a path in a Mac's shared temporary folder, `/tmp/x`, is the same path in
/// the user's temporary folder (`_wsuTemporaryFolderPath(forMacPath:)`), and
/// a path in one of a Mac's applications is in the bundle that stands for it
/// (`_wsuMacApplicationPath(forMacPath:)`). A name that holds what Windows
/// refuses in one is written as Windows takes it (NameForm.swift). Nothing
/// else is changed.
public func _wsuWin32Path(_ path: String) -> String {
    win32Form(windowsNames(in: path)?.path ?? path)
}

/// `_wsuWin32Path` but for the names, which the caller has seen to.
internal func win32Form(_ path: String) -> String {
    _wsuTemporaryFolderPath(forMacPath: path) ?? _wsuMacApplicationPath(forMacPath: path) ?? _wsuWin32DrivePath(path)
}

/// A path in a Mac app's form without its first slash, and any other path as
/// it is: what `_wsuWin32Path` does to a drive path, for code that compares
/// paths as text and must keep `/tmp` as it is written.
///
/// `/C:/Users/me` becomes `C:/Users/me`, and `/C:\Users\me` becomes
/// `C:\Users\me`. A string that is exactly `/C:` names the drive, and becomes
/// its root, `C:/`, as Windows Foundation reads it
/// (`URL(fileURLWithPath: "/C:").path` is `C:/`); `C:` alone would be the
/// drive's current directory. The letter is one ASCII letter. Such a string
/// cannot be a Windows path in any other reading, because `:` cannot appear
/// in a file's name.
public func _wsuWin32DrivePath(_ path: String) -> String {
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
///
/// With `includingTemporaryFolder`, as the launcher asks for what it passes a
/// child, a path in a Mac's shared temporary folder is recognised too, under
/// a narrower condition: its `/` is the start of the text, or comes directly
/// after `=`. It is `/tmp`, `/private/tmp`, `/var/tmp` or `/private/var/tmp`
/// (with JSON's escaped slashes, `\/tmp`, alike), followed by a slash, the
/// end of the text, whitespace, a quote, `,`, `;`, `:`, `)`, `]` or `}`. The
/// folder's name is replaced by the user's temporary folder with forward
/// slashes (`_wsuMacTemporaryFolder(forText:)`), and the rest of the path is
/// kept: `/tmp/x` becomes `C:/Users/me/AppData/Local/Temp/x`, and
/// `--out=/tmp/x` becomes `--out=C:/Users/me/AppData/Local/Temp/x`. Anywhere
/// else in a text `/tmp` is left as written: after whitespace, a quote, a
/// colon, a bracket or a comma it is as likely a word of a message, a path on
/// another machine (`host:/tmp/x`) or part of an address, and converting it
/// there put the user's own folder, and so the user's name, into text meant
/// for somebody else. `/tmpx`, `/tmp.x`, `a/tmp/x` and `file:///tmp/x` are
/// not changed. Without `includingTemporaryFolder`, as an app adapter
/// converts the messages it writes to another program, `/tmp` is left as
/// written everywhere. Nothing else in the text is changed.
public func _wsuWin32Text(_ text: String, includingTemporaryFolder: Bool = false) -> String {
    if let whole = existingItemPath(text) { return whole }
    let units = Array(text.utf8)
    guard units.contains(colon) || (includingTemporaryFolder && units.contains(asciiT)) else { return text }
    var result: [UInt8] = []
    result.reserveCapacity(units.count)
    var index = 0
    var changed = false
    var temporaryFolder: [UInt8]?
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
        // A Mac's /tmp: only as the start of the text, or directly after `=`.
        if includingTemporaryFolder, index == 0 || units[index - 1] == equals,
           let end = temporaryFolderEnd(units, at: index, separatorWidth: width) {
            if temporaryFolder == nil { temporaryFolder = Array(_wsuMacTemporaryFolder(forText: true).utf8) }
            result.append(contentsOf: temporaryFolder!)
            changed = true
            index = end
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

/// A text that is, as a whole, the path of an item that is there, in a Mac
/// app's form with a drive and with names Windows takes written otherwise
/// (NameForm.swift): that path as Windows takes it, names and all, `X:/...`.
/// Nil for every other text.
///
/// Only the whole text, and only an item that is there: a path inside a
/// longer text does not say where it ends, and a text that begins with a
/// path and goes on, a command line, holds quotes and colons that are not a
/// name's. So a path to an item another program is to make keeps its names,
/// and that program is refused them, as before.
private func existingItemPath(_ text: String) -> String? {
    let head = Array(text.utf8.prefix(4))
    guard head.count == 4, head[0] == slash, isASCIILetter(head[1]), head[2] == colon, head[3] == slash,
          let named = windowsNames(in: text) else { return nil }
    let attributes = _wsuExtendedPath(named.path).withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
    return attributes == INVALID_FILE_ATTRIBUTES ? nil : named.path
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

// MARK: Paths past MAX_PATH

/// The path in the extended-length form, `\\?\C:\...` or
/// `\\?\UNC\server\share\...`, for the shim's own file calls to Win32 and
/// the native API. A Mac takes a path of up to 1024 characters; Win32 takes
/// 259 unless the machine's `LongPathsEnabled` is on, which on most machines
/// it is not, and the extended-length form is how a program reaches a longer
/// one without it (Docs/mac-file-semantics.md, "Long paths").
///
/// Win32 passes that form on to the file system unparsed, so the path is
/// first made what Windows would have made of it, by `GetFullPathNameW`:
/// `_wsuWin32Path` first (the Mac form, a Mac's `/tmp`), then separators
/// made backslashes, `.` and `..` resolved, a trailing dot or space of a
/// component dropped, and a relative or drive-relative path (`x`, `\x`,
/// `C:x`) made absolute against the current directory. A path already in
/// the extended form, a device name (`\\.\pipe\x`, `\\.\CON`) and an empty
/// path are returned as they are, and so is a path `GetFullPathNameW`
/// refuses, for the call to fail on as it would have.
///
/// **An item that is there under the very name given is the one named.**
/// What Windows makes of a name is not always the name: it drops a dot or a
/// space at a name's end, and takes `NUL` and its like for devices. The
/// file system itself keeps such names, a program can make them (by this
/// form, or the native API), and a Mac app that lists a folder and then
/// removes what it found, name by name, must reach each. So where a path
/// has a name Windows would rewrite, and an item of exactly that name
/// exists, the path is that item's, unrewritten; where none does, it is
/// what Windows makes of it, as before, which is also the file that
/// Foundation, which goes through Win32, made under the name. LAD removes a
/// build folder so, whatever the sandboxed program in it left.
///
/// Only for a call that opens, creates, renames or removes a file system
/// item by its path. Not for what a program is given (an argument, an
/// environment value, a working directory, a program's own path, a library
/// to load): another program cannot be relied on to read the form, and
/// `CreateProcessW`, `SetCurrentDirectoryW` and `LoadLibraryW` do not take
/// a path past `MAX_PATH` in any form while `LongPathsEnabled` is off.
///
/// Not Apple API.
public func _wsuExtendedPath(_ path: String) -> String {
    let named = windowsNames(in: path)
    let text = win32Form(named?.path ?? path)
    guard !text.isEmpty, !text.hasPrefix(#"\\?\"#) else { return text }
    // A name was written otherwise than it stands, where Windows would have
    // read the name itself as another item's: a dot or a space at its end, a
    // device's name. An item that is there under the very name is the one
    // named, as below.
    if named?.reread == true {
        let itself = win32Form(windowsNames(in: path, asItStands: true)?.path ?? path)
        if let full = fullPath(itself), let exact = exactPath(itself, unlike: full) { return exact }
    }
    guard let full = fullPath(text) else { return text }
    if let exact = exactPath(text, unlike: full) { return exact }
    let head = Array(full.utf16.prefix(4))
    let backslash16 = UInt16(backslash), colon16 = UInt16(colon)
    // A device (`\\.\`), or already extended.
    if head.count == 4, head[0] == backslash16, head[1] == backslash16, head[3] == backslash16,
       head[2] == UInt16(UInt8(ascii: ".")) || head[2] == UInt16(UInt8(ascii: "?")) {
        return full
    }
    // `\\server\share\...`.
    if head.count >= 2, head[0] == backslash16, head[1] == backslash16 { return #"\\?\UNC\"# + full.dropFirst(2) }
    // `C:\...`.
    if head.count >= 3, head[0] < 0x80, isASCIILetter(UInt8(head[0])), head[1] == colon16, head[2] == backslash16 {
        return #"\\?\"# + full
    }
    return full
}

/// What `GetFullPathNameW` makes of a path in Win32 form, or nil where it
/// refuses.
private func fullPath(_ text: String) -> String? {
    let source = Array(text.utf16) + [0]
    var buffer = [WCHAR](repeating: 0, count: Int(MAX_PATH) + 1)
    var length = Int(GetFullPathNameW(source, DWORD(buffer.count), &buffer, nil))
    if length >= buffer.count {
        buffer = [WCHAR](repeating: 0, count: length + 1)
        length = Int(GetFullPathNameW(source, DWORD(buffer.count), &buffer, nil))
    }
    guard length > 0, length < buffer.count else { return nil }
    return String(decoding: buffer[..<length], as: UTF16.self)
}

/// The extended-length path of the item that is there under exactly the
/// names `text` gives, where Windows would make another path of it (`full`)
/// and such an item exists; nil otherwise. `text` is a path in Win32 form.
///
/// The names are taken as they stand; `.` and `..` are resolved as text, and
/// a relative path is taken against the current directory. A path relative
/// to a drive's own directory or root (`C:x`, `\x`) is left to Windows.
private func exactPath(_ text: String, unlike full: String) -> String? {
    var units = Array(text.utf16)
    let backslash16 = UInt16(backslash), slash16 = UInt16(slash), colon16 = UInt16(colon), dot16 = UInt16(UInt8(ascii: "."))
    func isSeparator(_ unit: UInt16) -> Bool { unit == backslash16 || unit == slash16 }
    func hasDrive(_ units: [UInt16]) -> Bool {
        units.count >= 3 && units[0] < 0x80 && isASCIILetter(UInt8(units[0])) && units[1] == colon16 && isSeparator(units[2])
    }
    let isShare = units.count >= 2 && isSeparator(units[0]) && isSeparator(units[1])
    if !hasDrive(units), !isShare {
        // Relative to the current directory, unless it is to a drive's.
        guard let first = units.first, !isSeparator(first), !(units.count >= 2 && units[1] == colon16) else { return nil }
        var buffer = [WCHAR](repeating: 0, count: Int(MAX_PATH) + 1)
        var length = Int(GetCurrentDirectoryW(DWORD(buffer.count), &buffer))
        if length >= buffer.count {
            buffer = [WCHAR](repeating: 0, count: length + 1)
            length = Int(GetCurrentDirectoryW(DWORD(buffer.count), &buffer))
        }
        guard length > 0, length < buffer.count else { return nil }
        units = Array(buffer[..<length]) + [backslash16] + units
        guard hasDrive(units) || (units.count >= 2 && isSeparator(units[0]) && isSeparator(units[1])) else { return nil }
    }
    // The root, which is kept, and the names after it.
    let share = !hasDrive(units)
    var names = units.split(whereSeparator: isSeparator).map(Array.init)
    let rootCount = share ? 2 : 1
    guard names.count >= rootCount else { return nil }
    var kept: [[UInt16]] = []
    for name in names.dropFirst(rootCount) {
        if name == [dot16] { continue }
        if name == [dot16, dot16] {
            if !kept.isEmpty { kept.removeLast() }
            continue
        }
        kept.append(name)
    }
    names = Array(names.prefix(rootCount)) + kept
    // A separator at the path's end stays, as Windows keeps it.
    let ends = !kept.isEmpty && units.last.map(isSeparator) == true ? "\\" : ""
    let joined = names.map { String(decoding: $0, as: UTF16.self) }.joined(separator: "\\") + ends
    let plain = share ? "\\\\" + joined : (kept.isEmpty ? joined + "\\" : joined)
    // What Windows made of it is the same path: there is nothing to tell apart.
    guard plain != full else { return nil }
    let exact = share ? #"\\?\UNC\"# + joined : #"\\?\"# + plain
    let attributes = exact.withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
    return attributes == INVALID_FILE_ATTRIBUTES ? nil : exact
}

/// A path Windows gave, in a Mac app's form, if it is an absolute drive or
/// UNC path: for everything a Win32 call, Windows Foundation or another
/// program answers with.
///
/// `C:\Users\me` and `C:/Users/me` become `/C:/Users/me`; `/C:\Users\me`
/// becomes `/C:/Users/me`; `\\server\share\x` becomes `//server/share/x`.
/// Separators are forward slashes and the drive letter keeps its case. The
/// names are read back as the Mac app has them (NameForm.swift): `a꞉b` is
/// `a:b`. Anything else is returned as it is: a relative path; `C:` and
/// `C:name`; a path in the Mac form already, which holds the app's own names;
/// a Mac location such as `/usr/bin`; and a device name (`\\?\...`,
/// `\\.\pipe\...`), which is not a file's path.
public func _wsuMacPath(_ path: String) -> String {
    let head = Array(path.utf8.prefix(4))
    // `C:\...` or `C:/...`.
    if head.count >= 3, isASCIILetter(head[0]), head[1] == colon, isPathSeparator(head[2]) {
        return macNames(inSlashedPath: "/" + forwardSlashes(path), from: 4)
    }
    // `/C:\...`: the Mac form, with Windows separators after the drive.
    if head.count >= 4, head[0] == slash, isASCIILetter(head[1]), head[2] == colon, head[3] == backslash {
        return macNames(inSlashedPath: forwardSlashes(path), from: 4)
    }
    // `\\server\share`, but not a device name.
    if head.count >= 3, head[0] == backslash, head[1] == backslash, head[2] != UInt8(ascii: "?"), head[2] != UInt8(ascii: ".") {
        return macNames(inSlashedPath: forwardSlashes(path), from: 2)
    }
    return path
}

/// The path of a file URL as Windows Foundation gives it (`C:/Users/me`), in
/// a Mac app's form (`/C:/Users/me`), with nothing else about it changed: a
/// URL the app holds has the app's own names, and only `/` separates them,
/// so a `\` in it is part of a name. A UNC path and everything else is
/// returned as it is.
///
/// Not Apple API.
public func _wsuMacForm(ofURLPath path: String) -> String {
    let head = Array(path.utf8.prefix(3))
    guard head.count >= 2, isASCIILetter(head[0]), head[1] == colon, head.count == 2 || head[2] == slash else { return path }
    return "/" + path
}

// MARK: A Mac's shared temporary folder

/// The folders a Mac keeps for every program's temporary files, hier(7):
/// `/tmp` (a symbolic link to `/private/tmp`) and `/var/tmp` (in `/private/var`,
/// kept between restarts). Each, in either spelling, names the user's
/// temporary folder here. On a Mac `/tmp` and `/var/tmp` are two folders;
/// here they are one.
private let temporaryFolderNames: [[[UInt8]]] = [
    [Array("tmp".utf8)],
    [Array("private".utf8), Array("tmp".utf8)],
    [Array("var".utf8), Array("tmp".utf8)],
    [Array("private".utf8), Array("var".utf8), Array("tmp".utf8)],
]

private let asciiT = UInt8(ascii: "t")

/// The path `path` names when it is in a Mac's shared temporary folder:
/// `/tmp`, `/private/tmp`, `/var/tmp` or `/private/var/tmp`, alone or followed
/// by a separator and the rest. The folder is the user's temporary folder
/// (`_wsuMacTemporaryFolder()`) and the rest is kept: `/tmp/x/y.png` is
/// `C:/Users/me/AppData/Local/Temp/x/y.png`. Nil for any other path.
///
/// Either separator is taken, so the system's own spelling of such a path,
/// `\tmp\x` (what Windows Foundation's `withUnsafeFileSystemRepresentation`
/// gives for `/tmp/x`), is read alike: to Win32 it would name `\tmp` at the
/// root of the current drive, which is never meant. `/tmpx`, `/tmp.x` and
/// `tmp/x` are not such paths.
///
/// Not Apple API.
public func _wsuTemporaryFolderPath(forMacPath path: String) -> String? {
    let units = Array(path.utf8)
    guard units.count >= 4, isPathSeparator(units[0]) else { return nil }
    for name in temporaryFolderNames {
        var position = 0
        var matched = true
        for component in name {
            guard position < units.count, isPathSeparator(units[position]),
                  units[(position + 1)...].starts(with: component) else {
                matched = false
                break
            }
            position += 1 + component.count
        }
        guard matched, position == units.count || isPathSeparator(units[position]) else { continue }
        var folder = _wsuMacTemporaryFolder()
        // The root of a drive keeps its own separator, `C:/`.
        if folder.hasSuffix("/"), position < units.count { folder.removeLast() }
        return folder + String(decoding: units[position...], as: UTF8.self)
    }
    return nil
}

// MARK: A Mac's applications

/// Answers which bundle stands for one of a Mac's applications here: given
/// the path of an application's bundle in a folder a Mac keeps applications
/// in (`/System/Applications/TextEdit.app`), the path of the bundle that
/// stands for the Windows program playing its part, or nil when none does.
/// AppKit sets it when it is linked (WSUAppKit's
/// Runtime/MacApplications.swift); without AppKit no such path names
/// anything.
///
/// Not Apple API.
nonisolated(unsafe) public var _wsuMacApplicationResolver: (@Sendable (String) -> String?)?

/// The folders a Mac keeps applications in.
private let macApplicationFolders: [[[UInt8]]] = [
    [Array("Applications".utf8)],
    [Array("Applications".utf8), Array("Utilities".utf8)],
    [Array("System".utf8), Array("Applications".utf8)],
    [Array("System".utf8), Array("Applications".utf8), Array("Utilities".utf8)],
    [Array("System".utf8), Array("Library".utf8), Array("CoreServices".utf8)],
    [Array("System".utf8), Array("Library".utf8), Array("CoreServices".utf8), Array("Applications".utf8)],
]

private let appExtension = Array(".app".utf8)

/// The path `path` names when it is in an application's bundle in one of
/// the folders a Mac keeps applications in: the bundle,
/// `/System/Applications/TextEdit.app`, alone or followed by a separator and
/// the rest, is the bundle `_wsuMacApplicationResolver` gives for it, and the
/// rest is kept. Nil for any other path, for an application nothing stands
/// for, and without a resolver. Either separator is taken, and names compare
/// without regard to case, as a Mac's disk compares them.
///
/// Not Apple API.
public func _wsuMacApplicationPath(forMacPath path: String) -> String? {
    guard let resolve = _wsuMacApplicationResolver else { return nil }
    let units = Array(path.utf8)
    guard units.count > 6, isPathSeparator(units[0]), asciiLowercase(units[1]) == UInt8(ascii: "a")
            || asciiLowercase(units[1]) == UInt8(ascii: "s") else { return nil }
    for folder in macApplicationFolders {
        var position = 0
        var matched = true
        for component in folder {
            guard position + component.count < units.count, isPathSeparator(units[position]),
                  zip(units[(position + 1)...], component).allSatisfy({ asciiLowercase($0) == asciiLowercase($1) }) else {
                matched = false
                break
            }
            position += 1 + component.count
        }
        guard matched, position < units.count, isPathSeparator(units[position]) else { continue }
        // The application is the next component, whose name ends in `.app`.
        var end = position + 1
        while end < units.count, !isPathSeparator(units[end]) { end += 1 }
        let name = units[(position + 1)..<end]
        guard name.count > appExtension.count, name.suffix(appExtension.count).map(asciiLowercase) == appExtension else { continue }
        let bundle = "/" + folder.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "/") + "/"
            + String(decoding: name, as: UTF8.self)
        guard let standIn = resolve(bundle) else { return nil }
        return standIn + String(decoding: units[end...], as: UTF8.self)
    }
    return nil
}

private func asciiLowercase(_ unit: UInt8) -> UInt8 {
    unit >= UInt8(ascii: "A") && unit <= UInt8(ascii: "Z") ? unit + 32 : unit
}

/// The user's temporary folder, which a Mac's shared temporary folder names
/// here (`_wsuTemporaryFolderPath(forMacPath:)`).
///
/// It is the folder Windows gives the process (`GetTempPathW`: `TMP`, else
/// `TEMP`, else the user's profile), so that a process given a temporary
/// folder of its own, as a test is, keeps `/tmp` inside it. Git for Windows'
/// shell reads `/tmp` as the same folder. It is written in the disk's long
/// spelling, with forward slashes, an upper-case drive letter and no
/// trailing separator but a drive root's (`C:/`).
///
/// With `forText`, for a path embedded in a text that goes to another
/// program (`_wsuWin32Text`): if that path holds whitespace, a quote, `$` or
/// a backquote, which would split or end it in a command line, a shell
/// script or a quoted string, the folder's short name is given instead when
/// that holds none.
///
/// Not Apple API.
public func _wsuMacTemporaryFolder(forText: Bool = false) -> String {
    var buffer = [WCHAR](repeating: 0, count: Int(MAX_PATH) + 2)
    var length = Int(GetTempPathW(DWORD(buffer.count), &buffer))
    if length >= buffer.count {
        buffer = [WCHAR](repeating: 0, count: length + 1)
        length = Int(GetTempPathW(DWORD(buffer.count), &buffer))
    }
    var folder = Array(buffer.prefix(max(0, min(length, buffer.count))))
    if let long = convertedPath(folder, GetLongPathNameW) { folder = long }
    if forText, folder.contains(where: breaksAWord), let short = convertedPath(folder, GetShortPathNameW),
       !short.contains(where: breaksAWord) {
        folder = short
    }
    var text = String(decoding: folder.map { $0 == WCHAR(backslash) ? WCHAR(slash) : $0 }, as: UTF16.self)
    while text.count > 3, text.hasSuffix("/") { text.removeLast() }
    let head = Array(text.utf8.prefix(2))
    if head.count == 2, isASCIILetter(head[0]), head[1] == colon {
        text = text.prefix(1).uppercased() + text.dropFirst()
    }
    return text
}

/// A path through `GetLongPathNameW` or `GetShortPathNameW`, or nil if the
/// call fails (the folder does not exist, say).
private func convertedPath(
    _ path: [WCHAR], _ convert: (UnsafePointer<WCHAR>?, UnsafeMutablePointer<WCHAR>?, DWORD) -> DWORD
) -> [WCHAR]? {
    let source = path + [0]
    var output = [WCHAR](repeating: 0, count: Int(MAX_PATH) + 2)
    var length = Int(convert(source, &output, DWORD(output.count)))
    if length >= output.count {
        output = [WCHAR](repeating: 0, count: length + 1)
        length = Int(convert(source, &output, DWORD(output.count)))
    }
    guard length > 0, length < output.count else { return nil }
    return Array(output.prefix(length))
}

/// Whether a character would split or end a path written into a command
/// line, a shell script or a quoted string.
private func breaksAWord(_ unit: WCHAR) -> Bool {
    switch unit {
    case 0x20, 0x09, 0x0A, 0x0D, WCHAR(UInt8(ascii: "'")), WCHAR(UInt8(ascii: "\"")), WCHAR(UInt8(ascii: "$")),
         WCHAR(UInt8(ascii: "`")):
        return true
    default:
        return false
    }
}

/// Where the name of a Mac's shared temporary folder ends in a text, if one
/// begins with the slash at `index`: plain (`width` 1) or JSON's escaped `\/`
/// (`width` 2), with the same slash between its components. It must be
/// followed by the end of the text, a slash, a backslash, whitespace, a
/// quote, `,`, `;`, `:`, `)`, `]` or `}`.
private func temporaryFolderEnd(_ units: [UInt8], at index: Int, separatorWidth width: Int) -> Int? {
    func isSlash(_ position: Int) -> Bool {
        width == 1 ? position < units.count && units[position] == slash
            : position + 1 < units.count && units[position] == backslash && units[position + 1] == slash
    }
    for name in temporaryFolderNames {
        var position = index
        var matched = true
        for component in name {
            guard isSlash(position), units[(position + width)...].starts(with: component) else {
                matched = false
                break
            }
            position += width + component.count
        }
        guard matched else { continue }
        if position == units.count || isSlash(position) || endsAName(units[position]) { return position }
    }
    return nil
}

/// Whether a character ends a path's last name inside a text.
private func endsAName(_ unit: UInt8) -> Bool {
    switch unit {
    case slash, backslash, 0x20, 0x09, 0x0A, 0x0B, 0x0C, 0x0D: return true
    case UInt8(ascii: "\""), UInt8(ascii: "'"), UInt8(ascii: ","), UInt8(ascii: ";"), UInt8(ascii: ":"),
         UInt8(ascii: ")"), UInt8(ascii: "]"), UInt8(ascii: "}"): return true
    default: return false
    }
}

private let slash = UInt8(ascii: "/"), backslash = UInt8(ascii: "\\"), colon = UInt8(ascii: ":"), equals = UInt8(ascii: "=")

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
