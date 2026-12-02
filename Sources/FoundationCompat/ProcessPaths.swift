// Paths and `PATH` as a Mac app expects them: Docs/process-and-sandbox.md,
// "The launch pipeline".
//
// A Mac app splits `PATH` on colons and takes a path for absolute when it
// starts with a slash. A Windows path has a colon after its drive letter and
// starts with the letter. So `ProcessInfo.environment["PATH"]` is presented
// in POSIX form, entries separated by `:` and each written `/c/Users/...`,
// and whatever takes a path from the app accepts that form back: the
// `FileManager` pins of the standard overlay, and `Process`.

/// The path in a form Windows and Foundation understand.
///
/// A path in a Mac app's form, `/C:/Users/me`, becomes `C:/Users/me`
/// (`_wsuWin32Path`, PathForm.swift). A path in POSIX drive form,
/// `/c/Users/me`, becomes `C:/Users/me`. The first component must be one
/// letter, which is how the form is recognised; a folder with a one-letter
/// name at the root of the current drive cannot be named that way. Every
/// other path is returned as it is: `C:\...` and `C:/...` are Windows' own.
///
/// Not Apple API.
public func _wsuWindowsPath(_ path: String) -> String {
    let path = _wsuWin32Path(path)
    let units = Array(path.utf8)
    guard units.count >= 2, units[0] == UInt8(ascii: "/"), isDriveLetter(units[1]),
          units.count == 2 || units[2] == UInt8(ascii: "/")
    else { return path }
    let letter = String(UnicodeScalar(units[1])).uppercased()
    return letter + ":/" + String(decoding: units.dropFirst(3), as: UTF8.self)
}

/// The path in POSIX drive form: `C:\Users\me` becomes `/c/Users/me`. A path
/// that does not start with a drive is returned with its separators turned,
/// and nothing else done to it.
///
/// Not Apple API.
public func _wsuPOSIXPath(_ path: String) -> String {
    var units = Array(path.utf8)
    for index in units.indices where units[index] == UInt8(ascii: "\\") { units[index] = UInt8(ascii: "/") }
    // `/C:/...`, as a file URL's path is sometimes written.
    if units.count >= 3, units[0] == UInt8(ascii: "/"), isDriveLetter(units[1]), units[2] == UInt8(ascii: ":") {
        units.removeFirst()
    }
    guard units.count >= 2, isDriveLetter(units[0]), units[1] == UInt8(ascii: ":") else {
        return String(decoding: units, as: UTF8.self)
    }
    let letter = String(UnicodeScalar(units[0])).lowercased()
    let slash = UInt8(ascii: "/")
    var rest = Array(units.dropFirst(2))
    while rest.count > 1, rest.last == slash { rest.removeLast() }
    if rest == [slash] { rest = [] }
    if let first = rest.first, first != slash { rest.insert(slash, at: 0) }
    return "/" + letter + String(decoding: rest, as: UTF8.self)
}

private func isDriveLetter(_ unit: UInt8) -> Bool {
    (unit >= UInt8(ascii: "a") && unit <= UInt8(ascii: "z")) || (unit >= UInt8(ascii: "A") && unit <= UInt8(ascii: "Z"))
}

/// The directories macOS keeps its own tools in. In a `PATH` they stand for
/// "the system's tools", which on Windows are in the system directory.
internal let macSystemDirectories: Set<String> = ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]

internal enum SearchPath {
    /// A Windows `PATH` in POSIX form: entries separated by `:`, each in
    /// POSIX drive form. Entries that have no such form (relative ones,
    /// which a Mac app must not search anyway) are left out.
    static func posix(fromWindows path: String) -> String {
        path.parts(separatedBy: ";").compactMap { entry -> String? in
            let entry = entry.trimmingCharacters(in: .whitespaces).dropping { $0 == "\"" }
            let converted = _wsuPOSIXPath(entry)
            return converted.begins(with: "/") ? converted : nil
        }.joined(separator: ":")
    }

    /// The entries of a `PATH` written by a Mac app.
    ///
    /// The app joins with `:` what it has: entries of the `PATH` it was
    /// shown, in POSIX form, but also paths it took from URLs, which are in
    /// a Mac app's form (`/C:/Users/me/bin`, PathForm.swift) or in Windows
    /// form (`C:/Users/me/bin`), and so contain a colon themselves. A
    /// one-letter entry, or a slash and one letter, followed by one that
    /// starts with a slash is such a path cut in two, and is put together
    /// again. (`/c` alone is the POSIX form of drive C's root; a `PATH` that
    /// names that root and then a Mac location, `/c:/usr/bin`, is read as
    /// the one path `C:/usr/bin`.)
    static func entries(ofPOSIX path: String) -> [String] {
        var entries: [String] = []
        var pendingDrive: String?
        for piece in path.parts(separatedBy: ":", omittingEmpty: false) {
            if let drive = pendingDrive {
                pendingDrive = nil
                if piece.begins(with: "/") || piece.begins(with: "\\") {
                    entries.append(drive + ":" + piece)
                    continue
                }
                entries.append(drive)
            }
            let units = Array(piece.utf8)
            if units.count == 1, isDriveLetter(units[0]) {
                pendingDrive = piece
            } else if units.count == 2, units[0] == UInt8(ascii: "/"), isDriveLetter(units[1]) {
                pendingDrive = piece
            } else if !piece.isEmpty {
                entries.append(piece)
            }
        }
        if let pendingDrive { entries.append(pendingDrive) }
        return entries
    }

    /// The Windows directories a `PATH` written by a Mac app names, in order.
    ///
    /// Entries with a drive are converted. The Mac system directories become
    /// the Windows system directory, once. Any other entry (`/opt/homebrew/bin`,
    /// a relative one) names nothing on Windows and is dropped.
    static func windowsDirectories(ofPOSIX path: String, systemDirectory: String) -> [String] {
        var directories: [String] = []
        var seen = Set<[UInt8]>()
        func add(_ directory: String) {
            let directory = directory.backslashed
            if seen.insert(Array(directory.lowercased().utf8)).inserted { directories.append(directory) }
        }
        for entry in entries(ofPOSIX: path) {
            if macSystemDirectories.contains(where: { $0.isSame(as: entry) }) {
                add(systemDirectory)
                continue
            }
            let converted = _wsuWindowsPath(entry)
            let units = Array(converted.utf8)
            if units.count >= 3, isDriveLetter(units[0]), units[1] == UInt8(ascii: ":"),
               units[2] == UInt8(ascii: "/") || units[2] == UInt8(ascii: "\\") {
                add(converted)
            } else if converted.begins(with: "\\\\") || converted.begins(with: "//") {
                add(converted)
            }
        }
        return directories
    }
}

extension ProcessInfo {
    /// `environment`, with `PATH` in POSIX form under that name, and `HOME`
    /// and `TMPDIR`, where they are set, in a Mac app's form.
    ///
    /// Windows spells the variable `Path`, and a Swift dictionary tells the
    /// two apart, so the entry is also renamed. `HOME` and `TMPDIR` are a
    /// Mac's names for the home and temporary directories, which Mac code
    /// takes for absolute paths; Windows sets neither, but a shell or a
    /// parent may (PathForm.swift). Nothing else is changed.
    ///
    /// Not Apple API. The standard overlay pins `environment` to this.
    public var _wsuEnvironment: [String: String] {
        var environment = self.environment
        for name in ["HOME", "TMPDIR"] {
            if let value = environment[name] { environment[name] = _wsuMacPath(value) }
        }
        let keys = environment.keys.filter { $0.caseInsensitiveCompare("PATH") == .orderedSame }
        guard let value = keys.sorted().compactMap({ environment[$0] }).first else { return environment }
        for key in keys { environment.removeValue(forKey: key) }
        environment["PATH"] = SearchPath.posix(fromWindows: value)
        return environment
    }
}

extension URL {
    /// Foundation's `appendingPathComponent(_:)`, for an adapter's pin of that
    /// member to forward to: inside an app module the pin would find itself.
    ///
    /// Not Apple API.
    public func _wsuAppendingPathComponent(_ pathComponent: String) -> URL {
        appendingPathComponent(pathComponent)
    }
}
