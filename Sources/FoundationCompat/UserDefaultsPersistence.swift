// Defaults that reach the disk as they change, as a Mac's do.
//
// On a Mac the system saves a value set in `UserDefaults` moments after it is
// set, and Apple tells apps not to call `synchronize()`. Windows Foundation
// keeps a changed value in memory until `synchronize()` is called, so a Mac
// app loses every default when it quits (LAD asked for its agent at every
// launch). Here a store that changed is synchronized moments later, on a
// queue of its own, and the standard store once more as the app ends.
//
// A change is seen where it is made: the standard overlay pins
// `UserDefaults`'s setters in app modules (`set(_:forKey:)` in its six forms,
// `removeObject(forKey:)`) and forwards them to the `_wsu` members below, and
// the shim's own writers call `_wsuDefaultsChanged(_:)`. A write made
// elsewhere to the standard store is saved as the app ends.
//
// Saving is off until the application's runtime turns it on at launch, which
// AppKit does on every platform but the headless one: tests run there, and a
// test writes nothing outside its own folder.
//
// Where a store is kept. Windows Foundation keeps a store as
// `<name>.plist` (the standard store's name is the bundle identifier, or the
// program's file name) in the account's local application data folder, which
// it finds from the account's name and nothing else. So a program given a
// profile of its own (a tool's run of an app) would read and write the
// user's own defaults. Here an app's stores are kept under the same names, in
// the local application data folder the environment names, as the profile's
// other folders are found (DirectoryLookups.swift): for the user it is the
// same file. Core Foundation takes a store named by an absolute path as that
// file, so the standard overlay pins `UserDefaults.standard` to
// `_wsuStandardDefaults`, a store named by its path, and
// `init?(suiteName:)` and the persistent-domain members to name a suite by
// its path; the shim's own code uses `_wsuStandardDefaults` too. `UserDefaults()` is not pinned: it is
// Foundation's standard store, kept where Windows Foundation keeps it.

import Foundation
import WinSDK

/// The app's standard store, kept in the local application data folder the
/// environment names. The standard overlay pins `UserDefaults.standard` to it.
public var _wsuStandardDefaults: UserDefaults { _WSUStandardDefaults.store }

private enum _WSUStandardDefaults {
    nonisolated(unsafe) static let store = UserDefaults(suiteName: _wsuDefaultsPath(forSuite: nil))!
}

/// The name, an absolute path without `.plist`, under which Core Foundation
/// keeps a store: a suite's name in the local application data folder the
/// environment names, or the standard store's (nil, or the bundle identifier)
/// there. A name that is already an absolute path is kept.
public func _wsuDefaultsPath(forSuite name: String?) -> String {
    _wsuDefaultsPath(forSuite: name, folder: defaultsFolder(), standardName: standardDefaultsName())
}

/// `_wsuDefaultsPath(forSuite:)` with the folder and the standard store's
/// name given.
internal func _wsuDefaultsPath(forSuite name: String?, folder: String, standardName: String) -> String {
    let name = name.flatMap { $0.isEmpty ? nil : $0 } ?? standardName
    if isAbsoluteWindowsPath(name) { return name }
    return folder + "\\" + name
}

/// The local application data folder the environment names (`LOCALAPPDATA`),
/// or the profile's own when it names none, without a trailing separator.
private func defaultsFolder() -> String {
    let name = Array("LOCALAPPDATA".utf16) + [0]
    let length = Int(GetEnvironmentVariableW(name, nil, 0))
    if length > 1 {
        var buffer = [WCHAR](repeating: 0, count: length)
        let written = Int(GetEnvironmentVariableW(name, &buffer, DWORD(length)))
        if written > 0, written < length {
            let folder = String(decoding: buffer[..<written], as: UTF16.self)
            if isAbsoluteWindowsPath(folder) { return withoutTrailingSeparators(folder) }
        }
    }
    let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    return withoutTrailingSeparators(_wsuWindowsPath(url?.path ?? ""))
}

/// The standard store's name, as Windows Foundation names it: the bundle
/// identifier, or the program's file name.
private func standardDefaultsName() -> String {
    if let identifier = Bundle.main.bundleIdentifier, !identifier.isEmpty { return identifier }
    return Bundle.main.executableURL?.lastPathComponent ?? ProcessInfo.processInfo.processName
}

private func isAbsoluteWindowsPath(_ path: String) -> Bool {
    let units = Array(path.utf8.prefix(3))
    let separators = [UInt8(ascii: "/"), UInt8(ascii: "\\")]
    let isDrivePath = units.count == 3 && units[0] < 0x80 && Character(Unicode.Scalar(units[0])).isLetter
        && units[1] == UInt8(ascii: ":") && separators.contains(units[2])
    let isUNCPath = units.count >= 2 && separators.contains(units[0]) && separators.contains(units[1])
    return isDrivePath || isUNCPath
}

private func withoutTrailingSeparators(_ path: String) -> String {
    var path = path.replacingOccurrences(of: "/", with: "\\")
    while path.count > 3, path.hasSuffix("\\") { path.removeLast() }
    return path
}

extension UserDefaults {
    /// A suite kept in the local application data folder the environment
    /// names. The standard overlay pins `init?(suiteName:)` to it.
    public convenience init?(_wsuSuiteName suitename: String?) {
        self.init(suiteName: _wsuDefaultsPath(forSuite: suitename))
    }

    // A persistent domain is the suite of its name, as on a Mac: Foundation
    // makes that suite itself, so the name is mapped as the suite's is. The
    // standard overlay pins the three members to these.

    public func _wsuPersistentDomain(forName domainName: String) -> [String: Any]? {
        persistentDomain(forName: _wsuDefaultsPath(forSuite: domainName))
    }

    public func _wsuSetPersistentDomain(_ domain: [String: Any], forName domainName: String) {
        setPersistentDomain(domain, forName: _wsuDefaultsPath(forSuite: domainName))
    }

    public func _wsuRemovePersistentDomain(forName domainName: String) {
        removePersistentDomain(forName: _wsuDefaultsPath(forSuite: domainName))
    }
}

/// Saves defaults from now on: each store that changes is synchronized
/// moments later. Writes to the standard store made before are saved too.
public func _wsuSaveDefaultsAsTheyChange() {
    _WSUDefaultsPersistence.shared.enable()
}

/// Tells that `defaults` changed. Once saving is on, the store is
/// synchronized moments later, off the calling thread.
public func _wsuDefaultsChanged(_ defaults: UserDefaults) {
    _WSUDefaultsPersistence.shared.changed(defaults)
}

/// Once saving is on, synchronizes every store waiting to be saved and the
/// standard store before returning. The application's runtime calls it as the
/// process ends.
public func _wsuSynchronizeDefaults() {
    _WSUDefaultsPersistence.shared.synchronizeNow()
}

extension UserDefaults {
    // Foundation's members, then the store saved. The standard overlay's pins
    // forward here: a pin cannot call the member it pins.

    public func _wsuSet(_ value: Any?, forKey defaultName: String) {
        set(value, forKey: defaultName)
        _wsuDefaultsChanged(self)
    }

    public func _wsuSet(_ value: Int, forKey defaultName: String) {
        set(value, forKey: defaultName)
        _wsuDefaultsChanged(self)
    }

    public func _wsuSet(_ value: Float, forKey defaultName: String) {
        set(value, forKey: defaultName)
        _wsuDefaultsChanged(self)
    }

    public func _wsuSet(_ value: Double, forKey defaultName: String) {
        set(value, forKey: defaultName)
        _wsuDefaultsChanged(self)
    }

    public func _wsuSet(_ value: Bool, forKey defaultName: String) {
        set(value, forKey: defaultName)
        _wsuDefaultsChanged(self)
    }

    public func _wsuSet(_ url: URL?, forKey defaultName: String) {
        set(url, forKey: defaultName)
        _wsuDefaultsChanged(self)
    }

    public func _wsuRemoveObject(forKey defaultName: String) {
        removeObject(forKey: defaultName)
        _wsuDefaultsChanged(self)
    }
}

/// The stores waiting to be saved. Core Foundation locks its preferences
/// itself, so a store is synchronized on this object's queue while the app
/// goes on writing to it.
internal final class _WSUDefaultsPersistence: @unchecked Sendable {
    static let shared = _WSUDefaultsPersistence()

    /// How long after a change its store is synchronized: a burst of writes
    /// is saved once.
    static let delay = DispatchTimeInterval.milliseconds(100)

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "WinSwiftUI.UserDefaults")
    private var isEnabled = false
    private var pending: [ObjectIdentifier: UserDefaults] = [:]
    private var save: (UserDefaults) -> Void = { _ = $0.synchronize() }

    /// Replaces how a store is saved, for a test, which must not write to the
    /// user's profile; returns the previous way.
    @discardableResult
    func replaceSave(_ save: @escaping (UserDefaults) -> Void) -> (UserDefaults) -> Void {
        lock.withLock {
            let previous = self.save
            self.save = save
            return previous
        }
    }

    /// Turns saving on or, for a test, off. Off, waiting stores are dropped.
    func setEnabled(_ enabled: Bool) {
        lock.withLock {
            isEnabled = enabled
            if !enabled { pending.removeAll() }
        }
    }

    func enable() {
        setEnabled(true)
        changed(_wsuStandardDefaults)
    }

    func changed(_ defaults: UserDefaults) {
        let schedule = lock.withLock { () -> Bool in
            guard isEnabled else { return false }
            let idle = pending.isEmpty
            pending[ObjectIdentifier(defaults)] = defaults
            return idle
        }
        if schedule { queue.asyncAfter(deadline: .now() + Self.delay) { self.saveWaiting() } }
    }

    func synchronizeNow() {
        guard lock.withLock({ isEnabled }) else { return }
        queue.sync { saveWaiting() }
        let save = lock.withLock { self.save }
        save(_wsuStandardDefaults)
    }

    /// Saves every store waiting, on the queue.
    private func saveWaiting() {
        let (stores, save) = lock.withLock { () -> ([UserDefaults], (UserDefaults) -> Void) in
            let stores = Array(pending.values)
            pending.removeAll()
            return (stores, self.save)
        }
        for store in stores { save(store) }
    }
}
