import FoundationCompat

// The Apple events an application answers without being asked to: those of
// `NSAppleEventDescriptor` (FoundationCompat) that it sends itself.

extension NSApplication {
    /// Has the application answer the events the program sends itself.
    func _installAppleEventHandler() {
        NSAppleEventDescriptor._currentProcessHandler = { eventClass, eventID in
            guard eventClass == AEEventClass(kCoreEventClass) else { return false }
            switch eventID {
            // What a click on the Dock icon of a running application sends.
            case AEEventID(kAEReopenApplication):
                _onMain { NSApplication.shared._platformDidReopen() }
                return true
            default:
                return false
            }
        }
    }
}
