import Foundation
import WinSDK

// The power assertions this process holds: what it has asked of the system
// so that it does not sleep, or turn the display off, while the process
// works. Two of Apple's APIs make them, and one lists them:
//
// - `ProcessInfo.beginActivity(options:reason:)` (ProcessActivity.swift), for
//   an activity that disables idle sleep of the system or of the display;
// - IOKit's `IOPMAssertionCreateWithName` (the `WSUIOKit` module);
// - IOKit's `IOPMCopyAssertionsByProcess`, where a Mac lists an activity's
//   assertion beside those made through IOKit, under the activity's reason.
//
// So the list is kept here, below both. Each assertion that is in effect is
// a power request of Windows's (`PowerCreateRequest`), which `powercfg
// /requests` shows under the same reason.

/// A kind of power assertion, by the name IOKit gives it.
public enum _WSUPowerAssertionType: String, Sendable {
    /// The system does not sleep for want of user activity.
    case preventUserIdleSystemSleep = "PreventUserIdleSystemSleep"
    /// The display does not dim or turn off for want of user activity, and
    /// the system does not sleep under it.
    case preventUserIdleDisplaySleep = "PreventUserIdleDisplaySleep"
}

/// A power assertion as it is listed.
public struct _WSUPowerAssertion: Sendable {
    /// Its number in this process, which is never zero.
    public var id: UInt32
    public var type: _WSUPowerAssertionType
    public var name: String
    /// Whether it is in effect; one made at level off is only listed.
    public var isOn: Bool
}

/// A power request of Windows's with the kinds of request set on it, or nil
/// when Windows refuses it. `reason` is copied when the request is made.
internal func _wsuMakePowerRequest(reason: String, _ types: [POWER_REQUEST_TYPE]) -> (handle: HANDLE, types: [POWER_REQUEST_TYPE])? {
    var context = REASON_CONTEXT()
    context.Version = ULONG(POWER_REQUEST_CONTEXT_VERSION)
    context.Flags = DWORD(POWER_REQUEST_CONTEXT_SIMPLE_STRING)
    let made: HANDLE? = reason.withCString(encodedAs: UTF16.self) { text in
        context.Reason.SimpleReasonString = UnsafeMutablePointer(mutating: text)
        return PowerCreateRequest(&context)
    }
    guard let made, made != INVALID_HANDLE_VALUE else { return nil }
    return (made, types.filter { PowerSetRequest(made, $0) })
}

/// Takes a power request back.
internal func _wsuEndPowerRequest(_ handle: HANDLE, _ types: [POWER_REQUEST_TYPE]) {
    for type in types { PowerClearRequest(handle, type) }
    CloseHandle(handle)
}

/// The process's list of power assertions.
internal final class _WSUPowerAssertions: @unchecked Sendable {
    static let shared = _WSUPowerAssertions()

    private struct Entry {
        var assertion: _WSUPowerAssertion
        /// The power request of an assertion made here, as opposed to one
        /// that is only listed for its owner, which holds the request.
        var request: (handle: HANDLE, types: [POWER_REQUEST_TYPE])?
    }

    private let lock = NSLock()
    private var entries: [Entry] = []
    private var lastID: UInt32 = 0

    private func add(_ type: _WSUPowerAssertionType, _ name: String, isOn: Bool,
                     request: (handle: HANDLE, types: [POWER_REQUEST_TYPE])?) -> UInt32 {
        lock.withLock {
            lastID = lastID == .max ? 1 : lastID + 1
            entries.append(Entry(assertion: _WSUPowerAssertion(id: lastID, type: type, name: name, isOn: isOn), request: request))
            return lastID
        }
    }

    /// Lists an assertion whose owner holds its power request, and returns
    /// its number, to take it off the list with.
    func list(_ type: _WSUPowerAssertionType, named name: String) -> UInt32 {
        add(type, name, isOn: true, request: nil)
    }

    /// Makes an assertion and lists it: in effect, a power request of
    /// Windows's that keeps the system awake, and the display on for the
    /// display's kind. Nil when Windows refuses the request.
    func make(_ type: _WSUPowerAssertionType, named name: String, isOn: Bool) -> UInt32? {
        guard isOn else { return add(type, name, isOn: false, request: nil) }
        let types = type == .preventUserIdleDisplaySleep ? [PowerRequestDisplayRequired, PowerRequestSystemRequired]
            : [PowerRequestSystemRequired]
        guard let request = _wsuMakePowerRequest(reason: name, types) else { return nil }
        guard request.types.count == types.count else {
            _wsuEndPowerRequest(request.handle, request.types)
            return nil
        }
        return add(type, name, isOn: true, request: request)
    }

    /// Takes an assertion off the list, and its power request back if it
    /// was made here. False when no assertion has the number.
    @discardableResult
    func remove(_ id: UInt32) -> Bool {
        let entry = lock.withLock { () -> Entry? in
            guard let index = entries.firstIndex(where: { $0.assertion.id == id }) else { return nil }
            return entries.remove(at: index)
        }
        guard let entry else { return false }
        if let request = entry.request { _wsuEndPowerRequest(request.handle, request.types) }
        return true
    }

    var all: [_WSUPowerAssertion] { lock.withLock { entries.map(\.assertion) } }
}

/// Makes a power assertion of this process's and returns its number, or nil
/// when Windows refuses what it asks. One that is not on is listed and asks
/// nothing.
public func _wsuMakePowerAssertion(_ type: _WSUPowerAssertionType, named name: String, isOn: Bool = true) -> UInt32? {
    _WSUPowerAssertions.shared.make(type, named: name, isOn: isOn)
}

/// Releases a power assertion made by `_wsuMakePowerAssertion`. False when
/// the process has none of that number.
public func _wsuReleasePowerAssertion(_ id: UInt32) -> Bool {
    _WSUPowerAssertions.shared.remove(id)
}

/// The power assertions this process holds, in the order they were made:
/// those made by `_wsuMakePowerAssertion`, and the activities of
/// `ProcessInfo` that keep the system or the display awake, each under its
/// reason.
public func _wsuPowerAssertions() -> [_WSUPowerAssertion] {
    _WSUPowerAssertions.shared.all
}
