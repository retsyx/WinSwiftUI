@testable import FoundationCompat
import WinSDK
import XCTest

/// Two launches that grant read access on one folder at once, as two
/// sandboxed launches of two apps (or two test workers) do on a runtime or an
/// engine folder they share. Docs/process-and-sandbox.md, "Two kinds of grant".
///
/// Everything is done on a folder of the test's own, with identifiers made
/// up for it that no process holds.
final class GrantRaceTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = try Probe.makeFolder("GrantRace")
        for index in 0..<8 {
            let sub = folder.appendingPathComponent("sub\(index)/deeper")
            try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
            for file in 0..<12 { try Data("x".utf8).write(to: sub.appendingPathComponent("f\(file).py")) }
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), "the test's folder could not be removed")
    }

    private func madeUpIdentifier() -> SecurityIdentifier {
        var generator = SystemRandomNumberGenerator()
        return SecurityIdentifier(authority: 15, subAuthorities: [2] + (0..<7).map { _ in UInt32.random(in: 1...UInt32.max, using: &generator) })
    }

    /// Which of the identifiers cannot read the folder or one of its files.
    private func shutOut(_ identifiers: [SecurityIdentifier]) -> [Int] {
        let items = [folder.path] + AccessList.descendants(of: Probe.windows(folder)).map(\.path)
        return identifiers.indices.filter { index in
            items.contains { item in
                guard let handle = AccessList.open(item, write: false) else { return true }
                defer { CloseHandle(handle) }
                return !AccessList.allows(handle, mask: AccessList.read, toAnyOf: [identifiers[index]])
            }
        }
    }

    /// Without the lock, the same rounds lost 37 of 40 grants (measured on
    /// Windows 11 build 26300): each launch reads the list, adds its entry
    /// and writes the list back over the others'.
    func testReadGrantsMadeAtOnceUnderTheLockKeepEachOther() throws {
        let path = Probe.windows(folder)
        var lost: [Int] = []
        for _ in 0..<10 {
            let identifiers = (0..<4).map { _ in madeUpIdentifier() }
            var failures: [DWORD] = Array(repeating: 0, count: identifiers.count)
            let results = NSLock()
            DispatchQueue.concurrentPerform(iterations: identifiers.count) { index in
                // What a launch does for a location it may read (Sandbox.Session.grantLocations).
                let code = (try? AccessList.serialized { () -> DWORD in
                    guard let reader = AccessList.open(path, write: false) else { return GetLastError() }
                    let reachable = AccessList.allows(reader, mask: AccessList.read, toAnyOf: [identifiers[index]])
                    CloseHandle(reader)
                    if reachable { return 0 }
                    guard let writer = AccessList.open(path) else { return GetLastError() }
                    defer { CloseHandle(writer) }
                    return AccessList.edit(writer, removing: { _ in false }, adding: (identifiers[index], AccessList.read, AccessList.subtree))
                }) ?? DWORD.max
                results.lock()
                failures[index] = code
                results.unlock()
            }
            XCTAssertEqual(failures, Array(repeating: 0, count: identifiers.count))
            lost.append(shutOut(identifiers).count)
        }
        XCTAssertEqual(lost, Array(repeating: 0, count: 10), "grants lost to one another in each round")
    }

    func testTheLockIsOneForEveryLaunch() throws {
        // Taken again on the same thread, as a launch's grant and its removal may be.
        XCTAssertEqual(try AccessList.serialized { try AccessList.serialized { 7 } }, 7)
        // Another thread waits for it.
        let holding = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        var order: [String] = []
        let lock = NSLock()
        Thread {
            try? AccessList.serialized {
                holding.signal()
                release.wait()
                lock.lock(); order.append("first"); lock.unlock()
            }
        }.start()
        holding.wait()
        let second = Thread {
            try? AccessList.serialized { lock.lock(); order.append("second"); lock.unlock() }
        }
        second.start()
        Thread.sleep(forTimeInterval: 0.2)
        lock.lock(); XCTAssertEqual(order, [], "the second waits while the first holds it"); lock.unlock()
        release.signal()
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            lock.lock(); let count = order.count; lock.unlock()
            if count == 2 { break }
            Thread.sleep(forTimeInterval: 0.01)
        }
        lock.lock(); XCTAssertEqual(order, ["first", "second"]); lock.unlock()
    }
}
