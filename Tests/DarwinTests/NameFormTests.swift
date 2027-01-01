import Foundation
import WinSDK
@testable import WSUDarwin
import XCTest

/// Names Windows refuses (NameForm.swift; Docs/path-form.md, "Names Windows
/// refuses"): each forbidden character written as the one that looks like
/// it, one to one, in the paths that hold a Mac app's names and no others,
/// and through the Darwin calls onto the disk and back.
final class NameFormTests: DarwinTestCase {
    private let joiner = "\u{2060}"

    // MARK: One name

    func testEachForbiddenCharacterIsWrittenAsTheOneThatLooksLikeIt() {
        for (name, written) in [
            ("3\" bracket", "3\u{02BA} bracket"), ("star*", "star\u{2217}"), ("Lid?", "Lid\u{097D}"), ("a<b>c", "a\u{02C2}b\u{02C3}c"),
            ("A|B", "A\u{239C}B"), ("Bob's \\lid", "Bob's \u{29F5}lid"), ("a:b", "a\u{A789}b"), ("tab\tname", "tab\u{2409}name"),
            ("\u{01}\u{1F}", "\u{2401}\u{241F}"), ("dot.", "dot\u{2024}"), ("space ", "space\u{2004}"), ("dots...", "dots..\u{2024}"),
            ("a. .", "a. \u{2024}"), (" ", "\u{2004}"), ("...", "..\u{2024}"),
            ("What? \"A|B\" <C> * D", "What\u{097D} \u{02BA}A\u{239C}B\u{02BA} \u{02C2}C\u{02C3} \u{2217} D"),
        ] {
            XCTAssertEqual(_wsuWindowsName(name), written, name.debugDescription)
            XCTAssertEqual(_wsuMacName(written), name, name.debugDescription)
        }
        // A dot or a space that is not the name's last is the name's own, and so are `.` and `..`.
        for name in ["a.b", "a b", ". hidden", ".", "..", "v1.2 (3)", "a.b.c d"] {
            XCTAssertEqual(_wsuWindowsName(name), name, name)
            XCTAssertEqual(_wsuMacName(name), name, name)
        }
    }

    func testANameThatHoldsALookAlikeIsWrittenWithAJoinerAndComesBack() {
        for (name, written) in [
            ("a\u{A789}b", "a\(joiner)\u{A789}b"), ("\u{02BA}", "\(joiner)\u{02BA}"), ("a\u{2409}", "a\(joiner)\u{2409}"),
            // The last dot's and the last space's only at the end.
            ("a\u{2024}", "a\(joiner)\u{2024}"), ("a\u{2004}", "a\(joiner)\u{2004}"), ("a\u{2024}b", "a\u{2024}b"), ("a\u{2004}b", "a\u{2004}b"),
            // A joiner is the name's own, but before a forbidden character or a look-alike it is doubled.
            ("a\(joiner)b", "a\(joiner)b"), ("\(joiner)", "\(joiner)"), ("a\(joiner)", "a\(joiner)"),
            ("a\(joiner):b", "a\(joiner)\(joiner)\u{A789}b"), ("a\(joiner)\u{A789}b", "a\(joiner)\(joiner)\(joiner)\u{A789}b"),
            ("a\(joiner)\(joiner):", "a\(joiner)\(joiner)\(joiner)\(joiner)\u{A789}"), ("a\(joiner).", "a\(joiner)\(joiner)\u{2024}"),
        ] {
            XCTAssertEqual(_wsuWindowsName(name), written, name.unicodeScalars.map { String($0.value, radix: 16) }.joined(separator: " "))
            XCTAssertEqual(_wsuMacName(written), name, written.unicodeScalars.map { String($0.value, radix: 16) }.joined(separator: " "))
        }
    }

    /// Every Mac name has one written name, which Windows takes, and every
    /// name Windows takes is the written form of one Mac name: both ways
    /// over names made of the characters that matter and a few that do not.
    func testTheWritingIsOneToOneBothWays() {
        let pieces = ["a", "B", ".", " ", ":", "\"", "?", "\\", "\t", joiner, "\u{A789}", "\u{2024}", "\u{2004}", "\u{02BA}", "\u{2409}", "é", "\u{05D0}"]
        var generator = SystemRandomNumberGenerator()
        var seen: [String: String] = [:]
        for _ in 0..<20_000 {
            let name = (0..<Int.random(in: 1...7, using: &generator)).map { _ in pieces.randomElement(using: &generator)! }.joined()
            guard name != ".", name != ".." else { continue }
            let written = _wsuWindowsName(name)
            XCTAssertEqual(_wsuMacName(written), name, name.debugDescription)
            XCTAssertTrue(isTaken(written), "\(name.debugDescription) is written \(written.debugDescription)")
            if let other = seen[written] { XCTAssertEqual(other, name, "two names are written \(written.debugDescription)") }
            seen[written] = name
        }
        // The other way: names Windows takes, with look-alikes and joiners anywhere.
        let taken = ["a", "B", ".", " ", joiner, "\u{A789}", "\u{2024}", "\u{2004}", "\u{02BA}", "\u{2409}", "é"]
        for _ in 0..<20_000 {
            let written = (0..<Int.random(in: 1...7, using: &generator)).map { _ in taken.randomElement(using: &generator)! }.joined()
            // Two names are the written form of none: they would be `.` and `..`.
            guard isTaken(written), written != "\u{2024}", written != ".\u{2024}" else { continue }
            XCTAssertEqual(_wsuWindowsName(_wsuMacName(written)), written, written.debugDescription)
        }
        XCTAssertEqual(_wsuMacName("\u{2024}"), "\u{2024}")
        XCTAssertEqual(_wsuMacName(".\u{2024}"), ".\u{2024}")
        XCTAssertEqual(_wsuMacPath("C:/x/\u{2024}/.\u{2024}"), "/C:/x/\u{2024}/.\u{2024}")
    }

    /// Whether Windows takes a name as it stands: nothing it forbids, and no dot or space at its end.
    private func isTaken(_ name: String) -> Bool {
        guard let last = name.unicodeScalars.last, last != ".", last != " " else { return false }
        return !name.unicodeScalars.contains { $0.value < 0x20 || "\"*?<>|\\:/".unicodeScalars.contains($0) }
    }

    /// Requirement: nothing already on the disk changes its meaning. Names of
    /// letters, digits, `-`, `_`, `(`, `)` and spaces inside, in every
    /// language, give byte for byte the paths they gave before.
    func testOrdinaryNamesInEveryLanguageAreLeftByteForByte() {
        let words = [
            "Bracket", "bracket v2", "Shelf holder (2)", "lid-top_final", "Untitled design", "Gehäuse", "Café holder", "Größe 2",
            "Cafe\u{301} holder", "A\u{30A}ngstro\u{308}m", "n\u{303}andu\u{301}", "한글 부품", "ガイド 1 4", "部品（試作）", "設計図－最終", "ｶﾞｲﾄﾞ", "零件 二",
            "פרויקט חדש", "מדף (2)", "مشروع جديد", "Проект 2", "Ελληνικά", "ไทย ชิ้นส่วน", "हिन्दी भाग", "தமிழ்", "বাংলা", "Tiếng Việt", "İstanbul",
            "🙂 part", "👩\u{200D}🔧 jig", "🇮🇱 flag", "👍🏽 ok", "✅ done", "naïve “quoted” name", "dash – and — and …", "l’apostrophe", "a’b", "½ inch",
            "3″ bracket", "10° wedge", "R&D", "50% scale", "a+b=c", "x,y;z", "[draft]", "{set}", "#1", "@home", "~backup", "$cost", "a'b", "a`b",
            "version 1.2.3", "a.b.c", ".hidden", "..double", "Con", "Connector", "Console 2", "Component", "COMET", "Comma", "auxiliary", "Nullify",
            "print", "LPTX", "nul1", "com", "Contents", "config", "common", "clock", "null", "aux-1", "prn2x", "lpt", "CONx",
            "a\u{200C}b", "נמי\u{200C}خواهم", "क\u{94D}\u{200D}ष", "e\u{301}\u{302}", "ǀ click", "ʔ glottal", "aːb",
        ]
        var names: [String] = []
        for word in words {
            names += [word, word + ".lad", word + " copy", word + " (3).step", "a " + word, word + "_" + word]
        }
        XCTAssertGreaterThan(names.count, 400)
        for name in names {
            XCTAssertEqual(_wsuWindowsName(name), name, name)
            XCTAssertEqual(_wsuMacName(name), name, name)
            XCTAssertEqual(Array(_wsuWin32Path("/C:/Users/me/LAD/\(name)").utf8), Array("C:/Users/me/LAD/\(name)".utf8), name)
            XCTAssertEqual(Array(_wsuWin32Path("/C:/Users/me/\(name)/x.json").utf8), Array("C:/Users/me/\(name)/x.json".utf8), name)
            XCTAssertEqual(Array(_wsuExtendedPath("/C:/Users/me/LAD/\(name)").utf8), Array(#"\\?\C:\Users\me\LAD\\#(name)"#.utf8), name)
            XCTAssertEqual(Array(_wsuMacPath(#"C:\Users\me\LAD\\#(name)"#).utf8), Array("/C:/Users/me/LAD/\(name)".utf8), name)
            XCTAssertEqual(Array(_wsuMacPath("C:/Users/me/LAD/\(name)").utf8), Array("/C:/Users/me/LAD/\(name)".utf8), name)
            XCTAssertNil(_wsuWindowsNames(inURLPath: "C:/Users/me/LAD/\(name)"), name)
            XCTAssertEqual(_wsuWin32Path(name), name, name)
            XCTAssertEqual(_wsuWin32Path("sub/\(name)"), "sub/\(name)", name)
            XCTAssertEqual(_wsuWin32Path("/tmp/\(name)"), _wsuMacTemporaryFolder() + "/\(name)", name)
        }
    }

    // MARK: Which paths hold a Mac app's names

    func testAPathInAMacAppsFormHoldsMacNames() {
        XCTAssertEqual(_wsuWin32Path("/C:/x/a:b"), "C:/x/a\u{A789}b")
        XCTAssertEqual(_wsuWin32Path("/C:/x/Bob's \\lid.step"), "C:/x/Bob's \u{29F5}lid.step")
        XCTAssertEqual(_wsuWin32Path("/C:/3\" rack/Lid?/A|B.lad"), "C:/3\u{02BA} rack/Lid\u{097D}/A\u{239C}B.lad")
        // The drive's colon, `.` and `..` are never names.
        XCTAssertEqual(_wsuWin32Path("/C:/x/./../y./z"), "C:/x/./../y\u{2024}/z")
        XCTAssertEqual(_wsuWin32Path("/c:/a:b/"), "c:/a\u{A789}b/")
        XCTAssertEqual(_wsuWin32Path("/C:/x/\(joiner)a:b"), "C:/x/\(joiner)a\u{A789}b")
        XCTAssertEqual(_wsuWin32Path("/C:/x/a\(joiner):b"), "C:/x/a\(joiner)\(joiner)\u{A789}b")
        XCTAssertEqual(_wsuWin32Path("/C:/x/a\u{A789}b"), "C:/x/a\(joiner)\u{A789}b")
        // A path with no drive, and a relative one: in Windows' own form afterwards, so that a second pass leaves it.
        XCTAssertEqual(_wsuWin32Path("/usr/local/a:b"), #"\usr\local\a"# + "\u{A789}b")
        XCTAssertEqual(_wsuWin32Path("a:b"), #".\a"# + "\u{A789}b")
        XCTAssertEqual(_wsuWin32Path("sub/a\\b/c?"), #".\sub\a"# + "\u{29F5}" + #"b\c"# + "\u{097D}")
        XCTAssertEqual(_wsuWin32Path("C:name"), #".\C"# + "\u{A789}name")
        XCTAssertEqual(_wsuWin32Path("/tmp/a:b"), _wsuMacTemporaryFolder() + #"\a"# + "\u{A789}b")
        XCTAssertEqual(_wsuWin32Path("//server/share/a:b"), #"\\server\share\a"# + "\u{A789}b")
    }

    func testAPathInWindowsOwnFormIsNeverTouched() {
        for path in [
            #"C:\x\a b"#, #"C:\x\a"# + "\u{A789}b", #"C:\x\name."#, #"C:\x\name "#, #"C:\x\NUL"#, #"\\server\share\a"# + "\u{02BA}", #"\x\y."#,
            #".\a"# + "\u{A789}b", #"..\a."#, #"/C:\x\a"# + "\u{A789}b", #"\\?\C:\x\a."#, #"\\.\NUL"#, #"\\.\pipe\x"#, "C:", "/C:",
            #"C:\x\"# + "\(joiner)\u{A789}",
        ] {
            XCTAssertEqual(_wsuWindowsNames(inPath: path), path, path)
        }
        XCTAssertEqual(_wsuWin32Path(#"/C:\x\a"# + "\u{A789}b"), #"C:\x\a"# + "\u{A789}b")
    }

    /// `X:/...` is Windows Foundation's spelling, which the layer's own code
    /// holds with a Mac app's names or with Windows': what Windows forbids is
    /// replaced, a look-alike is left, and `\` separates.
    func testAPathInFoundationsSpellingMayHoldEither() {
        XCTAssertEqual(_wsuWin32Path("C:/x/a:b"), "C:/x/a\u{A789}b")
        XCTAssertEqual(_wsuWin32Path("C:/x/3\" y/q?."), "C:/x/3\u{02BA} y/q\u{097D}\u{2024}")
        XCTAssertEqual(_wsuWin32Path("C:/x/a\u{A789}b"), "C:/x/a\u{A789}b")
        XCTAssertEqual(_wsuWin32Path("C:/x/\(joiner)a\u{2024}"), "C:/x/\(joiner)a\u{2024}")
        XCTAssertEqual(_wsuWin32Path(#"C:/x\y/z"#), #"C:/x\y/z"#)
        XCTAssertEqual(_wsuWin32Path(#"C:/x\a:b"#), #"C:/x\a"# + "\u{A789}b")
        // The path of a URL the app holds is told apart by who gives it: only `/` separates there.
        XCTAssertEqual(_wsuWindowsNames(inURLPath: "C:/x/Bob's \\lid.step"), "C:/x/Bob's \u{29F5}lid.step")
        XCTAssertEqual(_wsuWindowsNames(inURLPath: "C:/x/a\u{A789}b"), "C:/x/a\(joiner)\u{A789}b")
        XCTAssertEqual(_wsuWindowsNames(inURLPath: "/tmp/a:b"), #"\tmp\a"# + "\u{A789}b")
    }

    func testASecondPassLeavesAPathAlone() {
        for path in [
            "/C:/x/a:b", "/C:/x/Bob's \\lid.step", "/C:/x/a\u{A789}b", "/C:/x/\(joiner)a:b", "/usr/a:b", "a:b", "sub/a\\b", "/C:/x/dot.",
            "/C:/x/NUL", "/tmp/a?b", "C:/x/a:b", "/C:/x/y", #"C:\x\y"#, "relative/x", "//server/share/a:b",
        ] {
            let once = _wsuWin32Path(path)
            XCTAssertEqual(_wsuWin32Path(once), once, path)
            XCTAssertEqual(_wsuExtendedPath(once), _wsuExtendedPath(path), path)
        }
    }

    func testAPathWindowsGaveComesBackWithTheAppsNames() {
        XCTAssertEqual(_wsuMacPath(#"C:\x\a"# + "\u{A789}b"), "/C:/x/a:b")
        XCTAssertEqual(_wsuMacPath("C:/x/3\u{02BA} y/Lid\u{097D}.lad"), "/C:/x/3\" y/Lid?.lad")
        XCTAssertEqual(_wsuMacPath(#"C:\x\Bob's "# + "\u{29F5}lid.step"), "/C:/x/Bob's \\lid.step")
        XCTAssertEqual(_wsuMacPath(#"C:\x\a"# + "\(joiner)\u{A789}b"), "/C:/x/a\u{A789}b")
        XCTAssertEqual(_wsuMacPath(#"\\server\share\dot"# + "\u{2024}"), "//server/share/dot.")
        XCTAssertEqual(_wsuMacPath(#"/C:\x\q"# + "\u{097D}"), "/C:/x/q?")
        // A path in a Mac app's form already holds the app's names: it is not read again.
        XCTAssertEqual(_wsuMacPath("/C:/x/a\u{A789}b"), "/C:/x/a\u{A789}b")
        XCTAssertEqual(_wsuMacPath("/C:/x/Bob's \\lid"), "/C:/x/Bob's \\lid")
        // A URL's path gets the form and nothing else.
        XCTAssertEqual(_wsuMacForm(ofURLPath: "C:/x/Bob's \\lid"), "/C:/x/Bob's \\lid")
        XCTAssertEqual(_wsuMacForm(ofURLPath: "C:/x/a\u{A789}b"), "/C:/x/a\u{A789}b")
        XCTAssertEqual(_wsuMacForm(ofURLPath: "C:/"), "/C:/")
        XCTAssertEqual(_wsuMacForm(ofURLPath: "//server/share/x"), "//server/share/x")
        XCTAssertEqual(_wsuMacForm(ofURLPath: "/tmp/x"), "/tmp/x")
        // A relative path another Windows program gave: `\` separates, where it comes in.
        XCTAssertEqual(_wsuMacNames(inRelativePath: #"Sources\LAD\x.swift"#), "Sources/LAD/x.swift")
        XCTAssertEqual(_wsuMacNames(inRelativePath: #"out\a"# + "\u{A789}b.step"), "out/a:b.step")
        XCTAssertEqual(_wsuMacNames(inRelativePath: "out/plain.step"), "out/plain.step")
    }

    // MARK: Devices

    func testANameThisWindowsTakesForADeviceIsWrittenWithAJoiner() throws {
        // `NUL` is a device on every Windows; the others only on older ones, so Windows is asked.
        XCTAssertEqual(_wsuWindowsName("NUL"), "\(joiner)NUL")
        XCTAssertEqual(_wsuWindowsName("nul"), "\(joiner)nul")
        XCTAssertEqual(_wsuMacName("\(joiner)NUL"), "NUL")
        XCTAssertEqual(_wsuWindowsName("\(joiner)NUL"), "\(joiner)\(joiner)\(joiner)NUL")
        XCTAssertEqual(_wsuMacName("\(joiner)\(joiner)\(joiner)NUL"), "\(joiner)NUL")
        XCTAssertEqual(_wsuWin32Path("/C:/x/NUL"), "C:/x/\(joiner)NUL")
        XCTAssertEqual(_wsuWin32Path("/C:/NUL/x"), "C:/\(joiner)NUL/x")
        XCTAssertEqual(_wsuMacPath(#"C:\x\"# + "\(joiner)NUL"), "/C:/x/NUL")
        // Written already, in Foundation's spelling: left.
        XCTAssertEqual(_wsuWin32Path("C:/x/\(joiner)NUL"), "C:/x/\(joiner)NUL")
        for name in ["CON", "CON.lad", "COM1", "AUX.step", "PRN", "LPT1.txt", "NUL.txt", "CONIN$", "CLOCK$"] {
            let written = _wsuWindowsName(name)
            XCTAssertEqual(written, isDeviceToWindows(name) ? joiner + name : name, name)
            XCTAssertEqual(_wsuMacName(written), name, name)
        }
        // Not devices, whatever they begin with.
        for name in ["Connector", "Console.log", "NULL", "nul1", "COM", "auxiliary", "Printer", "CONx"] {
            XCTAssertEqual(_wsuWindowsName(name), name, name)
        }

        // On the disk: an ordinary file, which holds what was written to it.
        let file = macPath("NUL")
        let descriptor = open(file, O_WRONLY | O_CREAT | O_EXCL, 0o644)
        XCTAssertGreaterThanOrEqual(descriptor, 0, "errno \(errno)")
        XCTAssertEqual(write(descriptor, "kept", 4), 4)
        close(descriptor)
        XCTAssertEqual(listed(), ["\(joiner)NUL"])
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("\(joiner)NUL"), encoding: .utf8), "kept")
        var information = stat()
        XCTAssertEqual(lstat(file, &information), 0)
        XCTAssertEqual(information.st_mode & S_IFMT, S_IFREG)
        XCTAssertEqual(information.st_size, 4)
        XCTAssertEqual(unlink(file), 0)
        XCTAssertEqual(listed(), [])
    }

    private func isDeviceToWindows(_ name: String) -> Bool {
        var buffer = [WCHAR](repeating: 0, count: 600)
        let length = Array((#"C:\_\"# + name).utf16 + [0]).withUnsafeBufferPointer { GetFullPathNameW($0.baseAddress, 600, &buffer, nil) }
        return String(decoding: buffer[..<Int(length)], as: UTF16.self).hasPrefix(#"\\.\"#)
    }

    // MARK: On the disk, through the Darwin calls

    /// The test folder's path in a Mac app's form, and an item's in it.
    private func macPath(_ name: String = "") -> String {
        let folder = _wsuMacPath(path(""))
        return name.isEmpty ? folder : folder + "/" + name
    }

    /// The names the folder holds as Windows has them, by Win32 alone.
    private func listed(_ sub: String = "") -> [String] {
        var data = WIN32_FIND_DATAW()
        let pattern = path("") + (sub.isEmpty ? "" : "\\" + sub) + "\\*"
        let search = pattern.withCString(encodedAs: UTF16.self) { FindFirstFileW($0, &data) }
        guard let search, search != INVALID_HANDLE_VALUE else { return [] }
        defer { FindClose(search) }
        var names: [String] = []
        repeat {
            let name = withUnsafeBytes(of: &data.cFileName) {
                String(decoding: $0.bindMemory(to: UInt16.self).prefix(while: { $0 != 0 }), as: UTF16.self)
            }
            if name != ".", name != ".." { names.append(name) }
        } while FindNextFileW(search, &data)
        return names.sorted()
    }

    private let names: [(mac: String, windows: String)] = [
        ("3\" bracket.lad", "3\u{02BA} bracket.lad"), ("Lid?", "Lid\u{097D}"), ("A|B", "A\u{239C}B"), ("a<b>c", "a\u{02C2}b\u{02C3}c"),
        ("star*", "star\u{2217}"), ("Bob's \\lid.step", "Bob's \u{29F5}lid.step"), ("a:b", "a\u{A789}b"), ("dot.", "dot\u{2024}"),
        ("space ", "space\u{2004}"), ("tab\tname", "tab\u{2409}name"), ("look\u{A789}alike", "look\u{2060}\u{A789}alike"),
    ]

    func testAFileIsMadeReadRenamedAndRemovedUnderItsOwnName() throws {
        for (mac, windows) in names {
            let file = macPath(mac)
            let descriptor = open(file, O_WRONLY | O_CREAT | O_EXCL, 0o644)
            XCTAssertGreaterThanOrEqual(descriptor, 0, "\(mac.debugDescription): errno \(errno)")
            XCTAssertEqual(write(descriptor, mac, mac.utf8.count), mac.utf8.count)
            close(descriptor)
            XCTAssertEqual(listed(), [windows], mac.debugDescription)
            XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent(windows), encoding: .utf8), mac)

            var information = stat()
            XCTAssertEqual(lstat(file, &information), 0, mac.debugDescription)
            XCTAssertEqual(Int(information.st_size), mac.utf8.count)
            XCTAssertEqual(access(file, WSUDarwin.R_OK), 0)
            XCTAssertEqual(open(file, O_WRONLY | O_CREAT | O_EXCL, 0o644), -1)
            XCTAssertEqual(errno, EEXIST)
            // The resolved path has the app's name.
            let resolved = try XCTUnwrap(realpath(file, nil))
            XCTAssertEqual(String(cString: resolved), macPath(mac))
            free(resolved)

            let moved = macPath("moved " + mac)
            XCTAssertEqual(rename(file, moved), 0, mac.debugDescription)
            XCTAssertEqual(listed(), [_wsuWindowsName("moved " + mac)])
            XCTAssertEqual(unlink(moved), 0)
            XCTAssertEqual(listed(), [], mac.debugDescription)
        }
    }

    func testAFolderOfSuchANameHoldsItemsAndIsWalked() throws {
        XCTAssertEqual(mkdirat(WSUDarwin.AT_FDCWD, macPath("3\" rack"), 0o755), 0)
        XCTAssertEqual(mkdirat(WSUDarwin.AT_FDCWD, macPath("3\" rack/Bob's \\parts"), 0o755), 0)
        for (mac, _) in names {
            let descriptor = open(macPath("3\" rack/Bob's \\parts/" + mac), O_WRONLY | O_CREAT, 0o644)
            XCTAssertGreaterThanOrEqual(descriptor, 0, mac.debugDescription)
            close(descriptor)
        }
        XCTAssertEqual(listed(), ["3\u{02BA} rack"])
        XCTAssertEqual(listed("3\u{02BA} rack"), ["Bob's \u{29F5}parts"])
        XCTAssertEqual(listed("3\u{02BA} rack\\Bob's \u{29F5}parts"), names.map(\.windows).sorted())

        // The walk gives the app's own names, joined to the app's own path.
        var found: [String] = []
        var roots: [UnsafeMutablePointer<CChar>?] = [_strdup(macPath("3\" rack")), nil]
        defer { free(roots[0]) }
        let tree = try XCTUnwrap(fts_open(&roots, FTS_PHYSICAL | FTS_NOCHDIR, nil))
        while let entry = fts_read(tree) {
            if Int32(entry.pointee.fts_info) == FTS_F { found.append(String(cString: entry.pointee.fts_path)) }
        }
        XCTAssertEqual(fts_close(tree), 0)
        XCTAssertEqual(found.sorted(), names.map { macPath("3\" rack/Bob's \\parts/" + $0.mac) }.sorted())
        for file in found { XCTAssertEqual(unlink(file), 0, file.debugDescription) }
        XCTAssertEqual(rmdir(macPath("3\" rack/Bob's \\parts")), 0)
        XCTAssertEqual(rmdir(macPath("3\" rack")), 0)
        XCTAssertEqual(listed(), [])
    }

    /// Relative to a directory's descriptor, as LAD's agent workspace writes: only `/` separates.
    func testANameRelativeToAnOpenFolderIsAName() throws {
        let directory = open(macPath(), O_RDONLY)
        XCTAssertGreaterThanOrEqual(directory, 0)
        defer { close(directory) }
        XCTAssertEqual(mkdirat(directory, "in:put", 0o755), 0)
        for (mac, _) in names {
            let descriptor = openat(directory, "in:put/" + mac, O_WRONLY | O_CREAT | O_EXCL, 0o644)
            XCTAssertGreaterThanOrEqual(descriptor, 0, "\(mac.debugDescription): errno \(errno)")
            close(descriptor)
        }
        XCTAssertEqual(listed(), ["in\u{A789}put"])
        XCTAssertEqual(listed("in\u{A789}put"), names.map(\.windows).sorted())
        for (mac, _) in names {
            XCTAssertEqual(renameat(directory, "in:put/" + mac, directory, "in:put/renamed " + mac), 0, mac.debugDescription)
            XCTAssertEqual(unlinkat(directory, "in:put/renamed " + mac, 0), 0, mac.debugDescription)
        }
        XCTAssertEqual(listed("in\u{A789}put"), [])
        XCTAssertEqual(unlinkat(directory, "in:put", WSUDarwin.AT_REMOVEDIR), 0)
    }

    /// The stream of an extended attribute is added behind the path after its
    /// names are written: the colon of `a:b` is a name's, the stream's is not.
    func testAnAttributeOfAFileWithAColonInItsNameIsTheFiles() throws {
        let file = macPath("a:b\"?.txt")
        let descriptor = open(file, O_WRONLY | O_CREAT | O_EXCL, 0o644)
        XCTAssertGreaterThanOrEqual(descriptor, 0, "errno \(errno)")
        close(descriptor)
        let note = Array("a note".utf8)
        XCTAssertEqual(setxattr(file, "com.example.note", note, note.count, 0, 0), 0, "errno \(errno)")
        var buffer = [UInt8](repeating: 0, count: 64)
        let length = getxattr(file, "com.example.note", &buffer, buffer.count, 0, 0)
        XCTAssertEqual(length, note.count, "errno \(errno)")
        XCTAssertEqual(Array(buffer.prefix(max(0, length))), note)
        var attributes = [CChar](repeating: 0, count: 256)
        let listedLength = listxattr(file, &attributes, attributes.count, 0)
        XCTAssertEqual(String(decoding: attributes.prefix(max(0, listedLength - 1)).map { UInt8(bitPattern: $0) }, as: UTF8.self), "com.example.note")
        // One file, under the written name: no file `a`, and no stream of one.
        XCTAssertEqual(listed(), ["a\u{A789}b\u{02BA}\u{097D}.txt"])
        XCTAssertEqual(removexattr(file, "com.example.note", 0), 0)
        XCTAssertEqual(unlink(file), 0)
    }

    /// An item that is there under the very name is the one named: what a
    /// program that goes past Win32 left behind, with a real dot at its end.
    func testAnItemThatIsThereUnderTheVeryNameIsTheOneNamed() throws {
        let real = #"\\?\"# + path("") + #"\left."#
        let handle = real.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_WRITE), 0, nil, DWORD(CREATE_NEW), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }
        XCTAssertNotEqual(handle, INVALID_HANDLE_VALUE)
        CloseHandle(handle)
        XCTAssertEqual(listed(), ["left."])
        var information = stat()
        XCTAssertEqual(lstat(macPath("left."), &information), 0, "errno \(errno)")
        // And relative to the folder's descriptor.
        let directory = open(macPath(), O_RDONLY)
        defer { close(directory) }
        XCTAssertEqual(unlinkat(directory, "left.", 0), 0, "errno \(errno)")
        XCTAssertEqual(listed(), [])
        // With none there, the name is written: a file Explorer can show and remove.
        let descriptor = openat(directory, "left.", O_WRONLY | O_CREAT | O_EXCL, 0o644)
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        close(descriptor)
        XCTAssertEqual(listed(), ["left\u{2024}"])
        XCTAssertEqual(unlink(macPath("left.")), 0)
    }

    /// A length is counted on the name as it is written.
    func testTheLongestNameIsCountedAsWritten() throws {
        let longest = String(repeating: "a", count: 253) + ":b"
        let descriptor = open(macPath(longest), O_WRONLY | O_CREAT | O_EXCL, 0o644)
        XCTAssertGreaterThanOrEqual(descriptor, 0, "errno \(errno)")
        close(descriptor)
        XCTAssertEqual(listed().map(\.utf16.count), [255])
        XCTAssertEqual(unlink(macPath(longest)), 0)
        // One more unit, the joiner before a look-alike the name really holds, is one too many.
        let tooLong = String(repeating: "a", count: 253) + "\u{A789}b"
        XCTAssertEqual(open(macPath(tooLong), O_WRONLY | O_CREAT | O_EXCL, 0o644), -1)
        XCTAssertEqual(errno, WSUDarwin.ENAMETOOLONG)
    }
}
