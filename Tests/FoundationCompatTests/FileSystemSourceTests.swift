import FoundationCompat
import WSUDarwin
import XCTest

/// File-system dispatch sources: Docs/darwin-descriptors.md, "File-system dispatch source".
final class FileSystemSourceTests: XCTestCase {
    private var folder: URL!
    private var openAtStart = 0

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("WSUSourceTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("requests"), withIntermediateDirectories: true)
        openAtStart = _wsuOpenDescriptorCount()
    }

    override func tearDownWithError() throws {
        XCTAssertEqual(_wsuOpenDescriptorCount(), openAtStart, "the test left descriptors open")
        try? FileManager.default.removeItem(at: folder)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), "something still holds the watched folder")
    }

    private var requests: URL { folder.appendingPathComponent("requests") }

    /// Opens the folder the way Mac code opens one to watch it.
    private func openForEvents(_ url: URL) -> Int32 {
        let path = url.withUnsafeFileSystemRepresentation { String(cString: $0!) }
        let descriptor = WSUDarwin.open(path, O_EVTONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(descriptor, 0, "errno \(WSUDarwin.errno)")
        return descriptor
    }

    /// Counts a source's events and lets a test wait for the next one.
    private final class Recorder: @unchecked Sendable {
        private let condition = NSCondition()
        private var events: [DispatchSource.FileSystemEvent] = []

        func record(_ event: DispatchSource.FileSystemEvent) {
            condition.lock()
            events.append(event)
            condition.broadcast()
            condition.unlock()
        }

        var all: [DispatchSource.FileSystemEvent] {
            condition.lock()
            defer { condition.unlock() }
            return events
        }

        /// Waits until more than `count` events have been recorded.
        func waitForMore(than count: Int, timeout: TimeInterval = 10) -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            condition.lock()
            defer { condition.unlock() }
            while events.count <= count {
                guard condition.wait(until: deadline) else { return false }
            }
            return true
        }
    }

    func testCreatingAFileDeliversWriteAndCancellingStopsDelivery() throws {
        let descriptor = openForEvents(requests)
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write], queue: DispatchQueue(label: "WSUSourceTests"))
        XCTAssertEqual(source.handle, descriptor)
        XCTAssertEqual(source.mask, [.write])

        let recorder = Recorder()
        // Inside the handler the source reports what it is delivering. (The
        // handler holds the source until cancellation drops the handler.)
        source.setEventHandler { recorder.record(source.data) }
        let cancelled = expectation(description: "the cancel handler ran")
        // As Mac code does: the watcher closes its descriptor when its cancellation completes.
        source.setCancelHandler {
            WSUDarwin.close(descriptor)
            cancelled.fulfill()
        }

        // Nothing is delivered before the source is started.
        try Data().write(to: requests.appendingPathComponent("early.json"))
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(recorder.all, [])
        source.resume()

        // A file created in the folder.
        try Data("{}".utf8).write(to: requests.appendingPathComponent("first.json"))
        XCTAssertTrue(recorder.waitForMore(than: 0), "creating a file delivered nothing")
        XCTAssertTrue(recorder.all.allSatisfy { $0 == .write }, "\(recorder.all)")
        // Outside the handler there is nothing pending to report.
        XCTAssertEqual(source.data, [])

        // A rename and a removal change the folder's contents too.
        Thread.sleep(forTimeInterval: 0.2)
        var seen = recorder.all.count
        try FileManager.default.moveItem(at: requests.appendingPathComponent("first.json"), to: requests.appendingPathComponent("renamed.json"))
        XCTAssertTrue(recorder.waitForMore(than: seen), "renaming a file delivered nothing")
        Thread.sleep(forTimeInterval: 0.2)
        seen = recorder.all.count
        try FileManager.default.removeItem(at: requests.appendingPathComponent("renamed.json"))
        XCTAssertTrue(recorder.waitForMore(than: seen), "removing a file delivered nothing")

        // Cancelling runs the cancel handler, once, and nothing arrives after it.
        source.cancel()
        source.cancel()
        wait(for: [cancelled], timeout: 10)
        XCTAssertTrue(source.isCancelled)
        XCTAssertEqual(fcntl(descriptor, F_GETFD), -1, "the cancel handler closed the descriptor")
        Thread.sleep(forTimeInterval: 0.2)
        seen = recorder.all.count
        try Data().write(to: requests.appendingPathComponent("late.json"))
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertEqual(recorder.all.count, seen, "an event was delivered after cancellation")
    }

    func testEventsWhileSuspendedArriveOnResume() throws {
        let descriptor = openForEvents(requests)
        defer { WSUDarwin.close(descriptor) }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write], queue: .global())
        let recorder = Recorder()
        source.setEventHandler { recorder.record(.write) }
        let registered = expectation(description: "the registration handler ran")
        source.setRegistrationHandler { registered.fulfill() }
        source.activate()
        wait(for: [registered], timeout: 10)

        source.suspend()
        try Data().write(to: requests.appendingPathComponent("one"))
        try Data().write(to: requests.appendingPathComponent("two"))
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertEqual(recorder.all, [], "a suspended source delivered an event")
        source.resume()
        XCTAssertTrue(recorder.waitForMore(than: 0), "the events seen while suspended were lost")

        let cancelled = expectation(description: "the cancel handler ran")
        source.setCancelHandler { cancelled.fulfill() }
        source.cancel()
        wait(for: [cancelled], timeout: 10)
    }

    /// The watch is on the directory that is open, not on its path.
    func testWatchFollowsTheDirectoryWhenItIsRenamed() throws {
        let descriptor = openForEvents(requests)
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write], queue: .global())
        let recorder = Recorder()
        source.setEventHandler { recorder.record(.write) }
        source.resume()

        let moved = folder.appendingPathComponent("moved")
        try FileManager.default.moveItem(at: requests, to: moved)
        try FileManager.default.createDirectory(at: requests, withIntermediateDirectories: false)
        try Data().write(to: requests.appendingPathComponent("decoy"))
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertEqual(recorder.all, [], "a change in the folder that took the old path was reported")
        try Data().write(to: moved.appendingPathComponent("real"))
        XCTAssertTrue(recorder.waitForMore(than: 0), "a change in the renamed folder was not reported")

        // A source that is let go of without being cancelled stops watching:
        // the folder can be removed afterwards (see tearDown).
        let cancelled = expectation(description: "the cancel handler ran")
        source.setCancelHandler { cancelled.fulfill() }
        source.cancel()
        wait(for: [cancelled], timeout: 10)
        WSUDarwin.close(descriptor)
    }

    func testASourceThatIsNeverStartedOrOnADeadDescriptorDoesNothing() {
        // On a descriptor that is not open: no events, and cancellation still completes.
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: 9_999, eventMask: [.write], queue: .global())
        source.setEventHandler { XCTFail("an event on a descriptor that is not open") }
        let cancelled = expectation(description: "the cancel handler ran")
        source.setCancelHandler { cancelled.fulfill() }
        source.resume()
        source.cancel()
        wait(for: [cancelled], timeout: 10)
    }
}
