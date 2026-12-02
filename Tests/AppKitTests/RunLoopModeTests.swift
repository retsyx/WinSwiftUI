@testable import WSUAppKit
import Synchronization
import XCTest

/// AppKit's run-loop modes.
///
/// On a Mac the event-tracking and modal-panel modes are common modes of
/// the main run loop, so that a timer added for `.common` fires while the
/// loop runs in either. Foundation on Windows offers no way to make a mode
/// common: Core Foundation's `CFRunLoopAddCommonMode` is linked into
/// Foundation.dll and not exported from it, and `RunLoop` has no API for it
/// (see `RunLoop.Mode.eventTracking`). This test records that, so that a
/// toolchain that changes it is noticed.
final class RunLoopModeTests: XCTestCase {
    func testEventTrackingIsNotACommonModeOnWindows() {
        onMainActor {
            let fired = Mutex(0)
            let timer = Timer(timeInterval: 0.01, repeats: true) { _ in fired.withLock { $0 += 1 } }
            RunLoop.main.add(timer, forMode: .common)
            defer { timer.invalidate() }
            let ran = RunLoop.main.run(mode: .eventTracking, before: Date(timeIntervalSinceNow: 0.1))
            XCTAssertFalse(ran, "the mode has nothing in it: AppKit could not make it common. If this fails, Foundation "
                + "may now allow it; make .eventTracking and .modalPanel common modes of the main run loop")
            XCTAssertEqual(fired.withLock { $0 }, 0)
            // The default mode is common, and the timer fires there.
            let deadline = Date(timeIntervalSinceNow: 1)
            while fired.withLock({ $0 }) == 0, Date() < deadline { _ = RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05)) }
            XCTAssertGreaterThan(fired.withLock { $0 }, 0)
        }
    }
}
