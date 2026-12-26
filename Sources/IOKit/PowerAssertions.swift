// WSUIOKit: stands in for Apple's IOKit framework, of which it has the
// power assertions of `IOKit.pwr_mgt` (IOPMLib) and nothing else.
//
// A power assertion asks the system not to sleep, or not to turn the display
// off, for want of user activity. On Windows one that is on is a power
// request (`PowerCreateRequest`) under the assertion's name, which keeps the
// system awake and, for the display's kind, the display on. The list of the
// process's assertions is FoundationCompat's (PowerAssertions.swift), where
// the activities of `ProcessInfo` are listed too, as IOKit lists them on a
// Mac.
//
// `kIOPMAssertionTypePreventSystemSleep` is not here: it keeps a Mac awake
// when its lid is closed, and Windows lets no program refuse a sleep the
// user asks for.

@_exported import Foundation
@_exported import WSUCoreFoundation
import FoundationCompat

/// The result of an IOKit function.
public typealias IOReturn = Int32

/// The function succeeded.
public let kIOReturnSuccess: IOReturn = 0

// The other results these functions give, with Apple's values. Swift on a
// Mac does not import them (their macros compute them), so they have no
// names here either.
internal let returnError = IOReturn(bitPattern: 0xE000_02BC)        // kIOReturnError: Windows refused the request
internal let returnBadArgument = IOReturn(bitPattern: 0xE000_02C2)  // kIOReturnBadArgument
internal let returnUnsupported = IOReturn(bitPattern: 0xE000_02C7)  // kIOReturnUnsupported: a kind of assertion not offered
internal let returnNotFound = IOReturn(bitPattern: 0xE000_02F0)     // kIOReturnNotFound: no assertion of that number

/// Identifies a power assertion of the process.
public typealias IOPMAssertionID = UInt32

/// The number that is no assertion's.
public let kIOPMNullAssertionID = 0

/// Whether an assertion is in effect.
public typealias IOPMAssertionLevel = UInt32

/// The assertion is not in effect.
public let kIOPMAssertionLevelOff = 0
/// The assertion is in effect.
public let kIOPMAssertionLevelOn = 255

/// Prevents the system from sleeping for want of user activity. The display
/// may dim and turn off.
public let kIOPMAssertionTypePreventUserIdleSystemSleep = _WSUPowerAssertionType.preventUserIdleSystemSleep.rawValue

/// Prevents the display from dimming and turning off for want of user
/// activity, and the system from sleeping under it.
public let kIOPMAssertionTypePreventUserIdleDisplaySleep = _WSUPowerAssertionType.preventUserIdleDisplaySleep.rawValue

/// The key of an assertion's name in its dictionary.
public let kIOPMAssertionNameKey = "AssertName"
/// The key of an assertion's type, one of the `kIOPMAssertionType` strings.
public let kIOPMAssertionTypeKey = "AssertType"
/// The key of an assertion's level, a number.
public let kIOPMAssertionLevelKey = "AssertLevel"

/// Creates a power assertion of the given type and level under a name that
/// says who holds it and why, and gives its identifier, to release it with.
///
/// Returns `kIOReturnSuccess`, or another value when the assertion was not
/// made: an argument is missing or the level is neither on nor off, the type
/// is one this layer does not offer, or Windows refused the request.
public func IOPMAssertionCreateWithName(
    _ AssertionType: CFString!, _ AssertionLevel: IOPMAssertionLevel, _ AssertionName: CFString!,
    _ AssertionID: UnsafeMutablePointer<IOPMAssertionID>!
) -> IOReturn {
    guard let AssertionType, let AssertionName, let AssertionID,
          AssertionLevel == IOPMAssertionLevel(kIOPMAssertionLevelOn) || AssertionLevel == IOPMAssertionLevel(kIOPMAssertionLevelOff)
    else { return returnBadArgument }
    guard let type = _WSUPowerAssertionType(rawValue: AssertionType as String) else { return returnUnsupported }
    let isOn = AssertionLevel == IOPMAssertionLevel(kIOPMAssertionLevelOn)
    guard let id = _wsuMakePowerAssertion(type, named: AssertionName as String, isOn: isOn) else { return returnError }
    AssertionID.pointee = id
    return kIOReturnSuccess
}

/// Releases an assertion that `IOPMAssertionCreateWithName` made. Returns
/// `kIOReturnSuccess`, or another value when the process has no assertion
/// with that identifier.
public func IOPMAssertionRelease(_ AssertionID: IOPMAssertionID) -> IOReturn {
    _wsuReleasePowerAssertion(AssertionID) ? kIOReturnSuccess : returnNotFound
}

/// Gives a dictionary of the power assertions held, by process: its keys
/// are process identifiers, numbers, and each value is an array of the
/// process's assertions, each a dictionary with `kIOPMAssertionTypeKey`,
/// `kIOPMAssertionLevelKey` and `kIOPMAssertionNameKey`. The caller releases
/// the dictionary.
///
/// Only this process's assertions are listed, those made through IOKit and
/// the activities of `ProcessInfo` that keep the system or the display
/// awake: Windows does not tell an ordinary account what other processes
/// have requested. A process with none has no entry.
public func IOPMCopyAssertionsByProcess(_ AssertionsByPID: UnsafeMutablePointer<Unmanaged<CFDictionary>?>!) -> IOReturn {
    guard let AssertionsByPID else { return returnBadArgument }
    let assertions: [[String: Any]] = _wsuPowerAssertions().map { assertion in
        [kIOPMAssertionTypeKey: assertion.type.rawValue,
         kIOPMAssertionLevelKey: NSNumber(value: assertion.isOn ? kIOPMAssertionLevelOn : kIOPMAssertionLevelOff),
         kIOPMAssertionNameKey: assertion.name]
    }
    let byProcess = NSMutableDictionary()
    if !assertions.isEmpty {
        byProcess[NSNumber(value: ProcessInfo.processInfo.processIdentifier)] = assertions
    }
    AssertionsByPID.pointee = Unmanaged.passRetained(byProcess)
    return kIOReturnSuccess
}
