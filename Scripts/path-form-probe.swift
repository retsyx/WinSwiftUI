// What Windows Foundation does with a path in a Mac app's form, `/C:/...`,
// and what it gives out. Docs/path-form.md, "Measured in full".
//
// Built with swiftc against Windows Foundation alone, without the shim:
//
//     . .\Scripts\env.ps1
//     swiftc -O Scripts\path-form-probe.swift -o $env:TEMP\path-form-probe.exe
//     & $env:TEMP\path-form-probe.exe
//
// It makes one folder of its own in the temporary directory, works only
// inside it, and removes it at the end. Each row runs in a child process of
// the probe itself, so that a member that traps is recorded as a trap and the
// rest still run. The output is the Markdown table that the design quotes,
// with the probe's folder written `…`, the folder of its executable `<exe>`
// and the user's name `me`.

import Foundation

// MARK: Showing results

/// The folder the probe's executable is in, as a pattern in any separator and case.
let executableFolder: String = {
    let folder = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().path
    return NSRegularExpression.escapedPattern(for: folder.replacingOccurrences(of: "\\", with: "/"))
        .replacingOccurrences(of: "/", with: #"[\\/]"#)
}()

func show(_ text: String) -> String {
    var text = text
    let patterns = [
        ("(?i)" + executableFolder.dropFirst(0), "<exe>"),
        (#"(?i)Users[\\/][^\\/]+[\\/]AppData[\\/]Local[\\/]Temp[\\/]wsu-path-probe-[0-9]+"#, "…"),
        (#"(?i)Users%5C[^%]+%5CAppData%5CLocal%5CTemp%5Cwsu-path-probe-[0-9]+"#, "…"),
        (#"(?i)(Users[\\/])[^\\/]+"#, "$1me"),
        (#"^wsu-path-probe-[0-9]+$"#, "…"),
        ("^" + NSRegularExpression.escapedPattern(for: NSUserName()) + "$", "me"),
    ]
    for (pattern, template) in patterns {
        let expression = try! NSRegularExpression(pattern: String(pattern))
        text = expression.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }
    return text.replacingOccurrences(of: "|", with: "\\|")
}

func quoted(_ text: String?) -> String {
    guard let text else { return "nil" }
    return "`" + show(text) + "`"
}

func describe(_ value: Any?) -> String {
    switch value {
    case nil: return "nil"
    case let text as String: return quoted(text)
    case let flag as Bool: return flag ? "true" : "false"
    case let url as URL: return "URL " + quoted(url.absoluteString)
    case let list as [String]:
        // A long list of a path's components is shown by its first four.
        let shown = list.count > 6 ? Array(list.prefix(4)) + ["…"] : list
        return "[" + shown.map { $0 == "…" ? "…" : quoted($0) }.joined(separator: ", ") + "]"
    case let error as Error:
        let ns = error as NSError
        return "throws \(ns.domain) \(ns.code)"
    case let some?: return quoted(String(describing: some))
    }
}

func attempt(_ body: () throws -> Any?) -> String {
    do { return describe(try body()) } catch { return describe(error) }
}

// MARK: The fixture

/// The probe's folder, as Windows Foundation writes it: `C:/Users/.../wsu-path-probe-N`.
func makeFixture() throws -> String {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("wsu-path-probe-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
    let manager = FileManager.default
    try manager.createDirectory(at: root.appendingPathComponent("dir/sub"), withIntermediateDirectories: true)
    try manager.createDirectory(at: root.appendingPathComponent("dir/a b"), withIntermediateDirectories: true)
    try Data("hello".utf8).write(to: root.appendingPathComponent("dir/file.txt"))
    try Data("inner".utf8).write(to: root.appendingPathComponent("dir/sub/inner.txt"))
    try Data("space".utf8).write(to: root.appendingPathComponent("dir/a b/space.txt"))
    try manager.createDirectory(at: root.appendingPathComponent("work"), withIntermediateDirectories: true)
    return root.path
}

// MARK: Rows

/// A row that takes a path: what it does given the Windows form and given the Mac form.
struct TakingRow {
    var name: String
    /// Given the fixture's root in one form and a tag unique to the call, the result.
    var body: (_ root: String, _ tag: String) -> String
}

/// A row that gives a path.
struct GivingRow {
    var name: String
    var body: (_ root: String) -> String
}

let manager = FileManager.default

/// The root in the Windows form, whichever form a row was given: to check what a call did.
func plain(_ root: String) -> String { root.hasPrefix("/") ? String(root.dropFirst()) : root }

/// Makes a junction, which needs no privilege (a symbolic link does), in the probe's own folder.
func junction(_ link: String, to target: String) -> Bool {
    let maker = Process()
    maker.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ComSpec"] ?? "C:\\Windows\\System32\\cmd.exe")
    maker.arguments = ["/c", "mklink", "/J", link.replacingOccurrences(of: "/", with: "\\"), target.replacingOccurrences(of: "/", with: "\\")]
    maker.standardOutput = FileHandle.nullDevice
    do { try maker.run() } catch { return false }
    maker.waitUntilExit()
    return maker.terminationStatus == 0
}

let takingRows: [TakingRow] = [
    // FileManager, reading.
    TakingRow(name: "`fileExists(atPath:)`") { root, _ in describe(manager.fileExists(atPath: root + "/dir/file.txt")) },
    TakingRow(name: "`fileExists(atPath:isDirectory:)`") { root, _ in
        var isDirectory: ObjCBool = false
        let exists = manager.fileExists(atPath: root + "/dir", isDirectory: &isDirectory)
        return "\(exists), isDirectory \(isDirectory.boolValue)"
    },
    TakingRow(name: "`isReadableFile(atPath:)`") { root, _ in describe(manager.isReadableFile(atPath: root + "/dir/file.txt")) },
    TakingRow(name: "`isWritableFile(atPath:)`") { root, _ in describe(manager.isWritableFile(atPath: root + "/dir/file.txt")) },
    TakingRow(name: "`isDeletableFile(atPath:)`") { root, _ in describe(manager.isDeletableFile(atPath: root + "/dir/file.txt")) },
    TakingRow(name: "`contentsOfDirectory(atPath:)`") { root, _ in
        attempt { try manager.contentsOfDirectory(atPath: root + "/dir").sorted() }
    },
    TakingRow(name: "`contentsOfDirectory(at:includingPropertiesForKeys:)`, then `.path`") { root, _ in
        attempt {
            try manager.contentsOfDirectory(at: URL(fileURLWithPath: root + "/dir"), includingPropertiesForKeys: nil)
                .map(\.path).sorted()
        }
    },
    TakingRow(name: "`attributesOfItem(atPath:)[.size]`") { root, _ in
        attempt { try manager.attributesOfItem(atPath: root + "/dir/file.txt")[.size] }
    },
    TakingRow(name: "`contents(atPath:)`") { root, _ in
        describe(manager.contents(atPath: root + "/dir/file.txt").map { String(decoding: $0, as: UTF8.self) })
    },
    TakingRow(name: "`contentsEqual(atPath:andPath:)`") { root, _ in
        describe(manager.contentsEqual(atPath: root + "/dir/file.txt", andPath: root + "/dir/file.txt"))
    },
    TakingRow(name: "`enumerator(atPath:)`") { root, _ in
        describe((manager.enumerator(atPath: root + "/dir")?.allObjects as? [String])?.sorted())
    },
    TakingRow(name: "`enumerator(at:includingPropertiesForKeys:)`, then `.path`") { root, _ in
        let items = manager.enumerator(at: URL(fileURLWithPath: root + "/dir"), includingPropertiesForKeys: nil)?
            .allObjects.compactMap { ($0 as? URL)?.path }.sorted()
        return describe(items)
    },
    TakingRow(name: "`subpathsOfDirectory(atPath:)`") { root, _ in
        attempt { try manager.subpathsOfDirectory(atPath: root + "/dir").sorted() }
    },
    TakingRow(name: "`subpaths(atPath:)`") { root, _ in describe(manager.subpaths(atPath: root + "/dir")?.sorted()) },
    TakingRow(name: "`displayName(atPath:)`") { root, _ in describe(manager.displayName(atPath: root + "/dir/file.txt")) },
    TakingRow(name: "`componentsToDisplay(forPath:)`") { root, _ in
        describe(manager.componentsToDisplay(forPath: root + "/dir/file.txt"))
    },

    // FileManager, writing.
    TakingRow(name: "`createDirectory(atPath:withIntermediateDirectories:)`") { root, tag in
        attempt {
            try manager.createDirectory(atPath: root + "/work/\(tag)/x", withIntermediateDirectories: true)
            return manager.fileExists(atPath: plain(root) + "/work/\(tag)/x")
        }
    },
    TakingRow(name: "`createFile(atPath:contents:)`") { root, tag in
        describe(manager.createFile(atPath: root + "/work/\(tag).txt", contents: Data("x".utf8)))
    },
    TakingRow(name: "`copyItem(atPath:toPath:)`") { root, tag in
        attempt {
            try manager.copyItem(atPath: root + "/dir/file.txt", toPath: root + "/work/\(tag)-copy.txt")
            return try String(contentsOfFile: plain(root) + "/work/\(tag)-copy.txt", encoding: .utf8)
        }
    },
    TakingRow(name: "`copyItem(at:to:)`, a folder") { root, tag in
        attempt {
            try manager.copyItem(at: URL(fileURLWithPath: root + "/dir"), to: URL(fileURLWithPath: root + "/work/\(tag)-dir"))
            return try manager.contentsOfDirectory(atPath: plain(root) + "/work/\(tag)-dir").sorted()
        }
    },
    TakingRow(name: "`moveItem(atPath:toPath:)`") { root, tag in
        attempt {
            try Data("m".utf8).write(to: URL(fileURLWithPath: root + "/work/\(tag)-a"))
            try manager.moveItem(atPath: root + "/work/\(tag)-a", toPath: root + "/work/\(tag)-b")
            return manager.fileExists(atPath: plain(root) + "/work/\(tag)-b")
        }
    },
    TakingRow(name: "`removeItem(atPath:)`") { root, tag in
        attempt {
            try Data("r".utf8).write(to: URL(fileURLWithPath: root + "/work/\(tag)-r"))
            try manager.removeItem(atPath: root + "/work/\(tag)-r")
            return manager.fileExists(atPath: plain(root) + "/work/\(tag)-r") ? "still there" : "removed"
        }
    },
    TakingRow(name: "`replaceItemAt(_:withItemAt:)`") { root, tag in
        attempt {
            let original = URL(fileURLWithPath: root + "/work/\(tag)-original")
            let replacement = URL(fileURLWithPath: root + "/work/\(tag)-replacement")
            try Data("old".utf8).write(to: original)
            try Data("new".utf8).write(to: replacement)
            let result = try manager.replaceItemAt(original, withItemAt: replacement)
            return (result?.path ?? "nil") + " holds " + (try String(contentsOf: original, encoding: .utf8))
        }
    },
    TakingRow(name: "`setAttributes([.modificationDate:], ofItemAtPath:)`") { root, _ in
        attempt {
            try manager.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000_000)],
                                      ofItemAtPath: root + "/dir/sub/inner.txt")
            return true
        }
    },
    TakingRow(name: "`createSymbolicLink(atPath:withDestinationPath:)`") { root, tag in
        attempt {
            try manager.createSymbolicLink(atPath: root + "/work/\(tag)-link", withDestinationPath: root + "/dir")
            return true
        }
    },
    TakingRow(name: "`destinationOfSymbolicLink(atPath:)`, a junction to `dir`") { root, tag in
        guard junction(plain(root) + "/work/\(tag)-junction", to: plain(root) + "/dir") else { return "cannot make a junction" }
        return attempt { try manager.destinationOfSymbolicLink(atPath: root + "/work/\(tag)-junction") }
    },
    TakingRow(name: "`URL.resolvingSymlinksInPath()` through a junction to `dir`, `path`") { root, tag in
        guard junction(plain(root) + "/work/\(tag)-through", to: plain(root) + "/dir") else { return "cannot make a junction" }
        return quoted(URL(fileURLWithPath: root + "/work/\(tag)-through/sub").resolvingSymlinksInPath().path)
    },
    TakingRow(name: "`NSString.resolvingSymlinksInPath` through a junction to `dir`") { root, tag in
        guard junction(plain(root) + "/work/\(tag)-across", to: plain(root) + "/dir") else { return "cannot make a junction" }
        return quoted(((root + "/work/\(tag)-across/sub") as NSString).resolvingSymlinksInPath)
    },
    TakingRow(name: "`changeCurrentDirectoryPath(_:)`, then `currentDirectoryPath`") { root, _ in
        let changed = manager.changeCurrentDirectoryPath(root + "/dir")
        return "\(changed), " + quoted(manager.currentDirectoryPath)
    },

    // Reading and writing files.
    TakingRow(name: "`Data(contentsOf: URL(fileURLWithPath:))`") { root, _ in
        attempt { String(decoding: try Data(contentsOf: URL(fileURLWithPath: root + "/dir/file.txt")), as: UTF8.self) }
    },
    TakingRow(name: "`NSData(contentsOfFile:)`") { root, _ in
        describe(NSData(contentsOfFile: root + "/dir/file.txt").map { String(decoding: Data(referencing: $0), as: UTF8.self) })
    },
    TakingRow(name: "`String(contentsOfFile:encoding:)`") { root, _ in
        attempt { try String(contentsOfFile: root + "/dir/a b/space.txt", encoding: .utf8) }
    },
    TakingRow(name: "`Data.write(to:)`") { root, tag in
        attempt {
            try Data("w".utf8).write(to: URL(fileURLWithPath: root + "/work/\(tag)-w"))
            return true
        }
    },
    TakingRow(name: "`String.write(toFile:atomically:encoding:)`") { root, tag in
        attempt {
            try "a".write(toFile: root + "/work/\(tag)-atomic", atomically: true, encoding: .utf8)
            return true
        }
    },
    TakingRow(name: "`FileHandle(forReadingAtPath:)`") { root, _ in
        describe(FileHandle(forReadingAtPath: root + "/dir/file.txt") != nil)
    },
    TakingRow(name: "`FileHandle(forWritingAtPath:)`") { root, _ in
        describe(FileHandle(forWritingAtPath: root + "/dir/sub/inner.txt") != nil)
    },
    TakingRow(name: "`FileHandle(forReadingFrom:)`") { root, _ in
        attempt { try FileHandle(forReadingFrom: URL(fileURLWithPath: root + "/dir/file.txt")) != nil }
    },
    TakingRow(name: "`InputStream(fileAtPath:)`, opened") { root, _ in
        guard let stream = InputStream(fileAtPath: root + "/dir/file.txt") else { return "nil" }
        stream.open()
        defer { stream.close() }
        var bytes = [UInt8](repeating: 0, count: 5)
        return "read \(stream.read(&bytes, maxLength: 5))"
    },
    TakingRow(name: "`Bundle(path:)`, then `bundlePath`") { root, _ in
        describe(Bundle(path: root + "/dir")?.bundlePath)
    },
    TakingRow(name: "`Bundle(path:)`, then `path(forResource:ofType:)`") { root, _ in
        describe(Bundle(path: root + "/dir")?.path(forResource: "file", ofType: "txt"))
    },

    // URL.
    TakingRow(name: "`URL(fileURLWithPath:)`, `absoluteString`") { root, _ in
        quoted(URL(fileURLWithPath: root + "/dir/a b").absoluteString)
    },
    TakingRow(name: "`URL(fileURLWithPath:)`, `path`") { root, _ in quoted(URL(fileURLWithPath: root + "/dir/a b").path) },
    TakingRow(name: "`URL(fileURLWithPath:)`, `path(percentEncoded: false)`") { root, _ in
        quoted(URL(fileURLWithPath: root + "/dir/a b").path(percentEncoded: false))
    },
    TakingRow(name: "`URL(fileURLWithPath:)`, `path(percentEncoded: true)`") { root, _ in
        quoted(URL(fileURLWithPath: root + "/dir/a b").path(percentEncoded: true))
    },
    TakingRow(name: "`URL(fileURLWithPath:)`, `relativePath`") { root, _ in
        quoted(URL(fileURLWithPath: root + "/dir/a b").relativePath)
    },
    TakingRow(name: "`URL(fileURLWithPath:)`, `pathComponents`") { root, _ in
        describe(URL(fileURLWithPath: root + "/dir/a b").pathComponents)
    },
    TakingRow(name: "`URL(fileURLWithPath:)`, `lastPathComponent`") { root, _ in
        quoted(URL(fileURLWithPath: root + "/dir/a b").lastPathComponent)
    },
    TakingRow(name: "`URL(fileURLWithPath:)`, `hasDirectoryPath` (an existing folder)") { root, _ in
        describe(URL(fileURLWithPath: root + "/dir").hasDirectoryPath)
    },
    TakingRow(name: "`URL(fileURLWithPath:)` ==  the same URL from `C:/…`") { root, _ in
        describe(URL(fileURLWithPath: root + "/dir") == URL(fileURLWithPath: plain(root) + "/dir"))
    },
    TakingRow(name: "`URL(fileURLWithPath:isDirectory: true)`, `path`") { root, _ in
        quoted(URL(fileURLWithPath: root + "/dir", isDirectory: true).path)
    },
    TakingRow(name: "`URL(fileURLWithPath: \"sub\", relativeTo:)`, `path`") { root, _ in
        quoted(URL(fileURLWithPath: "sub", relativeTo: URL(fileURLWithPath: root + "/dir/", isDirectory: true)).path)
    },
    TakingRow(name: "`URL(fileURLWithPath: \"sub\", relativeTo:)`, `relativePath`") { root, _ in
        quoted(URL(fileURLWithPath: "sub", relativeTo: URL(fileURLWithPath: root + "/dir/", isDirectory: true)).relativePath)
    },
    TakingRow(name: "`URL(fileURLWithPath:relativeTo:)`, an absolute path") { root, _ in
        quoted(URL(fileURLWithPath: root + "/dir/sub", relativeTo: URL(fileURLWithPath: "C:/Windows/", isDirectory: true)).path)
    },
    TakingRow(name: "`URL(filePath:)`, `path`") { root, _ in quoted(URL(filePath: root + "/dir").path) },
    TakingRow(name: "`URL(string: \"file://\" + path)`, `path`") { root, _ in
        quoted(URL(string: "file://" + (root.hasPrefix("/") ? root : "/" + root) + "/dir")?.path)
    },
    TakingRow(name: "`appendingPathComponent(\"x/y\")`, `path`") { root, _ in
        quoted(URL(fileURLWithPath: root + "/dir").appendingPathComponent("x/y").path)
    },
    TakingRow(name: "`appending(path: \"x\")`, `path`") { root, _ in
        quoted(URL(fileURLWithPath: root + "/dir").appending(path: "x").path)
    },
    TakingRow(name: "`deletingLastPathComponent()`, `path`") { root, _ in
        quoted(URL(fileURLWithPath: root + "/dir/sub").deletingLastPathComponent().path)
    },
    TakingRow(name: "`deletingLastPathComponent()` up to the drive, `path`") { root, _ in
        var url = URL(fileURLWithPath: root + "/dir")
        var steps = 0
        while url.pathComponents.count > 2, steps < 20 { url = url.deletingLastPathComponent(); steps += 1 }
        return quoted(url.path) + ", components " + describe(url.pathComponents) + ", once more " + quoted(url.deletingLastPathComponent().path)
    },
    TakingRow(name: "`standardized`, `path` (with `..`)") { root, _ in
        quoted(URL(fileURLWithPath: root + "/dir/sub/../a b").standardized.path)
    },
    TakingRow(name: "`standardizedFileURL`, `path`") { root, _ in
        quoted(URL(fileURLWithPath: root + "/dir/sub/../sub").standardizedFileURL.path)
    },
    TakingRow(name: "`resolvingSymlinksInPath()`, `path`") { root, _ in
        quoted(URL(fileURLWithPath: root + "/dir/sub").resolvingSymlinksInPath().path)
    },
    TakingRow(name: "`checkResourceIsReachable()`") { root, _ in
        attempt { try URL(fileURLWithPath: root + "/dir/file.txt").checkResourceIsReachable() }
    },
    TakingRow(name: "`resourceValues(forKeys: [.isDirectoryKey])`") { root, _ in
        attempt { try URL(fileURLWithPath: root + "/dir").resourceValues(forKeys: [.isDirectoryKey]).isDirectory }
    },
    TakingRow(name: "`withUnsafeFileSystemRepresentation`") { root, _ in
        URL(fileURLWithPath: root + "/dir/sub").withUnsafeFileSystemRepresentation { quoted($0.map { String(cString: $0) }) }
    },
    TakingRow(name: "`FileManager.fileSystemRepresentation(withPath:)`") { root, _ in
        quoted(String(cString: manager.fileSystemRepresentation(withPath: root + "/dir/sub")))
    },
    TakingRow(name: "`FileManager.string(withFileSystemRepresentation:length:)` of `C:/…` text") { root, _ in
        let text = root + "/dir"
        return quoted(text.withCString { manager.string(withFileSystemRepresentation: $0, length: strlen($0)) })
    },

    // NSString.
    TakingRow(name: "`NSString.isAbsolutePath`") { root, _ in describe((root as NSString).isAbsolutePath) },
    TakingRow(name: "`NSString.standardizingPath`") { root, _ in quoted(((root + "/dir/sub/../sub") as NSString).standardizingPath) },
    TakingRow(name: "`NSString.resolvingSymlinksInPath`") { root, _ in quoted(((root + "/dir/sub") as NSString).resolvingSymlinksInPath) },
    TakingRow(name: "`NSString.expandingTildeInPath`") { root, _ in quoted(((root + "/dir") as NSString).expandingTildeInPath) },
    TakingRow(name: "`NSString.appendingPathComponent(\"x\")`") { root, _ in quoted((root as NSString).appendingPathComponent("x")) },
    TakingRow(name: "`NSString.deletingLastPathComponent`") { root, _ in quoted(((root + "/dir") as NSString).deletingLastPathComponent) },
    TakingRow(name: "`NSString.deletingLastPathComponent` of the drive") { root, _ in
        quoted(((root.hasPrefix("/") ? "/C:/Users" : "C:/Users") as NSString).deletingLastPathComponent) + " then "
            + quoted(((root.hasPrefix("/") ? "/C:/" : "C:/") as NSString).deletingLastPathComponent)
    },
    TakingRow(name: "`NSString.lastPathComponent`") { root, _ in quoted(((root + "/dir/file.txt") as NSString).lastPathComponent) },
    TakingRow(name: "`NSString.pathComponents`") { root, _ in describe(((root + "/dir") as NSString).pathComponents.prefix(3).map { $0 } + ["…"]) },
    TakingRow(name: "`NSString.pathExtension`") { root, _ in quoted(((root + "/dir/file.txt") as NSString).pathExtension) },
    TakingRow(name: "`NSString.deletingPathExtension`") { root, _ in quoted(((root + "/dir/file.txt") as NSString).deletingPathExtension) },
    TakingRow(name: "`NSString.appendingPathExtension(\"x\")`") { root, _ in quoted(((root + "/dir/file") as NSString).appendingPathExtension("x")) },
    TakingRow(name: "`NSString.fileSystemRepresentation`") { root, _ in quoted(String(cString: ((root + "/dir") as NSString).fileSystemRepresentation)) },
    TakingRow(name: "`NSString.path(withComponents:)` of `pathComponents`") { root, _ in
        quoted(NSString.path(withComponents: ((root + "/dir") as NSString).pathComponents))
    },
]

let givingRows: [GivingRow] = [
    GivingRow(name: "`NSTemporaryDirectory()`") { _ in quoted(NSTemporaryDirectory()) },
    GivingRow(name: "`NSHomeDirectory()`") { _ in quoted(NSHomeDirectory()) },
    GivingRow(name: "`NSHomeDirectoryForUser(nil)`") { _ in quoted(NSHomeDirectoryForUser(nil)) },
    GivingRow(name: "`NSSearchPathForDirectoriesInDomains(.cachesDirectory, .userDomainMask, true)`") { _ in
        describe(NSSearchPathForDirectoriesInDomains(.cachesDirectory, .userDomainMask, true))
    },
    GivingRow(name: "`FileManager.currentDirectoryPath`") { _ in quoted(manager.currentDirectoryPath) },
    GivingRow(name: "`FileManager.temporaryDirectory.path`") { _ in quoted(manager.temporaryDirectory.path) },
    GivingRow(name: "`FileManager.homeDirectoryForCurrentUser.path`") { _ in quoted(manager.homeDirectoryForCurrentUser.path) },
    GivingRow(name: "`urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].path`") { _ in
        quoted(manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.path)
    },
    GivingRow(name: "`ProcessInfo.environment[\"HOME\"]`, `[\"TMPDIR\"]`") { _ in
        quoted(ProcessInfo.processInfo.environment["HOME"]) + ", " + quoted(ProcessInfo.processInfo.environment["TMPDIR"])
    },
    GivingRow(name: "`ProcessInfo.arguments[0]`") { _ in quoted(ProcessInfo.processInfo.arguments.first) },
    GivingRow(name: "`CommandLine.arguments[0]`") { _ in quoted(CommandLine.arguments.first) },
    GivingRow(name: "`Bundle.main.bundlePath`") { _ in quoted(Bundle.main.bundlePath) },
    GivingRow(name: "`Bundle.main.bundleURL.path`") { _ in quoted(Bundle.main.bundleURL.path) },
    GivingRow(name: "`Bundle.main.resourcePath`") { _ in quoted(Bundle.main.resourcePath) },
    GivingRow(name: "`Bundle.main.executablePath`") { _ in quoted(Bundle.main.executablePath) },
    GivingRow(name: "`Bundle.main.executableURL?.path`") { _ in quoted(Bundle.main.executableURL?.path) },
    GivingRow(name: "`Bundle.main.privateFrameworksPath`") { _ in quoted(Bundle.main.privateFrameworksPath) },
    GivingRow(name: "`Bundle.main.builtInPlugInsPath`") { _ in quoted(Bundle.main.builtInPlugInsPath) },
    GivingRow(name: "`Bundle.main.sharedSupportPath`") { _ in quoted(Bundle.main.sharedSupportPath) },
    GivingRow(name: "`URL(fileURLWithPath: \"C:\\\\\")`, `path`") { _ in quoted(URL(fileURLWithPath: "C:\\").path) },
    GivingRow(name: "`URL(fileURLWithPath: \"/C:\")`, `path`, `absoluteString`") { _ in
        quoted(URL(fileURLWithPath: "/C:").path) + ", " + quoted(URL(fileURLWithPath: "/C:").absoluteString)
    },
    GivingRow(name: "`URL(fileURLWithPath: \"/C:/\")`, `path`") { _ in quoted(URL(fileURLWithPath: "/C:/").path) },
    GivingRow(name: "`URL(fileURLWithPath: \"c:/windows\")`, `path`") { _ in quoted(URL(fileURLWithPath: "c:/windows").path) },
    GivingRow(name: "`URL(fileURLWithPath: \"/c:/windows\")`, `path`") { _ in quoted(URL(fileURLWithPath: "/c:/windows").path) },
    GivingRow(name: "`URL(fileURLWithPath: \"\\\\\\\\server\\\\share\\\\x\")`, `path`, `absoluteString`") { _ in
        let url = URL(fileURLWithPath: "\\\\server\\share\\x")
        return quoted(url.path) + ", " + quoted(url.absoluteString)
    },
    GivingRow(name: "`URL(fileURLWithPath: \"//server/share/x\")`, `path`, `absoluteString`") { _ in
        let url = URL(fileURLWithPath: "//server/share/x")
        return quoted(url.path) + ", " + quoted(url.absoluteString)
    },
    GivingRow(name: "`URL(fileURLWithPath: \"/usr/bin/env\")`, `path`, `absoluteString`") { _ in
        let url = URL(fileURLWithPath: "/usr/bin/env")
        return quoted(url.path) + ", " + quoted(url.absoluteString)
    },
    GivingRow(name: "`URL(fileURLWithPath: \"relative/x\")`, `path`") { _ in quoted(URL(fileURLWithPath: "relative/x").path) },
    GivingRow(name: "`NSString(\"/C:\").isAbsolutePath`, `\"/usr\"`, `\"C:\"`, `\"C:x\"`") { _ in
        ["/C:", "/usr", "C:", "C:x"].map { "\(($0 as NSString).isAbsolutePath)" }.joined(separator: ", ")
    },
    GivingRow(name: "`NSString(\"~/x\").expandingTildeInPath`") { _ in quoted(("~/x" as NSString).expandingTildeInPath) },
    GivingRow(name: "`NSString(\"/C:/Users\").deletingLastPathComponent`, twice") { _ in
        let once = ("/C:/Users" as NSString).deletingLastPathComponent
        return quoted(once) + ", " + quoted((once as NSString).deletingLastPathComponent)
    },
    GivingRow(name: "`fileExists(atPath: \"/C:\")`, `\"/C:/\"`, `\"C:\"`") { _ in
        ["/C:", "/C:/", "C:"].map { "\(manager.fileExists(atPath: $0))" }.joined(separator: ", ")
    },
]

// MARK: Running

func runRow(_ name: String, root: String) -> String {
    if let row = takingRows.first(where: { $0.name == name }) {
        let windows = row.body(root, "w")
        let mac = row.body("/" + root, "m")
        let macBackslashes = row.body("/" + root.replacingOccurrences(of: "/", with: "\\"), "b")
        return "| \(row.name) | \(windows) | \(mac) | \(macBackslashes) |"
    }
    if let row = givingRows.first(where: { $0.name == name }) {
        return "| \(row.name) | \(row.body(root)) |"
    }
    return "| \(name) | unknown row |"
}

let arguments = CommandLine.arguments
if arguments.count == 4, arguments[1] == "--row" {
    FileHandle.standardOutput.write(Data((runRow(arguments[2], root: arguments[3]) + "\n").utf8))
    exit(0)
}

let root = try makeFixture()
defer { try? FileManager.default.removeItem(atPath: root) }

/// Runs one row in a child process of this program, so that a trap is a result.
func child(_ name: String) -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    process.arguments = ["--row", name, root]
    let output = Pipe()
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return "| \(name) | could not run: \(error) |" }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    if process.terminationStatus != 0 || text.isEmpty {
        return "| \(name) | traps (exit \(String(UInt32(bitPattern: process.terminationStatus), radix: 16))) | | |"
    }
    return text
}

print("Root: " + show(root))
print("")
print(#"| Takes a path | Given `C:/…` | Given `/C:/…` | Given `/C:\…` |"#)
print("| --- | --- | --- | --- |")
for row in takingRows { print(child(row.name)) }
print("")
print("| Gives a path | Gives |")
print("| --- | --- |")
for row in givingRows { print(child(row.name)) }
