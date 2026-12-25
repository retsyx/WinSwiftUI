// Defaults that reach the disk as they change, as a Mac's do.
//
// On a Mac the system saves a value set in `UserDefaults` moments after it is
// set, and Apple tells apps not to call `synchronize()`. Windows Foundation
// keeps a changed value in memory until `synchronize()` is called, so a Mac
// app loses every default when it quits (LAD asked for its agent at every
// launch). Here a store that changed is synchronized moments later, on a
// queue of its own, and the standard store once more as the app ends.
//
// A change is seen where it is made: by the store. Every store an app has is
// a `_WSUUserDefaults`, a subclass that overrides the two members every
// setter of Foundation's goes through, `set(_: Any?, forKey:)` and
// `removeObject(forKey:)`, to save the store after them. The standard overlay
// pins `UserDefaults.standard` and `init?(suiteName:)` in app modules so that
// they give such a store, and `objc-lower` writes `UserDefaults()` as
// `UserDefaults(suiteName: nil)!`, which is the same store on a Mac. The
// setters themselves are not pinned: a pin is a member of an extension, which
// no subclass can override, and an app may have a subclass of its own (LAD's
// tests keep preferences in memory in one). `objc-lower` makes such a class a
// subclass of `_WSUUserDefaults`, whose `init?(suiteName:)` it can call as a
// designated initializer, where the pin, an extension's, is a convenience
// one. What that class overrides is then the app's own business: a store that
// keeps its values itself is never saved, and one that calls `super` is.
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
// its path; the shim's own code uses `_wsuStandardDefaults` too. `init()`
// cannot be pinned (an extension cannot override `NSObject`'s), which is why
// `objc-lower` writes it as the initializer that can; where the tool does not
// see it (`.init()`), it is Foundation's standard store, kept where Windows
// Foundation keeps it and saved only by `synchronize()`.

import Foundation
import WinSDK

/// The app's standard store, kept in the local application data folder the
/// environment names. The standard overlay pins `UserDefaults.standard` to it.
public var _wsuStandardDefaults: UserDefaults { _WSUStandardDefaults.store }

private enum _WSUStandardDefaults {
    nonisolated(unsafe) static let store: UserDefaults = _WSUUserDefaults(suiteName: nil)!
}

/// The class of an app's stores: `UserDefaults` kept in the local application
/// data folder the environment names, and saved moments after it changes.
/// `UserDefaults.standard` and `UserDefaults(suiteName:)` give one in an app
/// module, and an app's own subclass of `UserDefaults` is a subclass of it.
open class _WSUUserDefaults: UserDefaults {
    /// A suite kept in the local application data folder the environment
    /// names; the standard store for nil, as on a Mac.
    public override init?(suiteName suitename: String?) {
        super.init(suiteName: _wsuDefaultsPath(forSuite: suitename))
    }

    // Foundation's other setters, for an integer, a URL and the rest, call
    // these two, as a Mac's do.

    open override func set(_ value: Any?, forKey defaultName: String) {
        super.set(value, forKey: defaultName)
        _wsuDefaultsChanged(self)
    }

    open override func removeObject(forKey defaultName: String) {
        super.removeObject(forKey: defaultName)
        _wsuDefaultsChanged(self)
    }
}

/// Lets an initializer give an object of another class for the one it was
/// asked to make: an initializer of a protocol extension may assign `self`,
/// and a class's convenience initializer may delegate to it.
internal protocol _WSUReplaceableInstance {}

extension _WSUReplaceableInstance {
    init?(_wsuInstance object: Self?) {
        guard let object else { return nil }
        self = object
    }
}

extension UserDefaults: _WSUReplaceableInstance {}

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
    /// names, which saves itself: a `_WSUUserDefaults` where `UserDefaults`
    /// itself is asked for, as `UserDefaults(suiteName:)` asks. The standard
    /// overlay pins `init?(suiteName:)` to it.
    public convenience init?(_wsuSuiteName suitename: String?) {
        if Self.self == UserDefaults.self {
            self.init(_wsuInstance: _WSUUserDefaults(suiteName: suitename) as? Self)
        } else {
            self.init(suiteName: _wsuDefaultsPath(forSuite: suitename))
        }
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
