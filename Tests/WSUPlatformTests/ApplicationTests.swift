import Foundation
import XCTest

@testable import WSUPlatform

/// The headless platform's programs: a fixed list, which opens nothing.
@MainActor
final class ApplicationTests: XCTestCase {
    func testTheStockProgramsAreAMacs() {
        let platform = HeadlessPlatform()
        let text = platform.applications(opening: ".txt")
        XCTAssertEqual(text.applications.map(\.identifier), ["com.apple.TextEdit", "com.apple.ScriptEditor2"])
        XCTAssertEqual(text.defaultApplication?.name, "TextEdit")
        XCTAssertEqual(text.defaultApplication?.executablePath, "/System/Applications/TextEdit.app/Contents/MacOS/TextEdit")
        XCTAssertEqual(text.defaultApplication?.isPackaged, false)

        let pdf = platform.applications(opening: ".PDF")
        XCTAssertEqual(pdf.applications.map(\.name), ["Preview", "Safari"], "the default comes first")
        XCTAssertEqual(pdf.defaultApplication?.identifier, "com.apple.Preview")
        XCTAssertEqual(platform.applications(opening: "https").defaultApplication?.identifier, "com.apple.Safari")
        XCTAssertEqual(platform.applications(opening: ".command").defaultApplication?.identifier, "com.apple.Terminal")

        // A program that opens a kind without being its default.
        let shell = platform.applications(opening: ".sh")
        XCTAssertEqual(shell.applications.map(\.name), ["Terminal"])
        XCTAssertNil(shell.defaultApplication)

        let unknown = platform.applications(opening: ".zzqx")
        XCTAssertTrue(unknown.applications.isEmpty)
        XCTAssertNil(unknown.defaultApplication)
        XCTAssertTrue(platform.applications(opening: "gopher").applications.isEmpty)
    }

    func testATestSaysWhichProgramsThereAre() {
        let platform = HeadlessPlatform()
        let notepad = PlatformApplication(identifier: "notepad.exe", name: "Notepad", executablePath: #"C:\Windows\notepad.exe"#,
                                          extensions: ["txt", "log"])
        let photos = PlatformApplication(identifier: "Photos-App", name: "Photos", appUserModelID: "Photos!App", extensions: ["png"])
        platform.applications = [HeadlessApplication(notepad, defaults: [".txt"]), HeadlessApplication(photos)]
        XCTAssertEqual(platform.applications(opening: ".log").applications, [notepad])
        XCTAssertNil(platform.applications(opening: ".log").defaultApplication)
        XCTAssertEqual(platform.applications(opening: ".txt").defaultApplication, notepad)
        XCTAssertTrue(photos.isPackaged)
        XCTAssertEqual(platform.application(atPath: #"C:\Windows\notepad.exe"#), notepad)
        XCTAssertNil(platform.application(atPath: #"C:\Windows\other.exe"#))
        XCTAssertEqual(platform.application(withIdentifier: "PHOTOS-app"), photos)
        XCTAssertNil(platform.application(withIdentifier: "com.apple.TextEdit"))
    }

    func testOpeningIsRecordedAndStartsNothing() {
        let platform = HeadlessPlatform()
        let textEdit = platform.applications(opening: ".txt").defaultApplication!
        let launch = platform.open(["C:/notes/a.txt", "C:/notes/b.txt"], with: textEdit, arguments: ["--new"])
        XCTAssertNotNil(launch)
        XCTAssertNil(launch?.processIdentifier, "no process was started")
        XCTAssertEqual(platform.openings, [HeadlessOpening(paths: ["C:/notes/a.txt", "C:/notes/b.txt"], application: textEdit, arguments: ["--new"])])
        XCTAssertTrue(platform.openedURLs.isEmpty)

        platform.opensSucceed = false
        XCTAssertNil(platform.open(["C:/notes/a.txt"], with: textEdit, arguments: []))
        XCTAssertEqual(platform.openings.count, 2)
    }

    func testProgramsAndIcons() {
        let platform = HeadlessPlatform()
        XCTAssertTrue(platform.isProgramExtension(".command"))
        XCTAssertTrue(platform.isProgramExtension(".EXE"))
        XCTAssertFalse(platform.isProgramExtension(".txt"))

        let textEdit = platform.applications(opening: ".txt").defaultApplication!
        let icon = platform.makeApplicationIcon(textEdit, pointSize: 32) as? HeadlessImage
        XCTAssertEqual(icon?.source, .applicationIcon(identifier: "com.apple.TextEdit"))
        XCTAssertEqual(icon?.size, CGSize(width: 32, height: 32))
        let type = platform.makeFileIcon(forExtension: ".pdf", isDirectory: false, pointSize: 16) as? HeadlessImage
        XCTAssertEqual(type?.source, .typeIcon(fileExtension: ".pdf", isDirectory: false))
        XCTAssertEqual(type?.size, CGSize(width: 16, height: 16))
        let folder = platform.makeFileIcon(forExtension: "", isDirectory: true, pointSize: 16) as? HeadlessImage
        XCTAssertEqual(folder?.source, .typeIcon(fileExtension: "", isDirectory: true))
    }

    func testEachPlatformKeepsItsBundlesInAFolderOfItsOwn() {
        let one = HeadlessPlatform(), other = HeadlessPlatform()
        XCTAssertNotEqual(one.applicationBundlesFolder, other.applicationBundlesFolder)
        XCTAssertTrue(one.applicationBundlesFolder.path.hasPrefix(FileManager.default.temporaryDirectory.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: one.applicationBundlesFolder.path), "nothing is made until a bundle is written")
    }
}
