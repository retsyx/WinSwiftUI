import Foundation
import XCTest

@testable import WSUPlatform

/// File promises in a drag the app starts: written once each, on the main
/// thread's call, in a folder of the drag's own, only when another
/// application takes the drop; the target gets what was written, and the
/// folder goes.
@MainActor
final class FilePromiseTests: XCTestCase {
    private let text = DataItem(type: "public.utf8-plain-text", data: Data("hello".utf8))
    /// Where the other application takes the drop: the test's own folder.
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
        "WSUPlatformTests-\(UUID().uuidString)", isDirectory: true)

    override func setUp() {
        super.setUp()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
        super.tearDown()
    }

    /// What the writers were asked, from any thread.
    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [(name: String, url: URL, onMain: Bool)] = []
        func add(_ name: String, _ url: URL) { lock.withLock { entries.append((name, url, Thread.isMainThread)) } }
        var all: [(name: String, url: URL, onMain: Bool)] { lock.withLock { entries } }
    }

    /// A promise written on a queue of its own: a file, or a folder with a file in it.
    private func promise(_ name: String, folder isFolder: Bool = false, failing: Bool = false, calls: Calls,
                         queue: DispatchQueue = DispatchQueue(label: "writer")) -> FilePromise {
        FilePromise(name: name) { url, completion in
            calls.add(name, url)
            queue.async {
                do {
                    if failing { throw CocoaError(.fileWriteNoPermission) }
                    if isFolder {
                        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
                        try Data("inside".utf8).write(to: url.appendingPathComponent("inside.txt"))
                    } else {
                        try Data("contents of \(name)".utf8).write(to: url, options: .withoutOverwriting)
                    }
                    completion(nil)
                } catch {
                    completion(error)
                }
            }
        }
    }

    /// Starts a drag of `items` and `promises` from an element, by the pointer.
    private func beginDrag(_ f: Fixture, items: [DataItem], promises: [FilePromise],
                           completion: @escaping @MainActor (DragOperations) -> Void) -> HeadlessDragSession? {
        let source = f.container(rect(0, 0, 100, 100))
        var started = false
        source.input.pointerDown = { _ in
            started = source.beginDrag(items: items, promises: promises, preview: nil, allowed: [.copy, .move],
                                       completion: completion)
            return true
        }
        f.window.userPointerDown(at: point(10, 10))
        XCTAssertTrue(started)
        return f.platform.activeDrag
    }

    private func spin(until done: () -> Bool) {
        let deadline = Date(timeIntervalSinceNow: 10)
        while !done(), Date() < deadline { _ = RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01)) }
    }

    func testADropOnAnotherApplicationWritesEachPromiseOnceInAFolderOfTheDragsOwn() throws {
        let f = Fixture()
        let calls = Calls()
        var completions: [DragOperations] = []
        let session = try XCTUnwrap(beginDrag(f, items: [text],
                                              promises: [promise("Notes.md", calls: calls),
                                                         promise("Datasheets", folder: true, calls: calls)]) {
            completions.append($0)
        })
        XCTAssertNil(session.promiseFolder, "nothing is written while the drag is over the app")
        session.move(to: point(200, 200))
        XCTAssertTrue(calls.all.isEmpty)

        session.dropOutside(into: folder)
        XCTAssertTrue(session.isWritingPromises)
        XCTAssertFalse(session.isFinished, "the drop waits for the writers")
        XCTAssertEqual(calls.all.map(\.name), ["Notes.md", "Datasheets"], "each promise is asked for once")
        XCTAssertTrue(calls.all.allSatisfy(\.onMain), "on the main thread")
        let own = try XCTUnwrap(session.promiseFolder)
        XCTAssertEqual(Set(calls.all.map { $0.url.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL }),
                       [own.standardizedFileURL], "in a folder of the drag's own")
        XCTAssertEqual(calls.all.map(\.url.lastPathComponent), ["Notes.md", "Datasheets"])
        XCTAssertEqual(Set(calls.all.map { $0.url.deletingLastPathComponent() }).count, 2, "a folder for each promise")

        spin { session.isFinished }
        XCTAssertEqual(completions, [.copy])
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("Notes.md"), encoding: .utf8), "contents of Notes.md")
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("Datasheets/inside.txt"), encoding: .utf8), "inside")
        XCTAssertFalse(FileManager.default.fileExists(atPath: own.path), "the drag's folder is removed")
        XCTAssertEqual(calls.all.count, 2)
        XCTAssertNil(f.platform.activeDrag)
    }

    func testADropInsideTheApplicationReadsTheItemsAndWritesNothing() throws {
        let f = Fixture()
        let calls = Calls()
        let target = f.container(rect(200, 0, 100, 100))
        var read: [String] = []
        var handlers = DropHandlers()
        handlers.entered = { _, _, _ in .copy }
        handlers.dropped = { session, _, _ in
            read = session.types
            return true
        }
        target.dropHandlers = handlers
        var completions: [DragOperations] = []
        let session = try XCTUnwrap(beginDrag(f, items: [text], promises: [promise("Notes.md", calls: calls)]) {
            completions.append($0)
        })
        session.drop(at: point(250, 50))
        XCTAssertEqual(read, ["public.utf8-plain-text"], "the promise is not among the types")
        XCTAssertEqual(completions, [.copy])
        XCTAssertTrue(calls.all.isEmpty, "a drop in the app writes no promise")
        XCTAssertNil(session.promiseFolder)
    }

    func testWhenNothingIsWrittenTheDragEndsWithNoOperation() throws {
        let f = Fixture()
        let calls = Calls()
        var completions: [DragOperations] = []
        let session = try XCTUnwrap(beginDrag(f, items: [], promises: [promise("Notes.md", failing: true, calls: calls)]) {
            completions.append($0)
        })
        session.dropOutside(into: folder)
        let own = try XCTUnwrap(session.promiseFolder)
        spin { session.isFinished }
        XCTAssertEqual(completions, [[]])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: own.path))
    }

    func testCancellingWhileWritingGivesTheTargetNothing() throws {
        let f = Fixture()
        var finishWriting: (@Sendable (Error?) -> Void)?
        var completions: [DragOperations] = []
        let held = FilePromise(name: "Late.txt") { url, completion in
            try? Data("late".utf8).write(to: url)
            finishWriting = completion
        }
        let session = try XCTUnwrap(beginDrag(f, items: [], promises: [held]) { completions.append($0) })
        session.dropOutside(into: folder)
        let own = try XCTUnwrap(session.promiseFolder)
        session.cancel()
        XCTAssertEqual(completions, [[]], "cancelled at once")
        XCTAssertTrue(FileManager.default.fileExists(atPath: own.path), "the folder stays while the writer works in it")
        finishWriting?(nil)
        spin { !FileManager.default.fileExists(atPath: own.path) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: own.path), "and goes once it is done")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [], "nothing reaches the target")
        XCTAssertEqual(completions, [[]])
    }

    func testAMoveMovesTheFilesAndAWriterCompletingTwiceIsHeardOnce() throws {
        let f = Fixture()
        var completions: [DragOperations] = []
        let twice = FilePromise(name: "Twice.txt") { url, completion in
            try? Data("once".utf8).write(to: url)
            completion(nil)
            completion(CocoaError(.fileWriteUnknown))
        }
        let session = try XCTUnwrap(beginDrag(f, items: [], promises: [twice]) { completions.append($0) })
        session.dropOutside(into: folder, operation: .move)
        spin { session.isFinished }
        XCTAssertEqual(completions, [.move])
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("Twice.txt"), encoding: .utf8), "once")
    }

    func testADragNeedsItemsOrPromises() {
        let f = Fixture()
        let source = f.container(rect(0, 0, 10, 10))
        f.window.userPointerDown(at: point(5, 5))
        XCTAssertFalse(source.beginDrag(items: [], promises: [], preview: nil, allowed: .copy) { _ in })
        XCTAssertTrue(source.beginDrag(items: [], promises: [promise("A", calls: Calls())], preview: nil, allowed: .copy) { _ in })
        f.platform.activeDrag?.cancel()
    }
}
