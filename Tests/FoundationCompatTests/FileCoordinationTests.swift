@testable import FoundationCompat
import Synchronization
import XCTest

/// Coordinated access that is cancelled, and the list of presenters.
final class FileCoordinationTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = try Probe.makeFolder("FileCoordination")
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    /// A coordinated read on a thread of its own.
    private final class Reading: @unchecked Sendable {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        let returned = DispatchSemaphore(value: 0)
        private let outcome = Mutex<(ran: Bool, domain: String?, code: Int?)>((false, nil, nil))
        var ran: Bool { outcome.withLock { $0.ran } }
        var domain: String? { outcome.withLock { $0.domain } }
        var code: Int? { outcome.withLock { $0.code } }

        func start(_ url: URL) {
            Thread.detachNewThread { [self] in
                var error: NSError?
                coordinator.coordinate(readingItemAt: url, options: [], error: &error) { _ in outcome.withLock { $0.ran = true } }
                outcome.withLock { ($0.domain, $0.code) = (error?.domain, error?.code) }
                returned.signal()
            }
        }
    }

    func testAnAccessThatWaitsIsCancelled() throws {
        let url = folder.appendingPathComponent("Design.txt")
        try Data("1".utf8).write(to: url)
        let isHeld = DispatchSemaphore(value: 0), letsGo = DispatchSemaphore(value: 0), isFree = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: [], error: nil) { _ in isHeld.signal(); letsGo.wait() }
            isFree.signal()
        }
        isHeld.wait()
        let cancelled = Reading(), patient = Reading()
        cancelled.start(url)
        patient.start(url)
        XCTAssertEqual(cancelled.returned.wait(timeout: .now() + 0.2), .timedOut)
        cancelled.coordinator.cancel()
        XCTAssertEqual(cancelled.returned.wait(timeout: .now() + 5), .success, "it waits still")
        XCTAssertFalse(cancelled.ran)
        XCTAssertEqual(cancelled.domain, NSCocoaErrorDomain)
        XCTAssertEqual(cancelled.code, NSUserCancelledError)
        XCTAssertEqual(patient.returned.wait(timeout: .now() + 0.1), .timedOut)

        letsGo.signal()
        isFree.wait()
        XCTAssertEqual(patient.returned.wait(timeout: .now() + 10), .success)
        XCTAssertTrue(patient.ran)
        XCTAssertNil(patient.code)
        // A coordinator that was cancelled before it was asked does nothing either.
        cancelled.start(url)
        XCTAssertEqual(cancelled.returned.wait(timeout: .now() + 10), .success)
        XCTAssertFalse(cancelled.ran)
        XCTAssertEqual(cancelled.code, NSUserCancelledError)
    }

    private final class Passing: NSObject, NSFilePresenter {
        private static let queue = OperationQueue()
        let presentedItemURL: URL? = nil
        var presentedItemOperationQueue: OperationQueue { Self.queue }
        deinit { NSFileCoordinator.removeFilePresenter(self) }
    }

    /// The last hold on a presenter may be the one the list has on it while
    /// it is looked through: the presenter takes itself off the list there.
    func testAPresenterThatGoesWhileTheListIsChanged() {
        let isOver = Mutex(false), ended = DispatchGroup()
        for _ in 0..<2 {
            ended.enter()
            Thread.detachNewThread {
                let staying = Passing()
                while !isOver.withLock({ $0 }) {
                    NSFileCoordinator.addFilePresenter(staying)
                    _ = NSFileCoordinator.filePresenters.count
                    NSFileCoordinator.removeFilePresenter(staying)
                }
                ended.leave()
            }
        }
        ended.enter()
        Thread.detachNewThread {
            let end = Date() + 1
            while Date() < end {
                let passing = (0..<50).map { _ in Passing() }
                for presenter in passing { NSFileCoordinator.addFilePresenter(presenter) }
            }
            isOver.withLock { $0 = true }
            ended.leave()
        }
        // Asking for the list would wait as well.
        guard ended.wait(timeout: .now() + 20) == .success else { return XCTFail("somebody waits for the list") }
        XCTAssertEqual(NSFileCoordinator.filePresenters.count, 0)
    }
}
