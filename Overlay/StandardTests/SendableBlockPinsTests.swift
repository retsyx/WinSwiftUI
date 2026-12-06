// Blocks as Swift 5 Mac code writes them: each changes a variable it
// captures, which a Mac allows because it imports these members from
// Objective-C as `@preconcurrency`. Without the pins (FoundationCompat/
// SendableBlocks.swift) each block is a warning, which fails this target's
// build; the tests check that the pins still reach Foundation.

import FoundationCompat
import Foundation
import XCTest

final class SendableBlockPinsTests: XCTestCase {
    func testAnObserverBlockMayChangeACapturedVariable() {
        let name = Notification.Name("SendableBlockPinsTests")
        let center = NotificationCenter()
        var received = 0
        let token = center.addObserver(forName: name, object: nil, queue: nil) { _ in received += 1 }
        center.post(name: name, object: nil)
        center.removeObserver(token)
        center.post(name: name, object: nil)
        XCTAssertEqual(received, 1)
    }

    func testAThreadBlockMayChangeACapturedVariable() {
        let finished = DispatchSemaphore(value: 0)
        var ran = false
        let thread = Thread {
            ran = true
            finished.signal()
        }
        thread.start()
        XCTAssertEqual(finished.wait(timeout: .now() + 10), .success)
        XCTAssertTrue(ran)
    }
}
