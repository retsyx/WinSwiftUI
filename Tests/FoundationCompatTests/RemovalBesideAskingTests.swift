@testable import FoundationCompat
import Synchronization
import WSUDarwin
import XCTest

/// A thread that keeps asking whether a file is there, as an app does that
/// waits for another thread of its own to remove a folder (`while
/// access(marker, F_OK) == 0 {}`), must not hold that other thread up: on a
/// Mac the question is one call into the system and takes no lock of the
/// app's.
final class RemovalBesideAskingTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = try Probe.makeFolder("Asking")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// How long the files of a folder take to make and to remove, while the
    /// calling thread does nothing or keeps asking for the marker.
    private func removal(asking: Bool) throws -> (seconds: TimeInterval, asked: Int) {
        let marker = folder.appendingPathComponent(".marker")
        try Data().write(to: marker)
        let files = (0..<200).map { folder.appendingPathComponent("file-\($0)") }
        for file in files { try Data().write(to: file) }
        let done = DispatchSemaphore(value: 0)
        let taken = Mutex<TimeInterval>(0)
        let failure = Mutex<String?>(nil)
        let started = Date()
        DispatchQueue(label: "removal").async {
            for file in files {
                do { try FileManager.default._wsuRemoveItem(at: file) } catch { failure.withLock { $0 = "\(error)" } }
            }
            taken.withLock { $0 = Date().timeIntervalSince(started) }
            done.signal()
        }
        var asked = 0
        if asking {
            while done.wait(timeout: .now()) != .success {
                XCTAssertEqual(WSUDarwin.access(marker.path, F_OK), 0)
                asked += 1
            }
        } else {
            done.wait()
        }
        XCTAssertNil(failure.withLock { $0 })
        return (taken.withLock { $0 }, asked)
    }

    func testRemovingFilesIsNotHeldUpByAThreadThatKeepsAskingForAnother() throws {
        let alone = try removal(asking: false)
        let beside = try removal(asking: true)
        print("200 files removed in \(alone.seconds) s; beside a thread that asked \(beside.asked) times, in \(beside.seconds) s")
        XCTAssertGreaterThan(beside.asked, 0)
        XCTAssertLessThan(beside.seconds, max(alone.seconds * 8, 2), "the removal waited on the thread that asks")
    }
}
