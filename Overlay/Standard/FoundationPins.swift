// Pins members that Windows Foundation has under Apple's signature but
// withholds or implements without the shim's additions. An extension member
// declared in the app's own module wins over Foundation's, and each one here
// forwards to FoundationCompat. See DESIGN.md section 5.2.
//
// A pin must not call the member it pins: inside this module that call would
// find the pin again. The `_wsu` functions in FoundationCompat are where
// Foundation's own member is reached.

import Foundation
import FoundationCompat

extension FileHandle {
    // A descriptor in an app is one of the Darwin shim's, which has a table
    // of its own. Windows Foundation marks `fileDescriptor` unavailable and
    // takes the initializers' argument for a descriptor of the C runtime, so
    // all three are pinned. See Docs/darwin-descriptors.md.

    /// The POSIX descriptor of the file.
    var fileDescriptor: Int32 { _wsuFileDescriptor(of: self) }

    /// A file handle over an open descriptor, which it closes when it goes
    /// if `closeopt` says so.
    convenience init(fileDescriptor fd: Int32, closeOnDealloc closeopt: Bool) {
        self.init(_wsuFileDescriptor: fd, closeOnDealloc: closeopt)
    }

    /// A file handle over an open descriptor, which stays the caller's to close.
    convenience init(fileDescriptor fd: Int32) {
        self.init(_wsuFileDescriptor: fd, closeOnDealloc: false)
    }
}

extension NotificationCenter {
    /// Removes every registration of the observer, the selector-based ones
    /// FoundationCompat keeps as well as Foundation's.
    func removeObserver(_ observer: Any) {
        _wsuRemoveObserver(observer)
    }

    /// Removes the observer's registrations for a notification name, a
    /// sender, or both.
    func removeObserver(_ observer: Any, name aName: NSNotification.Name?, object anObject: Any?) {
        _wsuRemoveObserver(observer, name: aName, object: anObject)
    }
}
