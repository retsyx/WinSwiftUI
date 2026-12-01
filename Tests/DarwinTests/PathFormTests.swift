import Foundation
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
            "C:/Users/me", #"C:\Users\me"#, "C:", "C:name", "/usr/bin/env", "/c/Users/me", "/c", "/", "", "relative/x",
            "/C:name", "/CD:/x", "/1:/x", "/é:/x", #"\C:\x"#, "//server/share/x", #"\\server\share"#, #"\\?\C:\x"#,
            "--output=/C:/x", "OUT=/C:/x", " /C:/x", "file:///C:/x",
        ] {
            XCTAssertEqual(_wsuWin32Path(unchanged), unchanged, unchanged)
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
        XCTAssertEqual(rename(macFolder + "/file.txt", macFolder + #"\made\moved.txt"#), 0, "errno \(errno)")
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
