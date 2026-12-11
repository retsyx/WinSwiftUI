import Foundation
import WinSDK
@testable import WSUBridgePlatform
import WSUPlatform
import XCTest

/// The programs Windows opens documents with, read from this machine for a
/// kind every Windows has, text files. The tests read associations and
/// icons and prepare an open; they open nothing and start nothing, and the
/// one file they write is in a folder of their own, which they remove.
final class WindowsApplicationsTests: XCTestCase {
    private func assertWellFormed(_ application: PlatformApplication, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(application.name.isEmpty, file: file, line: line)
        XCTAssertFalse(application.identifier.isEmpty, file: file, line: line)
        XCTAssertTrue(application.identifier.unicodeScalars.allSatisfy { $0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0) || $0 == "." || $0 == "-") },
                      "\(application.identifier) has only a bundle identifier's characters", file: file, line: line)
        if let executable = application.executablePath {
            XCTAssertTrue(FileManager.default.fileExists(atPath: executable), "\(executable) is there", file: file, line: line)
            XCTAssertEqual(application.identifier.lowercased(), (executable as NSString).lastPathComponent.lowercased(), file: file, line: line)
            XCTAssertFalse(application.isPackaged, file: file, line: line)
        } else {
            let model = application.appUserModelID ?? ""
            XCTAssertTrue(model.contains("!"), "\(application.name) is known by a package family and an application", file: file, line: line)
            XCTAssertTrue(application.isPackaged, file: file, line: line)
        }
        XCTAssertEqual(application.extensions, application.extensions.map { $0.lowercased() }, file: file, line: line)
        XCTAssertFalse(application.extensions.contains { $0.hasPrefix(".") }, file: file, line: line)
    }

    func testTextFilesHaveProgramsThatOpenThem() throws {
        let choice = WindowsApplications.choice(opening: ".txt")
        XCTAssertFalse(choice.applications.isEmpty, "every Windows opens text files with something")
        for application in choice.applications {
            assertWellFormed(application)
            XCTAssertTrue(application.extensions.contains("txt"), "\(application.name): \(application.extensions)")
        }
        let identifiers = choice.applications.map { $0.identifier.lowercased() }
        XCTAssertEqual(Set(identifiers).count, identifiers.count, "each program once")
        if let preferred = choice.defaultApplication {
            XCTAssertEqual(choice.applications.first, preferred, "the default comes first")
        }
        // Asking again gives the same answer.
        XCTAssertEqual(WindowsApplications.choice(opening: ".TXT").applications.map(\.identifier), choice.applications.map(\.identifier))
    }

    func testAKindNothingIsRegisteredForHasNoPrograms() {
        let choice = WindowsApplications.choice(opening: ".wsu-no-such-kind-zzqx")
        XCTAssertTrue(choice.applications.isEmpty)
        XCTAssertNil(choice.defaultApplication, "the prompt to pick a program is no program")
        // A file that is itself the program has no application that opens it.
        XCTAssertNil(WindowsApplications.choice(opening: ".exe").defaultApplication)
    }

    func testWebAddressesHaveABrowser() throws {
        let choice = WindowsApplications.choice(opening: "https")
        try XCTSkipIf(choice.applications.isEmpty, "no browser is registered on this machine")
        choice.applications.forEach { assertWellFormed($0) }
    }

    func testProgramsAreToldFromDocuments() {
        for ext in [".exe", ".bat", ".cmd", ".vbs", ".msi"] { XCTAssertTrue(WindowsApplications.isProgramExtension(ext), ext) }
        for ext in [".txt", ".pdf", ".png", ".docx"] { XCTAssertFalse(WindowsApplications.isProgramExtension(ext), ext) }
    }

    func testAProgramIsNamedByItsDescription() throws {
        var buffer = [WCHAR](repeating: 0, count: Int(MAX_PATH))
        GetSystemDirectoryW(&buffer, UINT(buffer.count))
        let system = String(decodingCString: buffer, as: UTF16.self)
        let path = system + #"\cmd.exe"#
        let application = try XCTUnwrap(WindowsApplications.application(atPath: path))
        assertWellFormed(application)
        XCTAssertEqual(application.identifier, "cmd.exe")
        XCTAssertEqual(application.executablePath, path)
        XCTAssertFalse(application.name.lowercased().hasSuffix(".exe"), "\(application.name) is the program's description, not its file's name")
        // With forward slashes, as Foundation writes a path.
        XCTAssertEqual(WindowsApplications.application(atPath: path.replacingOccurrences(of: "\\", with: "/"))?.executablePath, path)

        XCTAssertNil(WindowsApplications.application(atPath: system), "a folder is no program")
        XCTAssertNil(WindowsApplications.application(atPath: system + #"\kernel32.dll"#))
        XCTAssertNil(WindowsApplications.application(atPath: system + #"\wsu-no-such-program.exe"#))

        // By the name Windows finds it under as a command.
        XCTAssertEqual(WindowsApplications.application(withIdentifier: "CMD.EXE")?.executablePath?.lowercased(), path.lowercased())
        XCTAssertNil(WindowsApplications.application(withIdentifier: "wsu-no-such-program.exe"))
        XCTAssertNil(WindowsApplications.application(withIdentifier: "wsu.no.such-packaged-App"))
    }

    func testAPackagedAppIsFoundByItsIdentifier() throws {
        let packaged = ([".txt", ".png", ".jpg", ".pdf", ".mp3"].lazy.flatMap { WindowsApplications.choice(opening: $0).applications })
            .first { $0.isPackaged }
        let application = try XCTUnwrap(packaged, "current Windows opens text or pictures with a packaged app")
        assertWellFormed(application)
        XCTAssertEqual(application.identifier, WindowsApplications.identifier(application.appUserModelID!))
        let found = try XCTUnwrap(WindowsApplications.application(withIdentifier: application.identifier.uppercased()))
        XCTAssertEqual(found.appUserModelID, application.appUserModelID)
        XCTAssertEqual(found.identifier, application.identifier)
        XCTAssertFalse(found.name.isEmpty)
        XCTAssertNotNil(WindowsApplications.icon(of: application, side: 32), "a packaged app has an icon")
    }

    func testIconsOfKindsAndPrograms() throws {
        for (ext, isDirectory) in [(".txt", false), (".wsu-no-such-kind-zzqx", false), ("", false), ("", true)] {
            let icon = try XCTUnwrap(WindowsApplications.icon(forExtension: ext, isDirectory: isDirectory), "\(ext) \(isDirectory)")
            XCTAssertGreaterThanOrEqual(icon.width, 16)
            XCTAssertEqual(icon.width, icon.height)
            XCTAssertEqual(icon.data.count, icon.width * icon.height * 4)
            let alphas = stride(from: 3, to: icon.data.count, by: 4).map { icon.data[$0] }
            XCTAssertTrue(alphas.contains { $0 == 255 }, "something is drawn")
            XCTAssertTrue(alphas.contains { $0 == 0 }, "and not everywhere: an icon is not a filled square")
            // Premultiplied: no channel above its alpha.
            XCTAssertTrue(stride(from: 0, to: icon.data.count, by: 4).allSatisfy { index in
                icon.data[index] <= icon.data[index + 3] && icon.data[index + 1] <= icon.data[index + 3] && icon.data[index + 2] <= icon.data[index + 3]
            })
        }
        let folder = try XCTUnwrap(WindowsApplications.icon(forExtension: "", isDirectory: true))
        let text = try XCTUnwrap(WindowsApplications.icon(forExtension: ".txt", isDirectory: false))
        XCTAssertNotEqual(folder.data, text.data)

        for application in WindowsApplications.choice(opening: ".txt").applications {
            let icon = try XCTUnwrap(WindowsApplications.icon(of: application, side: 48), application.name)
            XCTAssertEqual(icon.width, 48)
            XCTAssertEqual(icon.height, 48)
            XCTAssertTrue(stride(from: 3, to: icon.data.count, by: 4).contains { icon.data[$0] != 0 }, application.name)
        }
        XCTAssertNil(WindowsApplications.icon(of: PlatformApplication(identifier: "none", name: "None"), side: 32))
    }

    /// Everything before the shell's handler is asked to open: the handler
    /// is found and the file bound. Nothing is opened.
    func testAnOpenIsPreparedWithoutOpeningAnything() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("wsu-windows-applications-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Notes.txt")
        try Data("Notes\n".utf8).write(to: file)
        let path = WindowsApplications.windowsPath(file.path)

        let applications = WindowsApplications.choice(opening: ".txt").applications
        XCTAssertFalse(applications.isEmpty)
        WindowsApplications.withCOM {
            for application in applications {
                XCTAssertNotNil(WindowsApplications.prepare([path, path], with: application), "the shell has a handler for \(application.name)")
            }
            let stranger = PlatformApplication(identifier: "wsu-no-such-program.exe", name: "None", executablePath: #"C:\wsu-no-such-program.exe"#)
            XCTAssertNil(WindowsApplications.prepare([path], with: stranger))
            XCTAssertNil(WindowsApplications.prepare([folder.path + #"\Missing.txt"#], with: applications[0]), "a file that is not there")
            XCTAssertNil(WindowsApplications.prepare([], with: applications[0]))
        }
    }

    func testArgumentsAreQuotedAsACommandLineIsRead() {
        XCTAssertEqual(WindowsApplications.quoted("plain"), "plain")
        XCTAssertEqual(WindowsApplications.quoted(""), "\"\"")
        XCTAssertEqual(WindowsApplications.quoted(#"C:\My Files\a.txt"#), #""C:\My Files\a.txt""#)
        XCTAssertEqual(WindowsApplications.quoted(#"C:\My Files\"#), #""C:\My Files\\""#)
        XCTAssertEqual(WindowsApplications.quoted(#"say "hi""#), #""say \"hi\"""#)
        XCTAssertEqual(WindowsApplications.quoted(#"a\"b"#), #""a\\\"b""#)
        XCTAssertEqual(WindowsApplications.quoted(#"C:\plain\path"#), #"C:\plain\path"#)
    }

    func testIdentifiersAndPaths() {
        XCTAssertEqual(WindowsApplications.identifier("Microsoft.WindowsNotepad_8wekyb3d8bbwe!App"), "Microsoft.WindowsNotepad-8wekyb3d8bbwe-App")
        XCTAssertEqual(WindowsApplications.identifier("Code.exe"), "Code.exe")
        XCTAssertEqual(WindowsApplications.identifier("My Tool (x86).exe"), "My-Tool--x86-.exe")
        XCTAssertEqual(WindowsApplications.identifier("Übung.exe"), "-bung.exe")
        XCTAssertEqual(WindowsApplications.windowsPath("C:/Users/me/a b.txt"), #"C:\Users\me\a b.txt"#)
        XCTAssertEqual(WindowsApplications.windowsPath("//server/share/a.txt"), #"\\server\share\a.txt"#)
        XCTAssertEqual(WindowsApplications.windowsPath("https://example.com/a"), "https://example.com/a")
        XCTAssertTrue(WindowsApplications.bundlesFolder.path.hasSuffix("WinSwiftUI/Applications"))
    }
}
