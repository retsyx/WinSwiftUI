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
// test writes nothing outside its own folder. Foundation keeps the file in
// the local application data folder, as `<bundle identifier>.plist` (or the
// process's name); that folder follows `USERPROFILE` as a new process finds
// it, so a tool's run with a profile of its own keeps its defaults there.

import Foundation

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
        changed(.standard)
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
        save(.standard)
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
