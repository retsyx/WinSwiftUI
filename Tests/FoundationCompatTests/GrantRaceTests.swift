@testable import FoundationCompat
import Synchronization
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

    /// What a launch does for a folder it may read (`Sandbox.Session.grantLocations`).
    private static func grant(_ identifier: SecurityIdentifier, on path: String) -> DWORD {
        guard let reader = AccessList.open(path, write: false) else { return GetLastError() }
        let granted = AccessList.hasOwnEntry(reader, mask: AccessList.read, for: identifier)
        CloseHandle(reader)
        if granted { return 0 }
        guard let writer = AccessList.open(path) else { return GetLastError() }
        defer { CloseHandle(writer) }
        return AccessList.grantTree(writer, mask: AccessList.read, to: identifier)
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
                let code = AccessList.withLock { turn -> DWORD in
                    guard turn.isHeld else { return DWORD.max }
                    return GrantRaceTests.grant(identifiers[index], on: path)
                }
                results.lock()
                failures[index] = code
                results.unlock()
            }
            XCTAssertEqual(failures, Array(repeating: 0, count: identifiers.count))
            lost.append(shutOut(identifiers).count)
        }
        XCTAssertEqual(lost, Array(repeating: 0, count: 10), "grants lost to one another in each round")
    }

    // MARK: A tree counts as granted only once all of it is

    func testATreeIsGrantedInTwoStepsAndItsOwnEntryIsTheMark() throws {
        let path = Probe.windows(folder)
        let identifier = madeUpIdentifier()
        let before = try XCTUnwrap(Probe.accessList(path))
        XCTAssertEqual(GrantRaceTests.grant(identifier, on: path), 0)

        // The folder: an entry for what is below, and one of its own that nothing inherits.
        let below = "(A;OICIIO;0x1200a9;;;\(identifier.text))", own = "(A;;0x1200a9;;;\(identifier.text))"
        let after = try XCTUnwrap(Probe.accessList(path))
        XCTAssertTrue(after.contains(below) && after.contains(own), after)
        // Nothing else of its list has changed, its marks included.
        XCTAssertEqual(after.replacingOccurrences(of: below, with: "").replacingOccurrences(of: own, with: ""), before)
        // Everything below has the entry by inheritance, and can be read.
        XCTAssertEqual(shutOut([identifier]), [])
        for item in AccessList.descendants(of: path) {
            let list = try XCTUnwrap(Probe.accessList(item.path))
            XCTAssertTrue(list.contains(item.isDirectory ? "(A;OICIID;0x1200a9;;;\(identifier.text))" : "(A;ID;0x1200a9;;;\(identifier.text))"), "\(item.path): \(list)")
        }
        // A second launch finds it granted and writes nothing.
        XCTAssertEqual(GrantRaceTests.grant(identifier, on: path), 0)
        XCTAssertEqual(Probe.accessList(path), after)
    }

    /// A launch that was killed while the system was still writing the lists
    /// below, or a grant that lost them to another's, leaves the folder with
    /// an entry and files below without it. The folder then has no entry of
    /// its own, and the next launch grants the tree again.
    func testATreeWhoseGrantDidNotGetBelowIsGrantedAgain() throws {
        let path = Probe.windows(folder)
        // The entry of the first step, on the folder and on nothing below; and
        // the entry a grant made before there were two steps left, likewise.
        for flags in [AccessList.subtree | AccessList.below, AccessList.subtree] {
            let identifier = madeUpIdentifier()
            let handle = try XCTUnwrap(AccessList.open(path))
            XCTAssertEqual(AccessList.addOwnEntry(handle, mask: AccessList.read, for: identifier, flags: flags), 0)
            CloseHandle(handle)
            XCTAssertTrue(Probe.accessList(path)?.contains(identifier.text) == true)
            let items = AccessList.descendants(of: path)
            XCTAssertFalse(items.isEmpty)
            for item in items {
                XCTAssertFalse(Probe.accessList(item.path)?.contains(identifier.text) == true, "the entry went below: \(item.path)")
            }

            XCTAssertEqual(GrantRaceTests.grant(identifier, on: path), 0)
            XCTAssertEqual(shutOut([identifier]), [], "flags \(flags)")
            let list = try XCTUnwrap(Probe.accessList(path))
            XCTAssertTrue(list.contains("(A;OICIIO;0x1200a9;;;\(identifier.text))") && list.contains("(A;;0x1200a9;;;\(identifier.text))"), list)
            XCTAssertFalse(list.contains("(A;OICI;0x1200a9;;;\(identifier.text))"), "the earlier entry stayed: \(list)")
        }
    }

    /// While the system writes the lists below, which takes long for a
    /// runtime, the folder must not say that the tree is granted: a second
    /// launch that looked then would start a child that cannot read its files.
    func testAFolderSaysItIsGrantedOnlyWhenEverythingBelowIs() throws {
        // Enough below that the system is a while at it.
        for index in 0..<30 {
            let sub = folder.appendingPathComponent("more\(index)")
            try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
            for file in 0..<50 { try Data("x".utf8).write(to: sub.appendingPathComponent("m\(file).py")) }
        }
        let path = Probe.windows(folder)
        let items = [path] + AccessList.descendants(of: path).map(\.path)
        let identifier = madeUpIdentifier()
        let done = DispatchSemaphore(value: 0)
        let result = Mutex<DWORD>(DWORD.max)
        Thread {
            let code = AccessList.withLock { turn in turn.isHeld ? GrantRaceTests.grant(identifier, on: path) : DWORD.max }
            result.withLock { $0 = code }
            done.signal()
        }.start()

        // Another launch's look at the folder, again and again until the grant is over.
        var looks = 0, shutWhenGranted: [String] = []
        var finished = false
        while !finished, shutWhenGranted.isEmpty {
            finished = done.wait(timeout: .now()) == .success
            guard let reader = AccessList.open(path, write: false) else { continue }
            let granted = AccessList.hasOwnEntry(reader, mask: AccessList.read, for: identifier)
            CloseHandle(reader)
            looks += 1
            guard granted else { continue }
            shutWhenGranted = items.filter { item in
                guard let handle = AccessList.open(item, write: false) else { return true }
                defer { CloseHandle(handle) }
                return !AccessList.allows(handle, mask: AccessList.read, toAnyOf: [identifier])
            }
            break
        }
        if !finished { done.wait() }
        XCTAssertEqual(result.withLock { $0 }, 0)
        XCTAssertEqual(shutWhenGranted, [], "the folder said it was granted while these were not")
        XCTAssertGreaterThan(looks, 0)
        XCTAssertEqual(shutOut([identifier]), [])
    }

    // MARK: The lock

    func testTheLockIsOneForEveryLaunch() throws {
        // Taken again on the same thread, as a launch's grant and its removal may be.
        XCTAssertEqual(AccessList.withLock { _ in AccessList.withLock { $0.isHeld ? 7 : 0 } }, 7)
        // Another thread waits for it.
        let holding = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let order = Mutex<[String]>([])
        Thread {
            AccessList.withLock { _ in
                holding.signal()
                release.wait()
                order.withLock { $0.append("first") }
            }
        }.start()
        holding.wait()
        let second = Thread {
            AccessList.withLock { turn in order.withLock { $0.append(turn.isHeld ? "second" : "second, without the lock") } }
        }
        second.start()
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(order.withLock { $0 }, [], "the second waits while the first holds it")
        release.signal()
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            let count = order.withLock { $0.count }
            if count == 2 { break }
            Thread.sleep(forTimeInterval: 0.01)
        }
        XCTAssertEqual(order.withLock { $0 }, ["first", "second"])
    }

    /// The lists, the notes of grants and the AppContainers are the user's
    /// in every session, so the lock and its sign of life are too: named in
    /// the namespace all sessions share, after the user, and open to the
    /// user and the system only. (That a second session finds them takes a
    /// second session to show.)
    func testTheLockIsTheUsersInEverySessionAndNobodyElses() throws {
        let user = try XCTUnwrap(SecurityIdentifier.currentUser).text
        XCTAssertTrue(AccessList.lockName.hasPrefix("Global\\"), AccessList.lockName)
        XCTAssertTrue(AccessList.lockName.hasSuffix("." + user), AccessList.lockName)
        AccessList.withLock { turn in
            XCTAssertTrue(turn.isHeld)
            let mutex = AccessList.lockName.withCString(encodedAs: UTF16.self) { OpenMutexW(DWORD(READ_CONTROL), false, $0) }
            let beat = (AccessList.lockName + ".beat").withCString(encodedAs: UTF16.self) { OpenEventW(DWORD(READ_CONTROL), false, $0) }
            // 0x1F0001 and 0x1F0003: all a mutex and all an event has to give.
            XCTAssertEqual(mutex.flatMap(Probe.kernelObjectList), ["allow 1f0001 \(user)", "allow 1f0001 S-1-5-18"])
            XCTAssertEqual(beat.flatMap(Probe.kernelObjectList), ["allow 1f0003 \(user)", "allow 1f0003 S-1-5-18"])
            for handle in [mutex, beat] { if let handle { CloseHandle(handle) } }
        }
    }

    /// How a wait for the lock ended, and after how long.
    private func waitForTheLock(quiet: DWORD, cap: DWORD) -> (turn: AccessList.Turn, seconds: TimeInterval) {
        let started = Date()
        let turn = AccessList.withLock(quiet: quiet, cap: cap) { $0 }
        return (turn, Date().timeIntervalSince(started))
    }

    private func reason(_ turn: AccessList.Turn) -> String {
        if case .gaveUp(let why) = turn { return why }
        return "held"
    }

    func testAWaitEndsWhenTheHolderShowsNoSignOfLife() throws {
        // Something holds the lock and does nothing: in life a program of the
        // user's that was stopped, or one that is hostile.
        let holder = try HeldAccessListLock()
        defer { holder.release() }
        let (turn, seconds) = waitForTheLock(quiet: 400, cap: 60_000)
        XCTAssertFalse(turn.isHeld)
        XCTAssertTrue(reason(turn).contains("no sign of life"), reason(turn))
        XCTAssertGreaterThanOrEqual(seconds, 0.35, "it did not wait for the lock at all")
        XCTAssertLessThan(seconds, 5, "it waited far past its bound")
    }

    /// Launches that take the lock one after another, each for less than a
    /// wait for a silent holder lasts, hold it between them for longer: the
    /// one at the end of the queue waits them all out.
    func testAWaitLastsWhileTheLockChangesHands() throws {
        let holder = try HeldAccessListLock(beat: 0.3)
        let released = DispatchSemaphore(value: 0)
        Thread {
            Thread.sleep(forTimeInterval: 2.5)
            holder.release()
            released.signal()
        }.start()
        let (turn, seconds) = waitForTheLock(quiet: 1_000, cap: 60_000)
        released.wait()
        XCTAssertEqual(turn, .held, reason(turn))
        XCTAssertGreaterThanOrEqual(seconds, 2.0, "it had the lock while another held it")
    }

    /// A launch that holds the lock for long, as one that grants a whole
    /// runtime does, shows life by itself all the while.
    func testAHolderAtWorkShowsLifeByItself() throws {
        let holding = DispatchSemaphore(value: 0)
        Thread {
            AccessList.withLock { _ in
                holding.signal()
                Thread.sleep(forTimeInterval: 4)
            }
        }.start()
        holding.wait()
        let (turn, seconds) = waitForTheLock(quiet: 2_500, cap: 60_000)
        XCTAssertEqual(turn, .held, reason(turn))
        XCTAssertGreaterThanOrEqual(seconds, 3.0, "it had the lock while another held it")
    }

    func testAWaitEndsAtTheCapThoughTheHolderShowsLife() throws {
        let holder = try HeldAccessListLock(beat: 0.2)
        defer { holder.release() }
        let (turn, seconds) = waitForTheLock(quiet: 5_000, cap: 1_200)
        XCTAssertFalse(turn.isHeld)
        XCTAssertTrue(reason(turn).contains("the most a launch waits"), reason(turn))
        XCTAssertGreaterThanOrEqual(seconds, 1.1)
        XCTAssertLessThan(seconds, 5, "it waited far past the cap")
        // The bounds every launch uses have an end.
        XCTAssertLessThanOrEqual(AccessList.lockWait, 60_000)
        XCTAssertLessThanOrEqual(AccessList.lockCap, 900_000)
    }
}
