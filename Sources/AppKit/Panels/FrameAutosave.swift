import Foundation
import FoundationCompat

// Frame autosave: a window with an autosave name keeps its frame in the user
// defaults under AppKit's key, "NSWindow Frame <name>", and takes the frame
// stored there when it is given the name.
//
// The value is AppKit's frame descriptor: the window's frame and the visible
// frame of its screen, as eight whole numbers each followed by a space. Only
// the first four, the window's frame, are read back.

/// The windows that have an autosave name, and the observer that saves
/// their frames when they move or are resized.
@MainActor
enum _NSFrameAutosave {
    struct Entry {
        weak var window: NSWindow?
        var name: String
    }

    static var entries: [ObjectIdentifier: Entry] = [:]
    private static var isObserving = false

    static func key(_ name: String) -> String { "NSWindow Frame \(name)" }

    /// Forgets windows that no longer exist.
    static func prune() {
        entries = entries.filter { $0.value.window != nil }
    }

    /// Saves a window's frame whenever it moves or is resized, from the first
    /// window given a name on.
    static func observeIfNeeded() {
        guard !isObserving else { return }
        isObserving = true
        let center = NotificationCenter.default
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            _ = center.addObserver(forName: name, object: nil, queue: nil) { notification in
                let box = _UncheckedBox(notification.object as AnyObject?)
                MainActor.assumeIsolated {
                    guard let window = box.value as? NSWindow,
                          let entry = _NSFrameAutosave.entries[ObjectIdentifier(window)], entry.window === window
                    else { return }
                    window._saveFrame(usingName: entry.name)
                }
            }
        }
    }

    /// AppKit's frame descriptor for a frame on a screen.
    static func descriptor(_ frame: NSRect, screen: NSRect) -> String {
        [frame.minX, frame.minY, frame.width, frame.height, screen.minX, screen.minY, screen.width, screen.height]
            .map { "\(Int($0.rounded())) " }.joined()
    }

    /// The window frame in a frame descriptor, if it has one of positive size.
    static func frame(fromDescriptor descriptor: String) -> NSRect? {
        let numbers = descriptor.split(separator: " ").compactMap { Double($0) }
        guard numbers.count >= 4, numbers[2] > 0, numbers[3] > 0 else { return nil }
        return NSRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
    }
}

extension NSWindow {
    /// Gives the window an autosave name, taking the frame saved under it if
    /// there is one. Fails, changing nothing, when another window has the
    /// name. An empty name stops the saving.
    ///
    /// Apple does not say whether a name with nothing saved under it saves
    /// the frame at once. Here it does, so that the name always has a frame.
    func _setFrameAutosaveName(_ name: FrameAutosaveName) -> Bool {
        _NSFrameAutosave.prune()
        let id = ObjectIdentifier(self)
        if !name.isEmpty,
           _NSFrameAutosave.entries.contains(where: { $0.key != id && $0.value.name == name }) {
            return false
        }
        guard !name.isEmpty else {
            _NSFrameAutosave.entries[id] = nil
            return true
        }
        _NSFrameAutosave.entries[id] = _NSFrameAutosave.Entry(window: self, name: name)
        _NSFrameAutosave.observeIfNeeded()
        let defaults = UserDefaults.standard
        if let stored = defaults.string(forKey: _NSFrameAutosave.key(name)),
           let frame = _NSFrameAutosave.frame(fromDescriptor: stored) {
            setFrame(frame, display: true)
        }
        _saveFrame(usingName: name)
        return true
    }

    /// The window's autosave name, or the empty string.
    var _frameAutosaveName: FrameAutosaveName {
        _NSFrameAutosave.entries[ObjectIdentifier(self)]?.name ?? ""
    }

    /// Writes the window's frame to the user defaults under a name.
    func _saveFrame(usingName name: FrameAutosaveName) {
        let screenFrame = (screen ?? NSScreen.main)?.visibleFrame ?? .zero
        UserDefaults.standard._wsuSet(_NSFrameAutosave.descriptor(frame, screen: screenFrame), forKey: _NSFrameAutosave.key(name))
    }
}
