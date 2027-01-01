import Foundation
import WinSDK
import WSUDarwin
import XCTest

/// Paths in a Mac app's form, `/C:/...`: Docs/path-form.md. The conversion
/// in both directions, and the Darwin calls that give paths (they give that
/// form) and take them (they take it as well as Windows' forms).
final class PathFormTests: DarwinTestCase {
    // MARK: The conversion

    func testAMacFormPathLosesItsFirstSlashAndNothingElseChanges() {
        XCTAssertEqual(_wsuWin32Path("/C:/Users/me"), "C:/Users/me")
        XCTAssertEqual(_wsuWin32Path("/c:/Users/me"), "c:/Users/me")
        XCTAssertEqual(_wsuWin32Path(#"/C:\Users\me"#), #"C:\Users\me"#)
        XCTAssertEqual(_wsuWin32Path("/C:/"), "C:/")
        XCTAssertEqual(_wsuWin32Path("/D:/a b/ü.txt"), "D:/a b/ü.txt")
        // The drive alone is its root: `C:` would be the drive's current directory.
        XCTAssertEqual(_wsuWin32Path("/C:"), "C:/")
        for unchanged in [
            "C:/Users/me", #"C:\Users\me"#, "C:", "/usr/bin/env", "/c/Users/me", "/c", "/", "", "relative/x",
            #"\C:\x"#, "//server/share/x", #"\\server\share"#, #"\\?\C:\x"#, "--output=x", "OUT=x", " x/y",
        ] {
            XCTAssertEqual(_wsuWin32Path(unchanged), unchanged, unchanged)
        }
        // Anything else that holds a colon is a path with a name that holds
        // one, which Windows takes written otherwise (NameFormTests): only
        // `/X:/` is a drive. A text that merely holds a path is
        // `_wsuWin32Text`'s, below.
        for (path, written) in [
            ("C:name", #".\C"# + "\u{A789}name"), ("/C:name", #"\C"# + "\u{A789}name"), ("/CD:/x", #"\CD"# + "\u{A789}" + #"\x"#),
            ("/1:/x", #"\1"# + "\u{A789}" + #"\x"#), ("/é:/x", #"\é"# + "\u{A789}" + #"\x"#),
        ] {
            XCTAssertEqual(_wsuWin32Path(path), written, path)
        }
    }

    func testAnAbsoluteDrivePathIsGivenOutInTheMacForm() {
        XCTAssertEqual(_wsuMacPath(#"C:\Users\me"#), "/C:/Users/me")
        XCTAssertEqual(_wsuMacPath("C:/Users/me"), "/C:/Users/me")
        XCTAssertEqual(_wsuMacPath("c:/windows"), "/c:/windows")
        XCTAssertEqual(_wsuMacPath(#"C:\"#), "/C:/")
        XCTAssertEqual(_wsuMacPath(#"C:\Users\me\AppData\Local\Temp\"#), "/C:/Users/me/AppData/Local/Temp/")
        XCTAssertEqual(_wsuMacPath(#"/C:\Users\me"#), "/C:/Users/me")
        XCTAssertEqual(_wsuMacPath(#"\\server\share\x"#), "//server/share/x")
        for unchanged in [
            "/C:/Users/me", "/C:", "/usr/bin", "//server/share/x", #"relative\x"#, "C:", "C:name", #"\\?\C:\x"#,
            #"\\.\pipe\lad"#, "", "~/x", "~",
        ] {
            XCTAssertEqual(_wsuMacPath(unchanged), unchanged, unchanged)
        }
    }

    func testAPathEmbeddedInATextLosesItsFirstSlash() {
        // Claude Code's --mcp-config, as LAD writes it with `.withoutEscapingSlashes`.
        XCTAssertEqual(
            _wsuWin32Text(#"{"mcpServers":{"lad":{"args":["/C:/LAD/Engine/agent_server.py","--workspace","/C:/Users/me/ws"],"command":"/C:/rt/venv/bin/python","type":"stdio"}}}"#),
            #"{"mcpServers":{"lad":{"args":["C:/LAD/Engine/agent_server.py","--workspace","C:/Users/me/ws"],"command":"C:/rt/venv/bin/python","type":"stdio"}}}"#)
        // JSON's escaped slashes, as JSONSerialization writes them by default.
        XCTAssertEqual(_wsuWin32Text(#"{"cwd":"\/C:\/Users\/me","roots":["\/D:\/x"]}"#), #"{"cwd":"C:\/Users\/me","roots":["D:\/x"]}"#)
        // Quoted, after `=`, after `:`, in a list, in brackets, after whitespace, at the start, alone.
        XCTAssertEqual(_wsuWin32Text("--output=/C:/out"), "--output=C:/out")
        XCTAssertEqual(_wsuWin32Text("'/C:/a b' \"/D:\\x\""), "'C:/a b' \"D:\\x\"")
        XCTAssertEqual(_wsuWin32Text("a=/C:/x,b=/C:/y"), "a=C:/x,b=C:/y")
        XCTAssertEqual(_wsuWin32Text("list:/C:/a:/D:/b"), "list:C:/a:D:/b")
        XCTAssertEqual(_wsuWin32Text("(/C:/a) [/C:/b] {/C:/c}"), "(C:/a) [C:/b] {C:/c}")
        XCTAssertEqual(_wsuWin32Text("TASK WORKSPACE: /C:/Users/me/ws\nLAD PYTHON RUNTIME:\t/C:/rt/python"),
                       "TASK WORKSPACE: C:/Users/me/ws\nLAD PYTHON RUNTIME:\tC:/rt/python")
        XCTAssertEqual(_wsuWin32Text("/C:/x"), "C:/x")
        XCTAssertEqual(_wsuWin32Text("/C:"), "C:/")
        XCTAssertEqual(_wsuWin32Text("root=/C:"), "root=C:/")
        // Left alone: a URL, a slash after a letter, digit or slash, no drive, a longer name, a colon not followed by a separator.
        for unchanged in [
            "file:///C:/x", "http://host/C:/x", "a/C:/x", "1/C:/x", "//C:/x", "/usr/bin:/bin", "/c/Users/me", "/CD:/x",
            "/C:name", "x /C:y", "C:/already", #"C:\already"#, "", "no path here", "/é:/x", #"x\/C:x"#, #"a\/C:\/x"#,
        ] {
            XCTAssertEqual(_wsuWin32Text(unchanged), unchanged, unchanged)
        }
        // Text that is not ASCII around a path is kept.
        XCTAssertEqual(_wsuWin32Text("Ø /C:/ü/ß ×"), "Ø C:/ü/ß ×")
    }

    // MARK: A Mac's /tmp

    /// The user's temporary folder as the conversion writes it.
    private var temporary: String { _wsuMacTemporaryFolder() }

    func testTheTemporaryFolderIsTheUsersInTheDisksSpelling() throws {
        let folder = temporary
        XCTAssertFalse(folder.contains("\\") || folder.hasSuffix("/"), folder)
        let head = Array(folder.utf8.prefix(3))
        XCTAssertTrue(head.count == 3 && head[0] >= UInt8(ascii: "A") && head[0] <= UInt8(ascii: "Z") && head[1] == UInt8(ascii: ":"),
                      "an upper-case drive letter: \(folder)")
        // The same folder as Foundation's, the item itself.
        var mine = stat(), foundations = stat()
        XCTAssertEqual(lstat(folder, &mine), 0, "errno \(errno)")
        XCTAssertEqual(lstat(NSTemporaryDirectory(), &foundations), 0, "errno \(errno)")
        XCTAssertEqual(mine.st_ino, foundations.st_ino)
        XCTAssertEqual(try XCTUnwrap(resolved(folder)), try XCTUnwrap(resolved("/tmp")))
    }

    func testAPathInAMacsTemporaryFolderIsInTheUsersTemporaryFolder() {
        let folder = temporary
        XCTAssertEqual(_wsuWin32Path("/tmp/x.png"), folder + "/x.png")
        XCTAssertEqual(_wsuWin32Path("/private/tmp/a b/ü.txt"), folder + "/a b/ü.txt")
        XCTAssertEqual(_wsuWin32Path("/var/tmp/x"), folder + "/x")
        XCTAssertEqual(_wsuWin32Path("/private/var/tmp/x/"), folder + "/x/")
        XCTAssertEqual(_wsuWin32Path("/tmp"), folder)
        XCTAssertEqual(_wsuWin32Path("/tmp/"), folder + "/")
        // The system's spelling of the same path, as Windows Foundation's
        // withUnsafeFileSystemRepresentation gives it.
        XCTAssertEqual(_wsuWin32Path(#"\tmp\x.png"#), folder + #"\x.png"#)
        XCTAssertEqual(_wsuWin32Path(#"\private\tmp"#), folder)
        XCTAssertEqual(_wsuTemporaryFolderPath(forMacPath: "/tmp/x"), folder + "/x")
        for unchanged in [
            "/tmpx", "/tmp.x", "tmp/x", "/private", "/private/tmpx", "/var", "/var/tmpx", "/usr/tmp/x", "/private/var/tmp2",
            "/Users/me/tmp", "//tmp/x", "/TMP/x", "~/tmp", "",
        ] {
            XCTAssertEqual(_wsuWin32Path(unchanged), unchanged, unchanged)
            XCTAssertNil(_wsuTemporaryFolderPath(forMacPath: unchanged), unchanged)
        }
        // Code that compares paths as text keeps /tmp as written.
        XCTAssertEqual(_wsuWin32DrivePath("/tmp/x"), "/tmp/x")
        XCTAssertEqual(_wsuWin32DrivePath("/C:/x"), "C:/x")
    }

    func testAPathInAMacsApplicationIsInTheBundleThatStandsForIt() {
        let saved = _wsuMacApplicationResolver
        defer { _wsuMacApplicationResolver = saved }
        XCTAssertNil(saved, "without AppKit nothing answers for a Mac's applications")
        XCTAssertEqual(_wsuWin32Path("/System/Applications/TextEdit.app"), "/System/Applications/TextEdit.app")

        // A resolver that puts each application under a folder of its own,
        // except one that nothing plays.
        _wsuMacApplicationResolver = { bundle in bundle.hasSuffix("Nothing.app") ? nil : "C:/Stand-ins" + bundle }
        XCTAssertEqual(_wsuWin32Path("/System/Applications/TextEdit.app"), "C:/Stand-ins/System/Applications/TextEdit.app")
        XCTAssertEqual(_wsuWin32Path("/System/Applications/TextEdit.app/Contents/Info.plist"),
                       "C:/Stand-ins/System/Applications/TextEdit.app/Contents/Info.plist")
        XCTAssertEqual(_wsuWin32Path("/Applications/Safari.app/"), "C:/Stand-ins/Applications/Safari.app/")
        XCTAssertEqual(_wsuWin32Path("/Applications/Utilities/Terminal.app"), "C:/Stand-ins/Applications/Utilities/Terminal.app")
        XCTAssertEqual(_wsuWin32Path("/System/Applications/Utilities/Terminal.app"),
                       "C:/Stand-ins/System/Applications/Utilities/Terminal.app")
        XCTAssertEqual(_wsuWin32Path("/System/Library/CoreServices/Applications/Archive Utility.app"),
                       "C:/Stand-ins/System/Library/CoreServices/Applications/Archive Utility.app")
        // A Mac's disk compares names without regard to case; the system's spelling is read alike.
        XCTAssertEqual(_wsuWin32Path("/applications/TEXTEDIT.APP"), "C:/Stand-ins/Applications/TEXTEDIT.APP")
        XCTAssertEqual(_wsuWin32Path(#"\System\Applications\TextEdit.app\Contents"#),
                       "C:/Stand-ins/System/Applications/TextEdit.app" + #"\Contents"#)
        XCTAssertEqual(_wsuMacApplicationPath(forMacPath: "/Applications/Safari.app"), "C:/Stand-ins/Applications/Safari.app")
        for unchanged in [
            "/Applications/Nothing.app", "/Applications", "/Applications/", "/Applications/TextEdit", "/Applications/x.apps",
            "/Applications/.app", "/Applications/Folder/TextEdit.app", "/Users/me/Applications/TextEdit.app",
            "Applications/TextEdit.app", "/System/TextEdit.app", "/Library/TextEdit.app", "/C:/Applications/TextEdit.app",
            "/tmp/TextEdit.app", "",
        ] {
            XCTAssertNil(_wsuMacApplicationPath(forMacPath: unchanged), unchanged)
        }
        XCTAssertEqual(_wsuWin32Path("/Applications/Nothing.app"), "/Applications/Nothing.app")
        XCTAssertEqual(_wsuWin32Path("/C:/Applications/TextEdit.app"), "C:/Applications/TextEdit.app")
    }

    func testAPathInAMacsTemporaryFolderInAChildsTextIsInTheUsersTemporaryFolder() {
        let folder = _wsuMacTemporaryFolder(forText: true)
        func child(_ text: String) -> String { _wsuWin32Text(text, includingTemporaryFolder: true) }
        // The whole text, and what follows an `=` in it.
        XCTAssertEqual(child("/tmp/x"), folder + "/x")
        XCTAssertEqual(child("/tmp"), folder)
        XCTAssertEqual(child("/private/var/tmp/a b/c.txt"), folder + "/a b/c.txt")
        XCTAssertEqual(child(#"\/tmp\/x"#), folder + #"\/x"#)
        XCTAssertEqual(child("--out=/tmp/x"), "--out=" + folder + "/x")
        XCTAssertEqual(child("TMPDIR=/private/tmp"), "TMPDIR=" + folder)
        XCTAssertEqual(child("a=/tmp/x b=/var/tmp;c=\\/tmp\\/y"), "a=" + folder + "/x b=" + folder + ";c=" + folder + "\\/y")
        // Only the start of the text: what follows it in the same text is not another.
        XCTAssertEqual(child("/tmp/a /tmp/b"), folder + "/a /tmp/b")
        // Nowhere else: after whitespace, a quote, a colon, a bracket or a
        // comma, /tmp may be a word of a message, a path on another machine
        // or part of an address, and is left as written. A drive path beside
        // it is converted as before.
        for unchanged in [
            #"{"a":"/private/tmp/x","b":"/var/tmp"}"#, #"{"a":"\/tmp\/x"}"#, "cat '/tmp/a b' /private/var/tmp;", "(/tmp) [/tmp/x] {/tmp}",
            "host:/tmp/x", "user@host:/private/tmp", "save it to /tmp/out", "fix /tmp handling", "https://host/?next=x&dir:/tmp/x",
            "a,/tmp/x", "sh -c 'ls /tmp/x'",
            "/tmpx", "/tmp.x", "a/tmp/x", "file:///tmp/x", "http://host/tmp/x", "x/private/tmp", "/private/tmpx", "tmp",
            #"\tmp\x"#, "/usr/tmp", "x==/tmpx",
        ] {
            XCTAssertEqual(child(unchanged), unchanged, unchanged)
        }
        XCTAssertEqual(child("list /tmp:/C:/y '/C:/z' /tmp/w"), "list /tmp:C:/y 'C:/z' /tmp/w")
        // An adapter's message keeps /tmp as written; its drive paths are converted as before.
        XCTAssertEqual(_wsuWin32Text(#"{"a":"/tmp/x","b":"/C:/y"}"#), #"{"a":"/tmp/x","b":"C:/y"}"#)
    }

    func testATemporaryFolderWithASpaceIsGivenToATextByItsShortName() throws {
        // A temporary folder of the test's own, with a space in its name, as a user's might have.
        let spaced = folder.appendingPathComponent("a b \(UUID().uuidString.prefix(4))")
        try FileManager.default.createDirectory(at: spaced, withIntermediateDirectories: true)
        let original = ProcessInfo.processInfo.environment["TMP"]
        XCTAssertTrue(SetEnvironmentVariableW(Array("TMP".utf16) + [0], Array(Self.fileSystemPath(spaced).utf16) + [0]))
        defer {
            _ = original.map { SetEnvironmentVariableW(Array("TMP".utf16) + [0], Array($0.utf16) + [0]) }
                ?? SetEnvironmentVariableW(Array("TMP".utf16) + [0], nil)
        }
        let long = _wsuMacTemporaryFolder()
        XCTAssertTrue(long.hasSuffix("/" + spaced.lastPathComponent), long)
        XCTAssertEqual(_wsuWin32Path("/tmp/x"), long + "/x", "Win32 is given the long name")
        var buffer = [WCHAR](repeating: 0, count: 1024)
        let length = GetShortPathNameW(Array(Self.fileSystemPath(spaced).utf16) + [0], &buffer, DWORD(buffer.count))
        let short = String(decoding: buffer.prefix(Int(length)), as: UTF16.self).replacingOccurrences(of: "\\", with: "/")
        let expected = length > 0 && !short.contains(" ") ? short : long
        XCTAssertEqual(_wsuMacTemporaryFolder(forText: true).lowercased(), expected.lowercased())
        XCTAssertEqual(_wsuWin32Text("--scratch=/tmp/x --keep", includingTemporaryFolder: true).lowercased(),
                       "--scratch=\(expected)/x --keep".lowercased())
    }

    func testDarwinCallsReachAMacsTemporaryFolder() throws {
        // A folder of the test's own in the user's temporary folder, named through /tmp.
        let name = "WSUDarwinTmp-\(UUID().uuidString.prefix(8))"
        XCTAssertEqual(mkdirat(AT_FDCWD, "/tmp/" + name, 0o700), 0, "errno \(errno)")
        defer {
            _ = unlinkat(AT_FDCWD, "/private/tmp/" + name + "/file.txt", 0)
            _ = unlinkat(AT_FDCWD, "/tmp/" + name, AT_REMOVEDIR)
            XCTAssertFalse(FileManager.default.fileExists(atPath: temporary + "/" + name))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: temporary + "/" + name))
        let descriptor = open("/private/tmp/" + name + "/file.txt", O_WRONLY | O_CREAT | O_EXCL, 0o600)
        XCTAssertGreaterThanOrEqual(descriptor, 0, "errno \(errno)")
        if descriptor >= 0 {
            XCTAssertEqual(write(descriptor, "hello", 5), 5)
            close(descriptor)
        }
        XCTAssertEqual(try String(contentsOfFile: temporary + "/" + name + "/file.txt", encoding: .utf8), "hello")
        // The system's spelling of the same path reaches it too, as Mac code passes
        // `withUnsafeFileSystemRepresentation` to a call.
        let url = URL(fileURLWithPath: "/tmp/" + name + "/file.txt")
        var info = stat()
        XCTAssertEqual(url.withUnsafeFileSystemRepresentation { lstat($0!, &info) }, 0, "errno \(errno)")
        XCTAssertEqual(info.st_size, 5)
        // realpath follows the link, as a Mac's does (/private/tmp/...): to the
        // user's temporary folder, in a Mac app's form.
        let real = try XCTUnwrap(resolved("/tmp/" + name + "/file.txt"))
        XCTAssertEqual(real.lowercased(), ("/" + temporary + "/" + name + "/file.txt").lowercased())
        XCTAssertFalse(FileManager.default.fileExists(atPath: #"\tmp"#), "nothing at the root of the drive")
    }

    func testTheTwoUndoEachOther() {
        for path in ["C:/Users/me/a b", "D:/x", "C:/", "z:/lower"] {
            XCTAssertEqual(_wsuWin32Path(_wsuMacPath(path)), path)
            XCTAssertEqual(_wsuMacPath(_wsuWin32Path("/" + path)), "/" + path)
        }
    }

    // MARK: What Darwin gives

    private var macFolder: String { "/" + folder.path }

    private func resolved(_ path: String) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard realpath(path, &buffer) != nil else { return nil }
        return String(cString: buffer)
    }

    func testRealpathGivesTheMacForm() throws {
        try make("file.txt", containing: "x")
        let expected = try XCTUnwrap(resolved(path("file.txt")))
        XCTAssertTrue(expected.hasPrefix("/"), expected)
        XCTAssertFalse(expected.contains("\\"), expected)
        let drive = Array(expected.utf8)
        XCTAssertTrue(drive.count > 4 && drive[1] >= UInt8(ascii: "A") && drive[1] <= UInt8(ascii: "Z") && drive[2] == UInt8(ascii: ":")
                      && drive[3] == UInt8(ascii: "/"), "an upper-case drive letter: \(expected)")
        XCTAssertTrue(expected.hasSuffix("/file.txt"), expected)
        // The same whatever form it is given, and the same as a Mac's: a file URL of it has that path.
        XCTAssertEqual(resolved(macFolder + "/file.txt"), expected)
        XCTAssertEqual(resolved(path("file.txt").replacingOccurrences(of: "\\", with: "/")), expected)
        XCTAssertEqual("/" + URL(fileURLWithPath: expected).path, expected)
        // Memory from malloc when no buffer is given.
        let allocated = try XCTUnwrap(realpath(macFolder + "/file.txt", nil))
        XCTAssertEqual(String(cString: allocated), expected)
        free(allocated)
    }

    func testGetcwdGivesTheMacForm() throws {
        let original = FileManager.default.currentDirectoryPath
        defer { _ = FileManager.default.changeCurrentDirectoryPath(original) }
        XCTAssertTrue(FileManager.default.changeCurrentDirectoryPath(path("")))
        let expected = try XCTUnwrap(resolved(path("")))

        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        XCTAssertNotNil(WSUDarwin.getcwd(&buffer, buffer.count), "errno \(errno)")
        let directory = String(cString: buffer)
        XCTAssertEqual(directory.lowercased(), expected.lowercased())
        XCTAssertTrue(directory.hasPrefix("/") && !directory.contains("\\"), directory)

        let allocated = try XCTUnwrap(WSUDarwin.getcwd(nil, 0))
        XCTAssertEqual(String(cString: allocated), directory)
        free(allocated)

        var small = [CChar](repeating: 0, count: 4)
        XCTAssertNil(WSUDarwin.getcwd(&small, small.count))
        XCTAssertEqual(errno, WSUDarwin.ERANGE)
        XCTAssertNil(WSUDarwin.getcwd(&small, 0))
        XCTAssertEqual(errno, WSUDarwin.EINVAL)
    }

    func testMkdtempMakesAPrivateDirectoryFromATemplateInEitherForm() throws {
        for prefix in [macFolder, folder.path, path("")] {
            var template = Array((prefix + "/made-XXXXXX").utf8CString)
            let made = try XCTUnwrap(mkdtemp(&template), "errno \(errno) for \(prefix)")
            let name = String(cString: made)
            XCTAssertTrue(name.hasPrefix(prefix + "/made-"), name)
            XCTAssertFalse(name.hasSuffix("XXXXXX"), name)
            var info = stat()
            XCTAssertEqual(lstat(name, &info), 0, "errno \(errno)")
            XCTAssertEqual(info.st_mode & S_IFMT, S_IFDIR)
            XCTAssertEqual(info.st_mode & 0o777, 0o700)
        }
        var noTemplate = Array((macFolder + "/plain").utf8CString)
        XCTAssertNil(mkdtemp(&noTemplate))
        XCTAssertEqual(errno, WSUDarwin.EINVAL)
    }

    // MARK: What Darwin takes

    func testCallsTakeTheMacForm() throws {
        try make("file.txt", containing: "hello")
        let descriptor = open(macFolder + "/file.txt", O_RDONLY)
        XCTAssertGreaterThanOrEqual(descriptor, 0, "errno \(errno)")
        if descriptor >= 0 {
            var bytes = [UInt8](repeating: 0, count: 5)
            XCTAssertEqual(read(descriptor, &bytes, 5), 5)
            XCTAssertEqual(String(decoding: bytes, as: UTF8.self), "hello")
            close(descriptor)
        }
        XCTAssertEqual(mkdirat(AT_FDCWD, macFolder + "/made", 0o700), 0, "errno \(errno)")
        // In a path in a Mac app's form only `/` separates: a `\` is part of a name (NameFormTests).
        XCTAssertEqual(rename(macFolder + "/file.txt", macFolder + "/made/moved.txt"), 0, "errno \(errno)")
        var info = stat()
        XCTAssertEqual(lstat(macFolder + "/made/moved.txt", &info), 0, "errno \(errno)")
        XCTAssertEqual(unlinkat(AT_FDCWD, macFolder + "/made/moved.txt", 0), 0, "errno \(errno)")
    }

    func testTheDriveAloneIsItsRoot() throws {
        let drive = String(try XCTUnwrap(resolved(path(""))).prefix(3))  // "/C:"
        var root = stat(), alone = stat()
        XCTAssertEqual(lstat(drive + "/", &root), 0, "errno \(errno)")
        XCTAssertEqual(lstat(drive, &alone), 0, "errno \(errno)")
        XCTAssertEqual(alone.st_ino, root.st_ino, "\(drive) is the root of its drive, not the drive's current directory")
        XCTAssertEqual(resolved(drive), drive + "/")
    }
}
