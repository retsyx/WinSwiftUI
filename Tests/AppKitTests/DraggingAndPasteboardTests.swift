@testable import WSUAppKit
import WSUPlatform
import XCTest

/// A dragging destination that records what it is sent.
private class DropView: NSView {
    var log: [String] = []
    var urls: [URL] = []
    var operation: NSDragOperation = .copy

    private func point(_ sender: any NSDraggingInfo) -> String {
        let local = convert(sender.draggingLocation, from: nil)
        return "(\(Int(local.x)),\(Int(local.y)))"
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        log.append("entered\(point(sender))")
        XCTAssertTrue(sender.draggingDestinationWindow === window)
        XCTAssertEqual(sender.draggingSourceOperationMask, [.copy])
        XCTAssertNotNil(sender.draggingPasteboard.availableType(from: registeredDraggedTypes))
        return operation
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) { log.append("exited") }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        log.append("prepare")
        return true
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        log.append("perform\(point(sender))")
        let objects = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        urls = objects?.compactMap { $0 as? URL } ?? []
        return true
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) { log.append("conclude") }
    override func draggingEnded(_ sender: any NSDraggingInfo) { log.append("ended") }
}

/// A destination that also answers each update.
private final class UpdatingDropView: DropView {
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        log.append("updated")
        return operation
    }
}

final class DraggingAndPasteboardTests: XCTestCase {
    private let files = DataItem(type: "public.file-url", data: Data("file:///C:/designs/bracket.step\nfile:///C:/designs/plate.step".utf8))

    func testADraggingDestinationReceivesTheFullSequence() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            // At (10, 20), 100 by 50: content (10, 230) to (110, 280).
            let view = UpdatingDropView(frame: rect(10, 20, 100, 50))
            view.registerForDraggedTypes([.fileURL])
            window.contentView?.addSubview(view)
            XCTAssertNotNil(view.headless.dropHandlers)

            let session = window.headless.userBeginsDrag(items: [files], allowed: [.copy], at: CGPoint(x: 30, y: 240))
            XCTAssertEqual(session.operation, [.copy])
            XCTAssertEqual(session.move(to: CGPoint(x: 40, y: 250)), [.copy])
            session.move(to: CGPoint(x: 300, y: 10))
            session.move(to: CGPoint(x: 30, y: 240))
            XCTAssertEqual(session.drop(at: CGPoint(x: 50, y: 260)), [.copy])

            XCTAssertEqual(view.log, [
                "entered(20,40)", "updated", "exited", "entered(20,40)", "updated",
                "prepare", "perform(40,20)", "conclude", "ended",
            ])
            XCTAssertEqual(view.urls.map(\.absoluteString), ["file:///C:/designs/bracket.step", "file:///C:/designs/plate.step"])
        }
    }

    func testDestinationsAndTheirAnswers() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            let view = DropView(frame: rect(10, 20, 100, 50))
            view.registerForDraggedTypes([.fileURL])
            window.contentView?.addSubview(view)

            // A destination that does not implement the update keeps its
            // answer from the entry, as on macOS.
            var session = window.headless.userBeginsDrag(items: [files], allowed: [.copy], at: CGPoint(x: 30, y: 240))
            XCTAssertEqual(session.move(to: CGPoint(x: 40, y: 250)), [.copy])
            session.cancel()
            XCTAssertEqual(view.log, ["entered(20,40)", "exited", "ended"])

            // A view registered for other types does not take the drag; the
            // view above it that is registered for one it offers does.
            view.log = []
            let inner = DropView(frame: rect(0, 0, 50, 50))
            inner.registerForDraggedTypes([.string])
            view.addSubview(inner)
            session = window.headless.userBeginsDrag(items: [files], allowed: [.copy], at: CGPoint(x: 30, y: 250))
            XCTAssertEqual(session.operation, [.copy])
            XCTAssertEqual(inner.log, [])
            XCTAssertEqual(view.log, ["entered(20,30)"])

            // A destination that answers "none" is not dropped on.
            view.operation = []
            session.cancel()
            view.log = []
            session = window.headless.userBeginsDrag(items: [files], allowed: [.copy], at: CGPoint(x: 80, y: 250))
            XCTAssertEqual(session.drop(), [])
            XCTAssertEqual(view.log, ["entered(70,30)", "exited", "ended"])

            // A view that lets clicks through still receives drags.
            final class Overlay: DropView {
                override func hitTest(_ point: NSPoint) -> NSView? { nil }
            }
            let overlay = Overlay(frame: rect(200, 200, 100, 50))
            overlay.registerForDraggedTypes([.fileURL])
            window.contentView?.addSubview(overlay)
            session = window.headless.userBeginsDrag(items: [files], allowed: [.copy], at: CGPoint(x: 250, y: 60))
            XCTAssertEqual(session.drop(), [.copy])
            XCTAssertEqual(overlay.urls.count, 2)

            view.unregisterDraggedTypes()
            XCTAssertNil(view.headless.dropHandlers)
        }
    }

    func testTheGeneralPasteboardIsTheClipboard() {
        onMainActor {
            let platform = installHeadlessPlatform()
            let pasteboard = NSPasteboard.general
            let before = pasteboard.changeCount

            pasteboard.clearContents()
            XCTAssertTrue(pasteboard.setString("hello", forType: .string))
            XCTAssertEqual(platform.headlessClipboard.string, "hello")
            XCTAssertGreaterThan(pasteboard.changeCount, before)
            XCTAssertEqual(pasteboard.string(forType: .string), "hello")
            XCTAssertEqual(pasteboard.types, [.string])

            // A second type is added to the first.
            pasteboard.setData(Data([1, 2, 3]), forType: .png)
            XCTAssertEqual(platform.headlessClipboard.types, ["public.utf8-plain-text", "public.png"])
            XCTAssertEqual(pasteboard.availableType(from: [.tiff, .png]), .png)

            // What another application put on the clipboard is read.
            platform.headlessClipboard.set([files])
            XCTAssertEqual(pasteboard.types, [.fileURL])
            XCTAssertNil(pasteboard.string(forType: .string))
            XCTAssertEqual(pasteboard.pasteboardItems?.count, 2)
            let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL]
            XCTAssertEqual(urls?.map(\.lastPathComponent), ["bracket.step", "plate.step"])
            XCTAssertTrue(pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]))
            XCTAssertFalse(pasteboard.canReadObject(forClasses: [NSString.self], options: nil))

            // Writing after that starts afresh.
            pasteboard.clearContents()
            XCTAssertTrue(pasteboard.writeObjects([URL(fileURLWithPath: "C:/a.txt") as NSURL, URL(fileURLWithPath: "C:/b.txt") as NSURL]))
            // A file URL is written as a file URL first, then as a URL and as its text.
            XCTAssertEqual(platform.headlessClipboard.types, ["public.file-url", "public.url", "public.utf8-plain-text"])
            XCTAssertEqual((pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL])?.count, 2)
        }
    }

    func testAPasteboardWithAUniqueNameIsKeptInMemory() {
        let pasteboard = NSPasteboard.withUniqueName()
        let other = NSPasteboard.withUniqueName()
        XCTAssertNotEqual(pasteboard.name, other.name)
        XCTAssertEqual(pasteboard.types, [])

        let count = pasteboard.declareTypes([.string, .png], owner: nil)
        XCTAssertEqual(pasteboard.changeCount, count)
        XCTAssertEqual(pasteboard.types, [.string, .png])
        XCTAssertNil(pasteboard.data(forType: .png), "declared, not yet written")
        pasteboard.setString("text", forType: .string)
        XCTAssertEqual(pasteboard.string(forType: .string), "text")
        XCTAssertEqual(other.types, [], "pasteboards do not share contents")

        // The same name is the same pasteboard.
        XCTAssertEqual(NSPasteboard(name: pasteboard.name).string(forType: .string), "text")

        pasteboard.clearContents()
        XCTAssertGreaterThan(pasteboard.changeCount, count)
        XCTAssertEqual(pasteboard.types, [])
        pasteboard.setPropertyList(["a", "b"], forType: NSPasteboard.PasteboardType("com.example.list"))
        XCTAssertEqual(pasteboard.propertyList(forType: NSPasteboard.PasteboardType("com.example.list")) as? [String], ["a", "b"])
        XCTAssertTrue(pasteboard.writeObjects(["more" as NSString]))
        XCTAssertEqual(pasteboard.readObjects(forClasses: [NSString.self]) as? [String], ["more"])
        XCTAssertTrue(pasteboard.canReadItem(withDataConformingToTypes: ["public.text"]))
        pasteboard.releaseGlobally()
    }
}
