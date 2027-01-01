import FoundationCompat
@testable import WSUIOKit
import XCTest

/// IOKit's power assertions (Sources/IOKit/PowerAssertions.swift). Each one
/// that is on is a power request of this process's own, held until the test
/// releases it.
final class PowerAssertionTests: XCTestCase {
    /// This process's assertions with the given name, as IOKit lists them.
    private func listed(named name: String) throws -> [[String: Any]] {
        var copied: Unmanaged<CFDictionary>?
        XCTAssertEqual(IOPMCopyAssertionsByProcess(&copied), kIOReturnSuccess)
        let byProcess = try XCTUnwrap(copied?.takeRetainedValue() as? [NSNumber: [[String: Any]]])
        XCTAssertTrue(byProcess.keys.allSatisfy { $0 == NSNumber(value: ProcessInfo.processInfo.processIdentifier) },
                      "only this process's are listed")
        return (byProcess[NSNumber(value: ProcessInfo.processInfo.processIdentifier)] ?? [])
            .filter { $0[kIOPMAssertionNameKey] as? String == name }
    }

    func testTheNamesAreApples() {
        XCTAssertEqual(kIOReturnSuccess, 0)
        XCTAssertEqual(kIOPMNullAssertionID, 0)
        XCTAssertEqual(kIOPMAssertionLevelOff, 0)
        XCTAssertEqual(kIOPMAssertionLevelOn, 255)
        XCTAssertEqual(kIOPMAssertionTypePreventUserIdleSystemSleep, "PreventUserIdleSystemSleep")
        XCTAssertEqual(kIOPMAssertionTypePreventUserIdleDisplaySleep, "PreventUserIdleDisplaySleep")
        XCTAssertEqual([kIOPMAssertionNameKey, kIOPMAssertionTypeKey, kIOPMAssertionLevelKey], ["AssertName", "AssertType", "AssertLevel"])
        XCTAssertEqual(UInt32(bitPattern: returnBadArgument), 0xE000_02C2)
        XCTAssertEqual(UInt32(bitPattern: returnNotFound), 0xE000_02F0)
    }

    func testAnAssertionIsListedWithItsTypeLevelAndNameUntilItIsReleased() throws {
        let name = "WinSwiftUI IOKit \(UUID().uuidString)"
        XCTAssertTrue(try listed(named: name).isEmpty)

        var system = IOPMAssertionID(kIOPMNullAssertionID)
        XCTAssertEqual(IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                                   IOPMAssertionLevel(kIOPMAssertionLevelOn), name as CFString, &system), kIOReturnSuccess)
        XCTAssertNotEqual(system, IOPMAssertionID(kIOPMNullAssertionID))
        var display = IOPMAssertionID(kIOPMNullAssertionID)
        XCTAssertEqual(IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                                   IOPMAssertionLevel(kIOPMAssertionLevelOn), name as CFString, &display), kIOReturnSuccess)
        var off = IOPMAssertionID(kIOPMNullAssertionID)
        XCTAssertEqual(IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                                   IOPMAssertionLevel(kIOPMAssertionLevelOff), name as CFString, &off), kIOReturnSuccess)
        XCTAssertEqual(Set([system, display, off]).count, 3)

        let assertions = try listed(named: name)
        XCTAssertEqual(assertions.compactMap { $0[kIOPMAssertionTypeKey] as? String },
                       [kIOPMAssertionTypePreventUserIdleSystemSleep, kIOPMAssertionTypePreventUserIdleDisplaySleep,
                        kIOPMAssertionTypePreventUserIdleSystemSleep])
        XCTAssertEqual(assertions.compactMap { ($0[kIOPMAssertionLevelKey] as? NSNumber)?.intValue },
                       [kIOPMAssertionLevelOn, kIOPMAssertionLevelOn, kIOPMAssertionLevelOff])
        XCTAssertEqual(assertions.compactMap { $0[kIOPMAssertionLevelKey] as? Int }, [255, 255, 0])

        XCTAssertEqual(IOPMAssertionRelease(system), kIOReturnSuccess)
        XCTAssertEqual(try listed(named: name).count, 2)
        XCTAssertEqual(IOPMAssertionRelease(system), returnNotFound, "released already")
        XCTAssertEqual(IOPMAssertionRelease(display), kIOReturnSuccess)
        XCTAssertEqual(IOPMAssertionRelease(off), kIOReturnSuccess)
        XCTAssertTrue(try listed(named: name).isEmpty)
        XCTAssertEqual(IOPMAssertionRelease(IOPMAssertionID(kIOPMNullAssertionID)), returnNotFound)
    }

    func testAnActivityOfProcessInfoIsListedUnderItsReason() throws {
        // As a Mac lists it: LAD's tests look for the assertion of an
        // activity by the activity's reason.
        let reason = "WinSwiftUI IOKit activity \(UUID().uuidString)"
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: reason)
        XCTAssertEqual(try listed(named: reason).compactMap { $0[kIOPMAssertionTypeKey] as? String },
                       [kIOPMAssertionTypePreventUserIdleSystemSleep])
        let display = ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled, .userInitiated], reason: reason + " display")
        XCTAssertEqual(try listed(named: reason + " display").compactMap { $0[kIOPMAssertionTypeKey] as? String },
                       [kIOPMAssertionTypePreventUserIdleDisplaySleep])
        ProcessInfo.processInfo.endActivity(activity)
        ProcessInfo.processInfo.endActivity(display)
        XCTAssertTrue(try listed(named: reason).isEmpty)
        XCTAssertTrue(try listed(named: reason + " display").isEmpty)
    }

    func testWhatIsNotAnAssertionIsRefused() {
        var id = IOPMAssertionID(7)
        let on = IOPMAssertionLevel(kIOPMAssertionLevelOn)
        let type = kIOPMAssertionTypePreventUserIdleSystemSleep as CFString
        XCTAssertEqual(IOPMAssertionCreateWithName(nil, on, "name" as CFString, &id), returnBadArgument)
        XCTAssertEqual(IOPMAssertionCreateWithName(type, on, nil, &id), returnBadArgument)
        XCTAssertEqual(IOPMAssertionCreateWithName(type, on, "name" as CFString, nil), returnBadArgument)
        XCTAssertEqual(IOPMAssertionCreateWithName(type, 3, "name" as CFString, &id), returnBadArgument, "a level that is neither on nor off")
        // A Mac's kinds this layer does not offer: Windows lets no program
        // refuse a sleep the user asks for.
        XCTAssertEqual(IOPMAssertionCreateWithName("PreventSystemSleep" as CFString, on, "name" as CFString, &id), returnUnsupported)
        XCTAssertEqual(id, 7, "the identifier is given only on success")
        XCTAssertEqual(IOPMCopyAssertionsByProcess(nil), returnBadArgument)
        XCTAssertNotEqual(returnBadArgument, kIOReturnSuccess)
    }

    func testAProcessWithNoAssertionsHasNoEntry() throws {
        // Other tests of this process may hold some when tests share a
        // process, so this says only what the dictionary is made of.
        var copied: Unmanaged<CFDictionary>?
        XCTAssertEqual(IOPMCopyAssertionsByProcess(&copied), kIOReturnSuccess)
        let dictionary = try XCTUnwrap(copied?.takeRetainedValue())
        XCTAssertLessThanOrEqual(dictionary.count, 1)
        if _wsuPowerAssertions().isEmpty { XCTAssertEqual(dictionary.count, 0) }
    }
}
