@testable import WSUAppKit
import WSUPlatform
import XCTest

/// An item of the app's own dragged as a file promise, shaped as LAD's
/// library rows are: its own provider and delegate, writing on a queue of
/// its own; inside the app the drag carries the item's identifier.
private final class ItemPromise: NSFilePromiseProvider, NSFilePromiseProviderDelegate, @unchecked Sendable {
    static let itemType = NSPasteboard.PasteboardType("com.example.dragged-item")

    let itemID: String
    let isFolder: Bool
    let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        return queue
    }()
    private let lock = NSLock()
    private var writes: [(url: URL, onQueue: Bool)] = []
    var written: [(url: URL, onQueue: Bool)] { lock.withLock { writes } }

    init(itemID: String, isFolder: Bool = false) {
        self.itemID = itemID
        self.isFolder = isFolder
        super.init()
        fileType = isFolder ? "public.folder" : "public.plain-text"
        delegate = self
    }

    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        [Self.itemType] + super.writableTypes(for: pasteboard)
    }

    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        type == Self.itemType ? itemID : super.pasteboardPropertyList(forType: type)
    }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        isFolder ? "Item \(itemID)" : "Item \(itemID).txt"
    }

    func operationQueue(for provider: NSFilePromiseProvider) -> OperationQueue { queue }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL,
                             completionHandler: @escaping (Error?) -> Void) {
        lock.withLock { writes.append((url, OperationQueue.current === queue)) }
        do {
            if isFolder {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
                try Data("inside".utf8).write(to: url.appendingPathComponent("Notes.txt"))
            } else {
                try Data("item \(itemID)".utf8).write(to: url, options: .withoutOverwriting)
            }
            completionHandler(nil)
        } catch { completionHandler(error) }
    }
}

/// A delegate that leaves the queue to the provider: the main queue.
private final class MainQueueWriter: NSObject, NSFilePromiseProviderDelegate {
    var onMain: [Bool] = []

    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String { "Main.txt" }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL,
                             completionHandler: @escaping (Error?) -> Void) {
        onMain.append(Thread.isMainThread)
        completionHandler(Result { try Data("main".utf8).write(to: url) }.failure)
    }
}

private extension Result {
    var failure: Failure? {
        if case .failure(let error) = self { return error }
        return nil
    }
}

/// A view that drags out the writers it is given, moving them inside the
/// app and copying them elsewhere.
private final class PromiseSourceView: NSView, NSDraggingSource {
    var writers: [NSPasteboardWriting] = []
    var ended: [NSDragOperation] = []
    private var started = false

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        ended.append(operation)
    }

    override func mouseDown(with event: NSEvent) {}

    override func mouseDragged(with event: NSEvent) {
        guard !started else { return }
        started = true
        let items = writers.map { writer -> NSDraggingItem in
            let item = NSDraggingItem(pasteboardWriter: writer)
            item.setDraggingFrame(bounds, contents: nil)
            return item
        }
        beginDraggingSession(with: items, event: event, source: self)
    }
}

/// A destination that takes the app's own items, by identifier.
private final class ItemDropView: NSView {
    var received: [String] = []
    var source: Any?
    var promiseTypes: [String] = []

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { .move }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        source = sender.draggingSource
        received = sender.draggingPasteboard.pasteboardItems?.compactMap { $0.string(forType: ItemPromise.itemType) } ?? []
        promiseTypes = sender.draggingPasteboard.pasteboardItems?.compactMap {
            $0.string(forType: NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-content-type"))
        } ?? []
        return true
    }
}

final class FilePromiseProviderTests: XCTestCase {
    private let destination = FileManager.default.temporaryDirectory.appendingPathComponent(
        "AppKitTests-promises-\(UUID().uuidString)", isDirectory: true)

    override func setUp() {
        super.setUp()
        try? FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: destination)
        super.tearDown()
    }

    /// A shown window with a source on the left and a destination on the right.
    @MainActor
    private func stage(_ writers: [NSPasteboardWriting]) -> (HeadlessPlatform, NSWindow, PromiseSourceView, ItemDropView) {
        let platform = installHeadlessPlatform()
        let window = makeShownWindow()
        let source = PromiseSourceView(frame: rect(10, 20, 100, 50))
        source.writers = writers
        let target = ItemDropView(frame: rect(200, 20, 100, 50))
        target.registerForDraggedTypes([ItemPromise.itemType])
        window.contentView?.addSubview(source)
        window.contentView?.addSubview(target)
        return (platform, window, source, target)
    }

    @MainActor
    private func spin(until done: () -> Bool) {
        let deadline = Date(timeIntervalSinceNow: 10)
        while !done(), Date() < deadline { _ = RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01)) }
    }

    func testInsideTheAppThePromiseCarriesTheItemAndWritesNothing() {
        onMainActor {
            let promise = ItemPromise(itemID: "7")
            let (platform, window, source, target) = stage([promise])
            window.headless.userPointerDown(at: CGPoint(x: 30, y: 240))
            window.headless.userPointerMove(to: CGPoint(x: 35, y: 240))
            guard let drag = platform.activeDrag else { return XCTFail("no drag began") }
            XCTAssertEqual(drag.promises.map(\.name), ["Item 7.txt"], "the delegate names the file as the drag begins")
            XCTAssertEqual(drag.allowed, [.copy, .move])
            drag.drop(at: CGPoint(x: 250, y: 240))
            XCTAssertEqual(target.received, ["7"], "the subclass's own type reaches a destination in the app")
            XCTAssertEqual(target.promiseTypes, ["public.plain-text"], "with the promised file's type")
            XCTAssertTrue(target.source as AnyObject === source)
            XCTAssertEqual(source.ended, [.move])
            XCTAssertTrue(promise.written.isEmpty, "nothing is written for a drop in the app")
            window.headless.userPointerUp(at: CGPoint(x: 250, y: 240))
        }
    }

    func testAnotherApplicationGetsTheFilesTheDelegateWritesOnItsQueue() throws {
        try onMainActor {
            let document = ItemPromise(itemID: "1")
            let folder = ItemPromise(itemID: "2", isFolder: true)
            let (platform, window, source, _) = stage([document, folder])
            window.headless.userPointerDown(at: CGPoint(x: 30, y: 240))
            window.headless.userPointerMove(to: CGPoint(x: 35, y: 240))
            let drag = try XCTUnwrap(platform.activeDrag)
            XCTAssertEqual(drag.promises.map(\.name), ["Item 1.txt", "Item 2"])
            drag.dropOutside(into: destination)
            spin { drag.isFinished }
            XCTAssertEqual(source.ended, [.copy])
            XCTAssertEqual(document.written.count, 1, "the delegate writes once per drop")
            XCTAssertEqual(folder.written.count, 1)
            XCTAssertTrue((document.written + folder.written).allSatisfy(\.onQueue), "on the queue it gave")
            let own = try XCTUnwrap(drag.promiseFolder)
            XCTAssertEqual(document.written[0].url.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL,
                           own.standardizedFileURL, "in a folder of the drag's own")
            XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent("Item 1.txt"), encoding: .utf8), "item 1")
            XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent("Item 2/Notes.txt"), encoding: .utf8), "inside")
            XCTAssertFalse(FileManager.default.fileExists(atPath: own.path), "the drag's folder is removed")
            window.headless.userPointerUp(at: CGPoint(x: 250, y: 240))
        }
    }

    func testWithoutAQueueTheDelegateWritesOnTheMainQueue() throws {
        try onMainActor {
            let writer = MainQueueWriter()
            let provider = NSFilePromiseProvider(fileType: "public.plain-text", delegate: writer)
            XCTAssertTrue(provider.delegate === writer)
            XCTAssertEqual(provider.fileType, "public.plain-text")
            let (platform, window, source, _) = stage([provider])
            window.headless.userPointerDown(at: CGPoint(x: 30, y: 240))
            window.headless.userPointerMove(to: CGPoint(x: 35, y: 240))
            let drag = try XCTUnwrap(platform.activeDrag)
            drag.dropOutside(into: destination)
            XCTAssertTrue(writer.onMain.isEmpty, "the write is queued, not made inside the drop")
            spin { drag.isFinished }
            XCTAssertEqual(writer.onMain, [true])
            XCTAssertEqual(source.ended, [.copy])
            XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent("Main.txt"), encoding: .utf8), "main")
            window.headless.userPointerUp(at: CGPoint(x: 250, y: 240))
        }
    }

    func testAProviderWithoutADelegatePromisesNothing() {
        onMainActor {
            let provider = NSFilePromiseProvider()
            provider.fileType = "public.data"
            provider.userInfo = ["row": 3]
            XCTAssertNil(provider.delegate)
            XCTAssertNil(provider._platformPromise())
            XCTAssertEqual(provider.writableTypes(for: .general).map(\.rawValue), ["com.apple.pasteboard.promised-file-content-type"])
            XCTAssertEqual(provider.pasteboardPropertyList(forType: NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-content-type")) as? String,
                           "public.data")
            XCTAssertTrue(NSFilePromiseReceiver.readableDraggedTypes.contains("com.apple.pasteboard.promised-file-content-type"))
        }
    }

    func testTheDelegateIsNotRetained() {
        var writer: MainQueueWriter? = MainQueueWriter()
        weak let gone = writer
        let provider = NSFilePromiseProvider(fileType: "public.data", delegate: writer!)
        writer = nil
        XCTAssertNil(gone)
        XCTAssertNil(provider.delegate)
    }
}
