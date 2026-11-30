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
    /// The POSIX descriptor of the file. Windows Foundation marks its own
    /// property unavailable.
    var fileDescriptor: Int32 { _wsuFileDescriptor(of: self) }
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
