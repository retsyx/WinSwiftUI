@testable import FoundationCompat
import Synchronization
import WSUDarwin
import XCTest

/// What a file presenter hears of changes that nobody coordinated.
final class PresentedItemTests: XCTestCase {
    private final class Presenter: NSObject, NSFilePresenter {
        let presentedItemOperationQueue = OperationQueue()
        private let place: Mutex<URL?>
        private let told = Mutex<[String]>([])

        init(_ url: URL?) {
            place = Mutex(url)
            presentedItemOperationQueue.maxConcurrentOperationCount = 1
        }

        var presentedItemURL: URL? {
            get { place.withLock { $0 } }
            set { place.withLock { $0 = newValue } }
        }
        var calls: [String] { told.withLock { $0 } }
        func forget() { told.withLock { $0 = [] } }
        private func note(_ call: String) { told.withLock { $0.append(call) } }

        func presentedItemDidChange() { note("changed") }
        func presentedItemDidMove(to newURL: URL) { presentedItemURL = newURL; note("moved to \(newURL.lastPathComponent)") }
        func presentedSubitemDidAppear(at url: URL) { note("appeared \(below(url))") }
        func presentedSubitemDidChange(at url: URL) { note("changed \(below(url))") }
        func presentedSubitem(at oldURL: URL, didMoveTo newURL: URL) { note("moved \(below(oldURL)) to \(below(newURL))") }

        private func below(_ url: URL) -> String {
            let start = (presentedItemURL?.path ?? "") + "/"
            return url.path.hasPrefix(start) ? String(url.path.dropFirst(start.count)) : url.path
        }
    }

    private var folder: URL!
    private let manager = FileManager.default

    override func setUpWithError() throws {
        folder = try Probe.makeFolder("PresentedItems")
    }

    override func tearDownWithError() throws {
        for presenter in NSFileCoordinator.filePresenters { NSFileCoordinator.removeFilePresenter(presenter) }
        try manager.removeItem(at: folder)
    }

    private func presenter(of url: URL?) -> Presenter {
        let presenter = Presenter(url)
        NSFileCoordinator.addFilePresenter(presenter)
        return presenter
    }

    private func wait(for presenter: Presenter, toHear call: String, file: StaticString = #filePath, line: UInt = #line) {
        let end = Date() + 10
        while !presenter.calls.contains(call), Date() < end { Thread.sleep(forTimeInterval: 0.01) }
        XCTAssertTrue(presenter.calls.contains(call), "\(call): \(presenter.calls)", file: file, line: line)
    }

    private func package(_ name: String, in parent: URL? = nil, _ text: String = "1") throws -> URL {
        let url = (parent ?? folder).appendingPathComponent(name, isDirectory: true)
        try manager.createDirectory(at: url.appendingPathComponent("parts"), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url.appendingPathComponent("manifest"))
        return url
    }

    func testAFileThatIsWrittenHasChanged() throws {
        let url = folder.appendingPathComponent("File.txt")
        try Data("1".utf8).write(to: url)
        let first = presenter(of: url), second = presenter(of: url)
        let other = presenter(of: folder.appendingPathComponent("File.txt.other"))
        try Data("22".utf8).write(to: url)
        wait(for: first, toHear: "changed")
        wait(for: second, toHear: "changed")
        // Written beside and renamed over it.
        first.forget()
        try Data("333".utf8).write(to: url, options: .atomic)
        wait(for: first, toHear: "changed")
        XCTAssertEqual(Set(first.calls), ["changed"])
        XCTAssertEqual(other.calls, [])

        NSFileCoordinator.removeFilePresenter(first)
        first.forget()
        second.forget()
        try Data("4444".utf8).write(to: url)
        wait(for: second, toHear: "changed")
        XCTAssertEqual(first.calls, [])
    }

    func testWhatChangesBelowAFolder() throws {
        let url = try package("Design.pkg"), presenter = presenter(of: url)
        try Data("2".utf8).write(to: url.appendingPathComponent("parts/new"))
        wait(for: presenter, toHear: "appeared parts/new")
        presenter.forget()

        // A file that is replaced by renaming is not told under its temporary name.
        let temporary = url.appendingPathComponent(".manifest.tmp")
        try Data("22".utf8).write(to: temporary)
        XCTAssertEqual(WSUDarwin.rename(temporary.path, url.appendingPathComponent("manifest").path), 0)
        let end = Date() + 10
        while !presenter.calls.contains(where: { $0.hasSuffix(" manifest") }), Date() < end { Thread.sleep(forTimeInterval: 0.01) }
        XCTAssertTrue(presenter.calls.contains { $0.hasSuffix(" manifest") }, "\(presenter.calls)")
        XCTAssertFalse(presenter.calls.contains { $0.contains("tmp") && !$0.contains(" to ") }, "\(presenter.calls)")
        presenter.forget()

        try manager.moveItem(at: url.appendingPathComponent("parts/new"), to: url.appendingPathComponent("parts/named"))
        wait(for: presenter, toHear: "moved parts/new to parts/named")
        try manager.removeItem(at: url.appendingPathComponent("parts/named"))
        wait(for: presenter, toHear: "changed parts/named")
    }

    func testAnItemThatIsMovedIsFollowed() throws {
        let url = try package("Design.pkg"), presenter = presenter(of: url)
        let renamed = folder.appendingPathComponent("Renamed.pkg", isDirectory: true)
        try manager.moveItem(at: url, to: renamed)
        wait(for: presenter, toHear: "moved to Renamed.pkg")
        XCTAssertEqual(presenter.presentedItemURL, renamed)
        XCTAssertFalse(presenter.calls.contains("changed"))

        try Data("2".utf8).write(to: renamed.appendingPathComponent("manifest"))
        wait(for: presenter, toHear: "changed manifest")
        let elsewhere = folder.appendingPathComponent("Elsewhere", isDirectory: true)
        try manager.createDirectory(at: elsewhere, withIntermediateDirectories: false)
        let moved = elsewhere.appendingPathComponent("Moved.pkg", isDirectory: true)
        try manager.moveItem(at: renamed, to: moved)
        wait(for: presenter, toHear: "moved to Moved.pkg")
        XCTAssertEqual(presenter.presentedItemURL?.standardizedFileURL.path, moved.standardizedFileURL.path)
        presenter.forget()
        try Data("3".utf8).write(to: moved.appendingPathComponent("manifest"))
        wait(for: presenter, toHear: "changed manifest")
    }

    /// A design named `3" bracket` is kept on the disk under a name written
    /// otherwise (NamePaths.swift). Its presenter is told in the app's names:
    /// of what changes below it, when it is renamed in Explorer, and when it
    /// goes to a folder of such a name.
    func testAPresenterIsToldTheNamesTheAppHas() throws {
        // On the disk as Windows names it; the presenter's URL is the app's.
        let onDisk = try package("3\u{02BA} bracket.pkg")
        let url = _wsuAppURL(onDisk)
        XCTAssertEqual(url.lastPathComponent, "3\" bracket.pkg")
        let presenter = presenter(of: url)

        try Data("2".utf8).write(to: onDisk.appendingPathComponent("parts/Bob's \u{29F5}lid.step"))
        wait(for: presenter, toHear: "appeared parts/Bob's \\lid.step")
        presenter.forget()

        // Renamed in Explorer, to another name that holds a look-alike.
        let renamed = folder.appendingPathComponent("Lid\u{097D} v2.pkg", isDirectory: true)
        try manager.moveItem(at: onDisk, to: renamed)
        wait(for: presenter, toHear: "moved to Lid? v2.pkg")
        XCTAssertEqual(presenter.presentedItemURL?.lastPathComponent, "Lid? v2.pkg")
        XCTAssertEqual(presenter.presentedItemURL.map(_wsuFileSystemURL)?.path, renamed.path)
        XCTAssertFalse(presenter.calls.contains("changed"))
        presenter.forget()

        // Moved to a folder of such a name.
        let elsewhere = folder.appendingPathComponent("A\u{239C}B", isDirectory: true)
        try manager.createDirectory(at: elsewhere, withIntermediateDirectories: false)
        let moved = elsewhere.appendingPathComponent("Lid\u{097D} v2.pkg", isDirectory: true)
        try manager.moveItem(at: renamed, to: moved)
        wait(for: presenter, toHear: "moved to Lid? v2.pkg")
        XCTAssertEqual(presenter.presentedItemURL?._wsuPath.hasSuffix("/A|B/Lid? v2.pkg"), true, "\(String(describing: presenter.presentedItemURL))")
        presenter.forget()
        try Data("3".utf8).write(to: moved.appendingPathComponent("manifest"))
        wait(for: presenter, toHear: "changed manifest")
    }

    func testAnItemThatIsReplacedOrRemovedHasChanged() throws {
        let url = try package("Design.pkg"), presenter = presenter(of: url)
        let new = try package("New.pkg", "2")
        _ = try manager._wsuReplaceItemAt(url, withItemAt: new, options: .usingNewMetadataOnly)
        wait(for: presenter, toHear: "changed")
        XCTAssertFalse(presenter.calls.contains { $0.hasPrefix("moved to") }, "\(presenter.calls)")
        presenter.forget()
        try manager.removeItem(at: url)
        wait(for: presenter, toHear: "changed")
        XCTAssertFalse(presenter.calls.contains { $0.hasPrefix("moved to") }, "\(presenter.calls)")
        presenter.forget()
        _ = try package("Design.pkg", "3")
        wait(for: presenter, toHear: "changed")
    }

    /// The watch keeps nobody from renaming or removing the item's folder,
    /// and goes on when the folder is there again.
    func testAFolderThatGoesAndComesBack() throws {
        let designs = folder.appendingPathComponent("Designs", isDirectory: true), aside = folder.appendingPathComponent("Aside", isDirectory: true)
        let url = try package("Design.pkg", in: designs), presenter = presenter(of: url)
        try manager.moveItem(at: designs, to: aside)
        try manager.moveItem(at: aside, to: designs)
        try Data("2".utf8).write(to: url.appendingPathComponent("manifest"))
        wait(for: presenter, toHear: "changed manifest")
        try manager.removeItem(at: designs)
        XCTAssertFalse(manager.fileExists(atPath: designs.path))
        wait(for: presenter, toHear: "changed")
        presenter.forget()
        _ = try package("Design.pkg", in: designs, "3")
        wait(for: presenter, toHear: "changed")
        presenter.forget()
        try Data("4".utf8).write(to: url.appendingPathComponent("manifest"))
        wait(for: presenter, toHear: "changed manifest")
    }

    /// A coordinated write is told once it is over, however long it takes.
    func testACoordinatedWriteIsToldWhenItIsDone() throws {
        let url = try package("Design.pkg"), presenter = presenter(of: url)
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: [], error: nil) { url in
            for number in 0..<3 {
                try? Data("\(number)".utf8).write(to: url.appendingPathComponent("manifest"))
                Thread.sleep(forTimeInterval: 0.3)
            }
            XCTAssertEqual(presenter.calls, [])
        }
        wait(for: presenter, toHear: "changed manifest")
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(presenter.calls, ["changed manifest"])
    }

    /// A presenter that gets its item after it was registered.
    func testAnItemGivenLater() throws {
        let presenter = presenter(of: nil), url = folder.appendingPathComponent("Later.txt")
        presenter.presentedItemURL = url
        NSFileCoordinator(filePresenter: presenter).coordinate(writingItemAt: url, options: [], error: nil) { try? Data("1".utf8).write(to: $0) }
        // It is followed once the write is over, which nobody is told.
        let end = Date() + 10
        while !presenter.calls.contains("changed"), Date() < end {
            try Data("22".utf8).write(to: url)
            Thread.sleep(forTimeInterval: 0.05)
        }
        XCTAssertTrue(presenter.calls.contains("changed"))
    }

    /// A share that does not answer holds up nobody but the presenters of
    /// what is on it, and those no longer than a moment.
    func testAnItemThatCannotBeReachedHoldsNobodyUp() throws {
        let far = folder.appendingPathComponent("Unreachable", isDirectory: true).appendingPathComponent("Design.pkg", isDirectory: true)
        let isOver = Mutex(false)
        PresentedItemWatcher._unreachableForTesting = { path in
            guard path.contains("Unreachable") else { return false }
            let end = Date() + 6
            while !isOver.withLock({ $0 }), Date() < end { Thread.sleep(forTimeInterval: 0.01) }
            return true
        }
        defer {
            isOver.withLock { $0 = true }
            PresentedItemWatcher._unreachableForTesting = nil
        }
        func time(_ body: () -> Void) -> TimeInterval {
            let start = Date()
            body()
            return Date().timeIntervalSince(start)
        }
        let stuck = Presenter(far)
        XCTAssertLessThan(time { NSFileCoordinator.addFilePresenter(stuck) }, 3)
        let url = try package("Design.pkg"), near = Presenter(url)
        XCTAssertLessThan(time { NSFileCoordinator.addFilePresenter(near) }, 2)
        try Data("2".utf8).write(to: url.appendingPathComponent("manifest"))
        wait(for: near, toHear: "changed manifest")
        XCTAssertLessThan(time {
            NSFileCoordinator.removeFilePresenter(stuck)
            NSFileCoordinator.removeFilePresenter(near)
        }, 2)
        XCTAssertFalse(isOver.withLock { $0 })
    }

    /// Presents an item whose place only one thread of the app's knows, as
    /// one that keeps it with its windows does.
    private final class Bound: NSObject, NSFilePresenter {
        static let isThere = DispatchSpecificKey<Bool>()
        let presentedItemOperationQueue = OperationQueue()
        private let url: URL, queue: DispatchQueue
        private let unanswered = Mutex(0)
        var timesNotAnswered: Int { unanswered.withLock { $0 } }

        init(_ url: URL, on queue: DispatchQueue) {
            (self.url, self.queue) = (url, queue)
            queue.setSpecific(key: Self.isThere, value: true)
        }

        var presentedItemURL: URL? {
            guard DispatchQueue.getSpecific(key: Self.isThere) != true else { return url }
            // `queue.sync`, that gives up in the end.
            let answered = DispatchSemaphore(value: 0)
            queue.async { answered.signal() }
            if answered.wait(timeout: .now() + 3) == .timedOut { unanswered.withLock { $0 += 1 } }
            return url
        }
    }

    func testAPresenterThatAsksTheThreadThatAddsAnother() throws {
        let app = DispatchQueue(label: "app"), url = try package("Design.pkg"), beside = try package("Beside.pkg")
        let bound = Bound(url, on: app), other = Presenter(beside)
        app.sync { NSFileCoordinator.addFilePresenter(bound) }
        app.sync {
            for _ in 0..<3 {
                // The presenters are asked where their items are once it is over.
                NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: [], error: nil) { url in
                    try? Data("2".utf8).write(to: url.appendingPathComponent("manifest"))
                }
                NSFileCoordinator.addFilePresenter(other)
                NSFileCoordinator.removeFilePresenter(other)
            }
        }
        XCTAssertEqual(bound.timesNotAnswered, 0)
    }

    private final class Silent: NSObject, NSFilePresenter {
        let presentedItemURL: URL?
        let presentedItemOperationQueue = OperationQueue()
        init(_ url: URL) { presentedItemURL = url }
        deinit { NSFileCoordinator.removeFilePresenter(self) }
    }

    /// A presenter may take itself off the list as it goes.
    func testAPresenterThatGoesAway() throws {
        let url = try package("Design.pkg")
        for _ in 0..<20 {
            let silent = Silent(url)
            NSFileCoordinator.addFilePresenter(silent)
            try Data("2".utf8).write(to: url.appendingPathComponent("manifest"))
        }
        let presenter = presenter(of: url)
        try Data("3".utf8).write(to: url.appendingPathComponent("manifest"))
        wait(for: presenter, toHear: "changed manifest")
    }
}
