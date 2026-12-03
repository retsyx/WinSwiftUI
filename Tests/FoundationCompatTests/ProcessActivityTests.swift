@testable import FoundationCompat
import WinSDK
import XCTest

/// Process activities (ProcessActivity.swift): an activity that keeps the
/// system or the display awake holds a power request of the process's own
/// until it ends.
final class ProcessActivityTests: XCTestCase {
    func testTheOptionsAreAsDocumented() {
        typealias Options = ProcessInfo.ActivityOptions
        XCTAssertTrue(Options.userInitiated.contains(.idleSystemSleepDisabled))
        XCTAssertFalse(Options.userInitiatedAllowingIdleSystemSleep.contains(.idleSystemSleepDisabled))
        XCTAssertTrue(Options.userInitiated.contains(.userInitiatedAllowingIdleSystemSleep))
        XCTAssertTrue(Options.userInteractive.contains([.userInitiated, .latencyCritical]))
        XCTAssertFalse(Options.userInitiated.contains(.idleDisplaySleepDisabled))
        XCTAssertTrue(Options.userInitiated.contains(.background))
    }

    func testAUserInitiatedActivityKeepsTheSystemAwakeUntilItEnds() throws {
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "WinSwiftUI test")
        let held = try XCTUnwrap(activity as? _ProcessActivity)
        XCTAssertNotNil(held.request)
        XCTAssertEqual(held.requestTypes.map(\.rawValue), [PowerRequestSystemRequired.rawValue])
        ProcessInfo.processInfo.endActivity(activity)
        XCTAssertNil(held.request)
        XCTAssertTrue(held.requestTypes.isEmpty)
        ProcessInfo.processInfo.endActivity(activity)
        XCTAssertNil(held.request, "ending it again does nothing")
    }

    func testOnlySleepOptionsHoldARequest() throws {
        let display = ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled, .background], reason: "display")
        let both = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleDisplaySleepDisabled], reason: "both")
        let none = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
                                                         reason: "none")
        XCTAssertEqual(try XCTUnwrap(display as? _ProcessActivity).requestTypes.map(\.rawValue),
                       [PowerRequestDisplayRequired.rawValue])
        XCTAssertEqual(try XCTUnwrap(both as? _ProcessActivity).requestTypes.map(\.rawValue),
                       [PowerRequestSystemRequired.rawValue, PowerRequestDisplayRequired.rawValue])
        XCTAssertNil(try XCTUnwrap(none as? _ProcessActivity).request)
        [display, both, none].forEach(ProcessInfo.processInfo.endActivity)
        XCTAssertNil(try XCTUnwrap(both as? _ProcessActivity).request)
    }

    func testPerformActivityRunsTheBlockAsAnActivity() {
        var ran = false
        ProcessInfo.processInfo.performActivity(options: .userInitiated, reason: "perform") { ran = true }
        XCTAssertTrue(ran)
    }
}
