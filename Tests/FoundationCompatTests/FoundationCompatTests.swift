import FoundationCompat
import Synchronization
import XCTest

/// A class with methods registered the way the lowering tool registers
/// `@objc` members.
private final class Listener: NSObject {
    var received: [String] = []

    func noted(_ notification: Notification) { received.append(notification.name.rawValue) }
    func poked() { received.append("poked") }
    func echo(_ value: Any?) -> NSString { "echo \(value ?? "nil")" as NSString }

    static let registered: Void = {
        _objcRegisterMethod(Listener.self, "noted:") { o, a in o.noted(a[0]) }
        _objcRegisterMethod(Listener.self, "poked") { o, _ in o.poked() }
        _objcRegisterMethod(Listener.self, "echo:") { o, a in o.echo(a[0]) }
    }()

    override init() {
        _ = Listener.registered
        super.init()
    }
}

private class Window: NSObject {
    var isVisible = false {
        willSet { willChangeValue(for: \.isVisible) }
        didSet { didChangeValue(for: \.isVisible) }
    }
    var title = ""
}

private final class Panel: Window {}

private final class Presenter: NSObject, NSFilePresenter {
    var presentedItemURL: URL?
    let presentedItemOperationQueue = OperationQueue()
    let moved = XCTestExpectation(description: "presenter told about the move")
    var movedTo: URL?

    func presentedItemDidMove(to newURL: URL) {
        movedTo = newURL
        moved.fulfill()
    }
}

final class FoundationCompatTests: XCTestCase {
    // MARK: Selectors

    func testSelectorFunctionsAndPerform() {
        XCTAssertEqual(NSSelectorFromString("noted:"), Selector("noted:"))
        XCTAssertEqual(NSStringFromSelector(Selector("a:b:")), "a:b:")

        let listener = Listener()
        XCTAssertTrue(listener.responds(to: Selector("poked")))
        XCTAssertFalse(listener.responds(to: Selector("missing")))
        XCTAssertTrue(Listener.instancesRespond(to: Selector("noted:")))

        listener.perform(Selector("poked"))
        XCTAssertEqual(listener.received, ["poked"])
        let result = listener.perform(Selector("echo:"), with: 7)
        XCTAssertEqual(result?.takeUnretainedValue() as? NSString, "echo 7")
    }

    // MARK: Notifications

    func testSelectorObserverReceivesAndIsRemoved() {
        let center = NotificationCenter()
        let listener = Listener()
        let first = Notification.Name("first"), second = Notification.Name("second")
        center.addObserver(listener, selector: Selector("noted:"), name: first, object: nil)
        center.addObserver(listener, selector: Selector("noted:"), name: second, object: nil)
        center.addObserver(listener, selector: Selector("poked"), name: first, object: nil)

        center.post(name: first, object: nil)
        XCTAssertEqual(listener.received.sorted(), ["first", "poked"])

        center._wsuRemoveObserver(listener, name: first, object: nil)
        center.post(name: first, object: nil)
        center.post(name: second, object: nil)
        XCTAssertEqual(listener.received.sorted(), ["first", "poked", "second"])

        center._wsuRemoveObserver(listener)
        center.post(name: second, object: nil)
        XCTAssertEqual(listener.received.count, 3)
    }

    func testSelectorObserverFiltersBySenderAndIsHeldWeakly() {
        let center = NotificationCenter()
        let name = Notification.Name("sender")
        let wanted = NSObject(), other = NSObject()
        var listener: Listener? = Listener()
        weak let weakListener = listener
        center.addObserver(listener!, selector: Selector("noted:"), name: name, object: wanted)

        center.post(name: name, object: other)
        XCTAssertEqual(listener?.received, [])
        center.post(name: name, object: wanted)
        XCTAssertEqual(listener?.received, ["sender"])

        listener = nil
        XCTAssertNil(weakListener)
        center.post(name: name, object: wanted)
    }

    func testBlockObserverTokenStillRemovable() {
        let center = NotificationCenter()
        let count = Mutex(0)
        let token = center.addObserver(forName: Notification.Name("block"), object: nil, queue: nil) { _ in count.withLock { $0 += 1 } }
        center.post(name: Notification.Name("block"), object: nil)
        center._wsuRemoveObserver(token)
        center.post(name: Notification.Name("block"), object: nil)
        XCTAssertEqual(count.withLock { $0 }, 1)
    }

    // MARK: Key-value observing

    func testObservationSeesAnnouncedChanges() {
        let window = Window()
        var changes: [(old: Bool?, new: Bool?)] = []
        var observation: NSKeyValueObservation? = window.observe(\.isVisible, options: [.old, .new]) { object, change in
            XCTAssertTrue(object === window)
            changes.append((change.oldValue, change.newValue))
        }
        window.isVisible = true
        window.title = "untracked"
        window.isVisible = false
        XCTAssertEqual(changes.map(\.old), [false, true])
        XCTAssertEqual(changes.map(\.new), [true, false])

        observation?.invalidate()
        window.isVisible = true
        XCTAssertEqual(changes.count, 2)

        observation = window.observe(\.isVisible) { _, _ in changes.append((nil, nil)) }
        window.isVisible = false
        XCTAssertEqual(changes.count, 3)
        observation = nil
        window.isVisible = true
        XCTAssertEqual(changes.count, 3)
    }

    /// The observer writes the key path against the subclass and the class
    /// announces it against itself.
    func testObservationThroughASubclassKeyPath() {
        let panel = Panel()
        var seen: [Bool] = []
        let observation = panel.observe(\.isVisible, options: [.initial, .new]) { _, change in
            seen.append(change.newValue ?? false)
        }
        panel.isVisible = true
        XCTAssertEqual(seen, [false, true])
        observation.invalidate()
    }

    // MARK: Collections

    func testWeakHashTableDropsDeallocatedMembers() {
        let table = NSHashTable<NSObject>.weakObjects()
        let kept = NSObject()
        var dropped: NSObject? = NSObject()
        table.add(kept)
        table.add(dropped)
        table.add(kept)
        XCTAssertEqual(table.count, 2)
        XCTAssertTrue(table.contains(kept))

        dropped = nil
        XCTAssertEqual(table.allObjects, [kept])
        table.remove(kept)
        XCTAssertEqual(table.count, 0)
    }

    func testMapTable() {
        let table = NSMapTable<NSString, NSObject>.strongToWeakObjects()
        var value: NSObject? = NSObject()
        table.setObject(value, forKey: "key")
        XCTAssertTrue(table.object(forKey: "key") === value)
        XCTAssertEqual(table.count, 1)
        value = nil
        XCTAssertNil(table.object(forKey: "key"))
        XCTAssertEqual(table.count, 0)
    }

    // MARK: Item providers

    func testItemProviderLoadsRegisteredData() {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: "public.png", visibility: .all) { completion in
            completion(Data([1, 2, 3]), nil)
            return nil
        }
        XCTAssertEqual(provider.registeredTypeIdentifiers, ["public.png"])
        XCTAssertTrue(provider.hasItemConformingToTypeIdentifier("public.image"))
        XCTAssertFalse(provider.hasItemConformingToTypeIdentifier("public.text"))

        let loaded = expectation(description: "loaded"), missing = expectation(description: "missing")
        provider.loadDataRepresentation(forTypeIdentifier: "public.png") { data, error in
            XCTAssertEqual(data, Data([1, 2, 3]))
            XCTAssertNil(error)
            loaded.fulfill()
        }
        provider.loadDataRepresentation(forTypeIdentifier: "public.json") { data, error in
            XCTAssertNil(data)
            XCTAssertEqual((error as NSError?)?.domain, NSItemProvider.errorDomain)
            missing.fulfill()
        }
        wait(for: [loaded, missing], timeout: 5)
    }

    // MARK: File coordination

    func testCoordinationCallsTheAccessorAndExcludesOtherWriters() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("coordinated-\(UUID().uuidString)")
        var error: NSError?
        let order = Mutex<[String]>([])
        let inside = DispatchSemaphore(value: 0), finished = DispatchSemaphore(value: 0)

        DispatchQueue.global().async {
            NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: nil) { _ in
                inside.signal()
                Thread.sleep(forTimeInterval: 0.2)
                order.withLock { $0.append("first writer done") }
            }
            finished.signal()
        }
        inside.wait()
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [], error: &error) { readable in
            XCTAssertEqual(readable, url)
            order.withLock { $0.append("reader") }
        }
        finished.wait()
        XCTAssertNil(error)
        XCTAssertEqual(order.withLock { $0 }, ["first writer done", "reader"])

        // One coordinator may nest its own accesses.
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var nested = false
        coordinator.coordinate(writingItemAt: url, options: [], error: &error) { outer in
            coordinator.coordinate(writingItemAt: outer, options: .forMoving, writingItemAt: url, options: .forReplacing, error: nil) { _, _ in
                nested = true
            }
        }
        XCTAssertTrue(nested)
    }

    func testAReaderIsGivenTheNameAsTheDiskKeepsIt() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("coordinated-\(UUID().uuidString)", isDirectory: true)
        let package = folder.appendingPathComponent("Bracket.pkg", isDirectory: true)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        defer { XCTAssertNoThrow(try FileManager.default.removeItem(at: folder)) }
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var given: [URL] = []
        for name in ["Bracket.pkg", "bracket.pkg", "missing.pkg"] {
            for isDirectory in [true, false] {
                let asked = folder.appendingPathComponent(name, isDirectory: isDirectory)
                coordinator.coordinate(readingItemAt: asked, options: [], error: nil) { given.append($0) }
                let kept = name == "bracket.pkg" ? "Bracket.pkg" : name
                XCTAssertEqual(given.last, folder.appendingPathComponent(kept, isDirectory: isDirectory))
            }
        }
        // What is written keeps the name it is asked for: it may be the item's next one.
        let next = folder.appendingPathComponent("BRACKET.pkg", isDirectory: true)
        coordinator.coordinate(writingItemAt: next, options: .forReplacing, error: nil) { XCTAssertEqual($0, next) }
        coordinator.coordinate(readingItemAt: next, options: [], writingItemAt: next, options: .forReplacing, error: nil) { source, target in
            XCTAssertEqual(source, package)
            XCTAssertEqual(target, next)
        }
    }

    func testPresenterHearsAboutAMove() {
        let old = URL(fileURLWithPath: "C:/presented/old.txt"), new = URL(fileURLWithPath: "C:/presented/new.txt")
        let presenter = Presenter()
        presenter.presentedItemURL = old
        NSFileCoordinator.addFilePresenter(presenter)
        defer { NSFileCoordinator.removeFilePresenter(presenter) }
        XCTAssertTrue(NSFileCoordinator.filePresenters.contains { $0 === presenter })

        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(writingItemAt: old, options: .forMoving, error: nil) { _ in
            coordinator.item(at: old, willMoveTo: new)
            coordinator.item(at: old, didMoveTo: new)
        }
        wait(for: [presenter.moved], timeout: 5)
        XCTAssertEqual(presenter.movedTo, new)
    }

    // MARK: Dispatch sources

    func testFileSystemSourceRunsItsCancelHandler() {
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: 3, eventMask: [.write], queue: .global())
        XCTAssertEqual(source.handle, 3)
        XCTAssertEqual(source.mask, [.write])
        XCTAssertEqual(source.data, [])
        let cancelled = expectation(description: "cancel handler ran")
        source.setEventHandler {}
        source.setCancelHandler { cancelled.fulfill() }
        source.cancel()
        source.cancel()
        XCTAssertTrue(source.isCancelled)
        wait(for: [cancelled], timeout: 5)
    }
}

final class NSStringPathTests: XCTestCase {
    func testAbbreviatingWithTilde() {
        let home = NSHomeDirectory()
        XCTAssertEqual((home as NSString).abbreviatingWithTildeInPath, "~")
        XCTAssertEqual(((home + "/Documents/a.lad") as NSString).abbreviatingWithTildeInPath, "~/Documents/a.lad")
        // What follows `~` is written as a Mac writes it (PathForm.swift).
        XCTAssertEqual(((home.uppercased() + #"\Desktop"#) as NSString).abbreviatingWithTildeInPath, "~/Desktop")
        XCTAssertEqual(((home + "-other/file") as NSString).abbreviatingWithTildeInPath, home + "-other/file")
        XCTAssertEqual(("Z:/elsewhere/file" as NSString).abbreviatingWithTildeInPath, "Z:/elsewhere/file")
        // The round trip Foundation already provides.
        XCTAssertEqual(("~/x" as NSString).expandingTildeInPath.replacingOccurrences(of: "\\", with: "/"),
                       (home + "/x").replacingOccurrences(of: "\\", with: "/"))
    }
}

private final class Counter {
    var value = 0
}

final class UndoManagerTests: XCTestCase {
    private func set(_ counter: Counter, to value: Int, using manager: UndoManager) {
        let old = counter.value
        manager.registerUndo(withTarget: counter) { [unowned self] in self.set($0, to: old, using: manager) }
        counter.value = value
    }

    func testUndoAndRedoOfExplicitGroups() {
        let manager = UndoManager(), counter = Counter()
        manager.groupsByEvent = false
        XCTAssertFalse(manager.canUndo)

        manager.beginUndoGrouping()
        set(counter, to: 1, using: manager)
        set(counter, to: 2, using: manager)
        manager.setActionName("Typing")
        manager.endUndoGrouping()
        manager.beginUndoGrouping()
        set(counter, to: 3, using: manager)
        manager.endUndoGrouping()

        XCTAssertTrue(manager.canUndo)
        manager.undo()
        XCTAssertEqual(counter.value, 2)
        XCTAssertEqual(manager.undoMenuItemTitle, "Undo Typing")
        manager.undo()
        XCTAssertEqual(counter.value, 0)
        XCTAssertFalse(manager.canUndo)
        XCTAssertEqual(manager.redoMenuItemTitle, "Redo Typing")

        manager.redo()
        XCTAssertEqual(counter.value, 2)
        manager.redo()
        XCTAssertEqual(counter.value, 3)
        XCTAssertFalse(manager.canRedo)

        // A new change discards what could have been redone.
        manager.undo()
        manager.beginUndoGrouping()
        set(counter, to: 9, using: manager)
        manager.endUndoGrouping()
        XCTAssertFalse(manager.canRedo)

        manager.removeAllActions()
        XCTAssertFalse(manager.canUndo)
    }

    /// What two passes of the main run loop register is undone apart, in a
    /// process with no platform to report the passes.
    @MainActor
    func testEachPassOfTheMainLoopIsAGroup() async throws {
        let manager = UndoManager(), counter = Counter()
        set(counter, to: 1, using: manager)
        set(counter, to: 2, using: manager)
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(manager.groupingLevel, 0)
        set(counter, to: 3, using: manager)
        try await Task.sleep(for: .milliseconds(20))
        manager.undo()
        XCTAssertEqual(counter.value, 2)
        manager.redo()
        XCTAssertEqual(counter.value, 3)
        manager.undo()
        manager.undo()
        XCTAssertEqual(counter.value, 0)
    }

    func testEventGroupingAndDisabledRegistration() {
        let manager = UndoManager(), counter = Counter()
        set(counter, to: 1, using: manager)
        set(counter, to: 2, using: manager)
        XCTAssertEqual(manager.groupingLevel, 1)
        manager.undo()
        XCTAssertEqual(counter.value, 0)

        manager.disableUndoRegistration()
        set(counter, to: 5, using: manager)
        manager.enableUndoRegistration()
        XCTAssertFalse(manager.canUndo)

        set(counter, to: 6, using: manager)
        manager.removeAllActions(withTarget: counter)
        XCTAssertFalse(manager.canUndo)
    }

    /// Each pass of the run loop ends a group, also one that does not wait.
    func testAPassOfTheRunLoopEndsTheEventsGroup() {
        let manager = UndoManager(), counter = Counter()
        for wait in [0, 0.02] {
            for value in 1...3 {
                set(counter, to: value, using: manager)
                set(counter, to: value * 10, using: manager)
                _ = RunLoop.current._wsuRun(mode: .default, before: Date(timeIntervalSinceNow: wait))
                XCTAssertEqual(manager.groupingLevel, 0)
            }
            manager.undo()
            XCTAssertEqual(counter.value, 20)
            manager.undo()
            XCTAssertEqual(counter.value, 10)
            manager.undo()
            XCTAssertEqual(counter.value, 0)
            XCTAssertFalse(manager.canUndo)
        }
    }
}
