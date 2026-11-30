import Foundation
import XCTest
import WSUos

final class OSAllocatedUnfairLockTests: XCTestCase {
    func testStateIsReadAndWrittenUnderTheLock() {
        let lock = OSAllocatedUnfairLock(initialState: 1)
        lock.withLock { $0 += 41 }
        XCTAssertEqual(lock.withLock { $0 }, 42)
    }

    func testCopiesShareOneLockAndState() {
        let lock = OSAllocatedUnfairLock(initialState: [Int]())
        let copy = lock
        copy.withLock { $0.append(7) }
        XCTAssertEqual(lock.withLock { $0 }, [7])
    }

    func testIncrementsFromManyThreadsAreNotLost() {
        let lock = OSAllocatedUnfairLock(initialState: 0)
        DispatchQueue.concurrentPerform(iterations: 64) { _ in
            for _ in 0..<1_000 { lock.withLock { $0 += 1 } }
        }
        XCTAssertEqual(lock.withLock { $0 }, 64_000)
    }

    func testWithLockIfAvailableReturnsNilWhileHeld() {
        let lock = OSAllocatedUnfairLock()
        lock.lock()
        let held = expectation(description: "tried from another thread")
        Thread.detachNewThread {
            XCTAssertNil(lock.withLockIfAvailable { 1 })
            XCTAssertFalse(lock.lockIfAvailable())
            held.fulfill()
        }
        wait(for: [held], timeout: 10)
        lock.unlock()
        XCTAssertEqual(lock.withLockIfAvailable { 1 }, 1)
    }

    func testOwnershipIsTracked() {
        let lock = OSAllocatedUnfairLock()
        lock.precondition(.notOwner)
        lock.lock()
        lock.precondition(.owner)
        lock.unlock()
        lock.precondition(.notOwner)
    }

    func testThrowingBodyReleasesTheLock() {
        struct Failure: Error {}
        let lock = OSAllocatedUnfairLock(uncheckedState: 0)
        XCTAssertThrowsError(try lock.withLockUnchecked { _ in throw Failure() })
        XCTAssertEqual(lock.withLockIfAvailableUnchecked { $0 }, 0)
    }
}
