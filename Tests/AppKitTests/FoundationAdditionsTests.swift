import WSUAppKit
import XCTest

/// What AppKit adds to Foundation's classes, and the parts of
/// NSRunningApplication that need no platform.
final class FoundationAdditionsTests: XCTestCase {
    func testStringsWriteThemselvesAsPlainText() {
        let pasteboard = NSPasteboard.general   // only passed along; nothing reads or writes it
        let text = "base" as NSString
        XCTAssertEqual(text.writableTypes(for: pasteboard), [.string])
        XCTAssertEqual(text.pasteboardPropertyList(forType: .string) as? String, "base")
        XCTAssertNil(text.pasteboardPropertyList(forType: .png))
        let writers: [any NSPasteboardWriting] = [text, URL(fileURLWithPath: "C:/tmp/a.lad") as NSURL]
        XCTAssertEqual(writers.count, 2)
    }

    func testFileURLsWriteThemselvesAsFileURLsFirst() {
        let pasteboard = NSPasteboard.general   // only passed along; nothing reads or writes it
        let file = URL(fileURLWithPath: "C:/tmp/project.lad") as NSURL
        XCTAssertEqual(file.writableTypes(for: pasteboard), [.fileURL, .URL, .string])
        XCTAssertEqual(file.pasteboardPropertyList(forType: .fileURL) as? String, file.absoluteString)

        let web = NSURL(string: "https://example.com/a")!
        XCTAssertEqual(web.writableTypes(for: pasteboard), [.URL, .string])
        XCTAssertNil(web.pasteboardPropertyList(forType: .fileURL))
        XCTAssertEqual(web.pasteboardPropertyList(forType: .string) as? String, "https://example.com/a")
    }

    func testRunLoopModesHaveAppKitsNames() {
        XCTAssertEqual(RunLoop.Mode.eventTracking.rawValue, "NSEventTrackingRunLoopMode")
        XCTAssertEqual(RunLoop.Mode.modalPanel.rawValue, "NSModalPanelRunLoopMode")
    }

    func testCurrentRunningApplicationDescribesThisProcess() {
        let current = NSRunningApplication.current
        XCTAssertTrue(current === NSRunningApplication.current)
        XCTAssertEqual(current.processIdentifier, ProcessInfo.processInfo.processIdentifier)
        XCTAssertEqual(current.bundleURL, Bundle.main.bundleURL)
        XCTAssertEqual(current.bundleIdentifier, Bundle.main.bundleIdentifier)
    }
}
