// Power assertions as Mac code reads them, compiled the way an app is. LAD's
// tests check that an activity it begins keeps the system awake and not the
// display, by looking for the activity's assertion among the process's own:
// the helper below is theirs. `import IOKit.pwr_mgt` there is `import IOKit`
// once `objc-lower` has been at it, since a shim has no submodules.
import ObjectiveC
import FoundationCompat

import Darwin
import Foundation
import IOKit
import XCTest

final class PowerAssertionAppShapedTests: XCTestCase {
    /// This process's power assertions with the given name, by type.
    private static func assertionTypes(named name: String) -> [String] {
        var copied: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&copied) == kIOReturnSuccess,
              let byProcess = copied?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return [] }
        return (byProcess[NSNumber(value: getpid())] ?? [])
            .filter { $0[kIOPMAssertionNameKey] as? String == name }
            .compactMap { $0[kIOPMAssertionTypeKey] as? String }
    }

    func testAnActivityHoldsOneIdleSleepAssertionWithoutKeepingTheDisplayAwake() {
        let reason = "WinSwiftUI sleep prevention test \(UUID().uuidString)"
        XCTAssertTrue(Self.assertionTypes(named: reason).isEmpty)
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: reason)
        XCTAssertEqual(Self.assertionTypes(named: reason), [kIOPMAssertionTypePreventUserIdleSystemSleep])
        ProcessInfo.processInfo.endActivity(activity)
        XCTAssertTrue(Self.assertionTypes(named: reason).isEmpty)
    }

    func testAnAssertionMadeThroughIOKitAsMacCodeMakesIt() {
        let reason = "WinSwiftUI IOKit test \(UUID().uuidString)"
        var assertion = IOPMAssertionID(0)
        let result = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                                 IOPMAssertionLevel(kIOPMAssertionLevelOn), reason as CFString, &assertion)
        XCTAssertEqual(result, kIOReturnSuccess)
        XCTAssertEqual(Self.assertionTypes(named: reason), [kIOPMAssertionTypePreventUserIdleDisplaySleep])
        XCTAssertEqual(IOPMAssertionRelease(assertion), kIOReturnSuccess)
        XCTAssertTrue(Self.assertionTypes(named: reason).isEmpty)
    }
}
