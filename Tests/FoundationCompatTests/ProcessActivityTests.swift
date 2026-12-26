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

    // MARK: The process's power assertions (PowerAssertions.swift)

    private func assertions(named name: String) -> [_WSUPowerAssertion] {
        _wsuPowerAssertions().filter { $0.name == name }
    }

    func testAnActivityThatHoldsARequestIsListedUnderItsReasonUntilItEnds() {
        let system = "WinSwiftUI activity \(UUID().uuidString)", display = system + " display", none = system + " none"
        XCTAssertTrue(assertions(named: system).isEmpty)
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: system)
        XCTAssertEqual(assertions(named: system).map(\.type), [.preventUserIdleSystemSleep])
        XCTAssertEqual(assertions(named: system).map(\.isOn), [true])

        // The display's kind for one that keeps the display on, whatever
        // else it asks; nothing for one that holds no request.
        let shown = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleDisplaySleepDisabled], reason: display)
        let quiet = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: none)
        XCTAssertEqual(assertions(named: display).map(\.type), [.preventUserIdleDisplaySleep])
        XCTAssertTrue(assertions(named: none).isEmpty)

        ProcessInfo.processInfo.endActivity(activity)
        XCTAssertTrue(assertions(named: system).isEmpty)
        ProcessInfo.processInfo.endActivity(activity)
        XCTAssertEqual(assertions(named: display).count, 1, "ending one again takes nothing else off the list")
        ProcessInfo.processInfo.endActivity(shown)
        ProcessInfo.processInfo.endActivity(quiet)
        XCTAssertTrue(assertions(named: display).isEmpty)
    }

    func testAnActivityThatIsReleasedLeavesTheList() {
        let reason = "WinSwiftUI released \(UUID().uuidString)"
        do {
            let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: reason)
            XCTAssertEqual(assertions(named: reason).count, 1)
            _ = activity
        }
        XCTAssertTrue(assertions(named: reason).isEmpty)
    }

    func testAnAssertionMadeHereIsListedUntilItIsReleased() throws {
        let name = "WinSwiftUI assertion \(UUID().uuidString)"
        let system = try XCTUnwrap(_wsuMakePowerAssertion(.preventUserIdleSystemSleep, named: name))
        let display = try XCTUnwrap(_wsuMakePowerAssertion(.preventUserIdleDisplaySleep, named: name))
        let off = try XCTUnwrap(_wsuMakePowerAssertion(.preventUserIdleSystemSleep, named: name, isOn: false))
        XCTAssertEqual(Set([system, display, off]).count, 3)
        XCTAssertFalse([system, display, off].contains(0))
        XCTAssertEqual(assertions(named: name).map(\.id), [system, display, off], "in the order they were made")
        XCTAssertEqual(assertions(named: name).map(\.type),
                       [.preventUserIdleSystemSleep, .preventUserIdleDisplaySleep, .preventUserIdleSystemSleep])
        XCTAssertEqual(assertions(named: name).map(\.isOn), [true, true, false])

        XCTAssertTrue(_wsuReleasePowerAssertion(display))
        XCTAssertEqual(assertions(named: name).map(\.id), [system, off])
        XCTAssertFalse(_wsuReleasePowerAssertion(display), "it is gone")
        XCTAssertTrue(_wsuReleasePowerAssertion(system))
        XCTAssertTrue(_wsuReleasePowerAssertion(off))
        XCTAssertTrue(assertions(named: name).isEmpty)
        XCTAssertFalse(_wsuReleasePowerAssertion(0))
    }

    func testPerformActivityRunsTheBlockAsAnActivity() {
        var ran = false
        ProcessInfo.processInfo.performActivity(options: .userInitiated, reason: "perform") { ran = true }
        XCTAssertTrue(ran)
    }
}
