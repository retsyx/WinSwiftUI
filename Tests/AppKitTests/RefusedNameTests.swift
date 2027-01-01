@testable import WSUAppKit
import WSUPlatform
import WSUUniformTypeIdentifiers
import XCTest

/// Names Windows refuses, where AppKit hands a name to Windows by itself or
/// takes one back (Docs/path-form.md, "Names Windows refuses"): a save
/// panel's suggested name and chosen place, an open panel's choices, file
/// URLs on the clipboard, and the files the application is handed.
final class RefusedNameTests: XCTestCase {
    func testASavePanelSuggestsTheNameAsWindowsTakesItAndGivesBackTheApps() {
        onMainActor {
            let platform = installHeadlessPlatform()
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "3\" bracket: v2.step"
            panel.directoryURL = URL(fileURLWithPath: "C:/Designs/Bob's \"rack\"", isDirectory: true)

            // The user leaves the suggested name and confirms: the dialog answers with Windows' name.
            platform.queueFileDialogResponse(FileDialogResult(paths: ["C:\\Out\\3\u{02BA} bracket\u{A789} v2.step"]))
            XCTAssertEqual(panel.runModal(), .OK)
            let options = platform.fileDialogs.last!.options
            XCTAssertEqual(options.fileName, "3\u{02BA} bracket\u{A789} v2.step")
            XCTAssertEqual(options.directory, "C:/Designs/Bob's \u{02BA}rack\u{02BA}")
            XCTAssertEqual(panel.url?.lastPathComponent, "3\" bracket: v2.step")
            XCTAssertEqual(panel.url?._wsuPath, "/C:/Out/3\" bracket: v2.step")

            // A name with a `\` comes back as one name, and gets the type's extension.
            panel.allowedContentTypes = [UTType(filenameExtension: "step") ?? .data]
            panel.nameFieldStringValue = "Bob's \\lid"
            platform.queueFileDialogResponse(FileDialogResult(paths: ["C:\\Out\\Bob's \u{29F5}lid"]))
            XCTAssertEqual(panel.runModal(), .OK)
            XCTAssertEqual(platform.fileDialogs.last!.options.fileName, "Bob's \u{29F5}lid")
            XCTAssertEqual(panel.url?.lastPathComponent, "Bob's \\lid.step")
            XCTAssertEqual(panel.url?.deletingLastPathComponent()._wsuPath, "/C:/Out")

            // An ordinary name is what it was.
            panel.nameFieldStringValue = "Part (2).step"
            platform.queueFileDialogResponse(FileDialogResult(paths: ["C:\\Out\\Part (2).step"]))
            XCTAssertEqual(panel.runModal(), .OK)
            XCTAssertEqual(platform.fileDialogs.last!.options.fileName, "Part (2).step")
            XCTAssertEqual(panel.url, URL(fileURLWithPath: "C:\\Out\\Part (2).step"))
        }
    }

    func testAnOpenPanelGivesTheAppsNames() {
        onMainActor {
            let platform = installHeadlessPlatform()
            let panel = NSOpenPanel()
            panel.allowsMultipleSelection = true
            platform.queueFileDialogResponse(FileDialogResult(paths: [
                "C:\\In\\Bob's \u{29F5}lid.step", "C:\\In\\Lid\u{097D}.step", "C:\\In\\plain.step",
            ]))
            XCTAssertEqual(panel.runModal(), .OK)
            XCTAssertEqual(panel.urls.map(\.lastPathComponent), ["Bob's \\lid.step", "Lid?.step", "plain.step"])
            XCTAssertEqual(panel.urls.map(\._wsuPath), ["/C:/In/Bob's \\lid.step", "/C:/In/Lid?.step", "/C:/In/plain.step"])
        }
    }

    func testFileURLsOnTheClipboardAreWindowsForOtherProgramsAndTheAppsForTheApp() {
        onMainActor {
            let platform = installHeadlessPlatform()
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            let file = _wsuAppURL(fileSystemPath: "C:\\Designs\\3\u{02BA} bracket\u{A789} v2.lad", isDirectory: false)
            XCTAssertEqual(file.lastPathComponent, "3\" bracket: v2.lad")
            XCTAssertTrue(pasteboard.writeObjects([file as NSURL, URL(fileURLWithPath: "C:/Designs/plain.lad") as NSURL]))
            // Another program is given names it can open.
            let given = platform.headlessClipboard.items.first { $0.type == "public.file-url" }
            XCTAssertEqual(given.flatMap { String(data: $0.data, encoding: .utf8) },
                           "file:///C:/Designs/3%CA%BA%20bracket%EA%9E%89%20v2.lad\nfile:///C:/Designs/plain.lad")

            // What another program put there comes to the app with the app's names.
            platform.headlessClipboard.set([DataItem(type: "public.file-url", data: Data(
                "file:///C:/In/Bob's%20%E2%A7%B5lid.step\nfile:///C:/In/Lid%E0%A5%BD.step\nfile:///C:/In/plain.step".utf8))])
            let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL]
            XCTAssertEqual(urls?.map(\.lastPathComponent), ["Bob's \\lid.step", "Lid?.step", "plain.step"])
            XCTAssertEqual(urls?.last, URL(fileURLWithPath: "C:/In/plain.step"))
        }
    }

    func testTheFilesTheApplicationIsHandedHaveTheAppsNames() {
        onMainActor {
            let platform = installHeadlessPlatform()
            let log = OpenedFiles()
            NSApp.delegate = log
            platform.launch(delegate: NSApp._platformDelegate)
            // Windows hands the application a file by the name the disk has.
            platform.userOpens([URL(fileURLWithPath: "C:\\Designs\\3\u{02BA} bracket.lad"), URL(fileURLWithPath: "C:\\Designs\\plain.lad")])
            XCTAssertEqual(log.opened.map(\.lastPathComponent), ["3\" bracket.lad", "plain.lad"])
            XCTAssertEqual(log.opened.last, URL(fileURLWithPath: "C:\\Designs\\plain.lad"))
        }
    }
}

private final class OpenedFiles: NSObject, NSApplicationDelegate {
    var opened: [URL] = []
    func application(_ application: NSApplication, open urls: [URL]) { opened += urls }
}
