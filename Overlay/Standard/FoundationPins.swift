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

// `Process` is the shim's, which launches by the rules of
// Docs/process-and-sandbox.md and keeps a sandboxed launch sandboxed.
// FoundationCompat declares it under Foundation's name, which is enough
// where the name is called (`Process()`), but a file that also imports
// Foundation itself finds two types of that name wherever it writes the type
// (`let process: Process`). A name declared in the app's own module wins
// over both.
typealias Process = FoundationCompat.Process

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

    // Closing is pinned so that a descriptor borrowed from the file handle,
    // and a `flock` lock held through it, end when the file handle is closed
    // and not when the descriptor table next looks.

    /// Closes the file.
    func close() throws {
        try _wsuClose(self)
    }

    /// Closes the file, without reporting failure.
    func closeFile() {
        try? _wsuClose(self)
    }
}

extension FileManager {
    // POSIX permissions. Windows Foundation takes `.posixPermissions` for
    // the read-only attribute alone and reports every item as private and
    // owned by user 0. These forward to FoundationCompat, where a mode
    // becomes an access control list and is read back from one. A call that
    // carries no mode behaves as Foundation's does. See
    // Docs/darwin-descriptors.md, "Ownership and permissions".

    /// Creates a directory, with the permissions among `attributes` if there are any.
    func createDirectory(
        at url: URL, withIntermediateDirectories createIntermediates: Bool, attributes: [FileAttributeKey: Any]? = nil
    ) throws {
        try _wsuCreateDirectory(at: url, withIntermediateDirectories: createIntermediates, attributes: attributes)
    }

    /// Creates a directory, with the permissions among `attributes` if there are any.
    func createDirectory(
        atPath path: String, withIntermediateDirectories createIntermediates: Bool, attributes: [FileAttributeKey: Any]? = nil
    ) throws {
        try _wsuCreateDirectory(atPath: path, withIntermediateDirectories: createIntermediates, attributes: attributes)
    }

    /// Creates a file with the given contents, and with the permissions among `attr` if there are any.
    @discardableResult
    func createFile(atPath path: String, contents data: Data?, attributes attr: [FileAttributeKey: Any]? = nil) -> Bool {
        _wsuCreateFile(atPath: path, contents: data, attributes: attr)
    }

    /// Sets attributes of an item; `.posixPermissions` changes who may use it.
    func setAttributes(_ attributes: [FileAttributeKey: Any], ofItemAtPath path: String) throws {
        try _wsuSetAttributes(attributes, ofItemAtPath: path)
    }

    /// The attributes of an item, with its real permissions and owner.
    func attributesOfItem(atPath path: String) throws -> [FileAttributeKey: Any] {
        try _wsuAttributesOfItem(atPath: path)
    }
}

extension FileManager {
    // Launching. A Mac app asks whether a path is executable before it
    // launches it, and finds its tools by looking for their names in the
    // directories of `PATH`. Both are answered by the rules `Process`
    // launches by, and both take a path in the POSIX form `PATH` is shown
    // in. See Docs/process-and-sandbox.md.

    /// Whether launching the path would find something to run.
    func isExecutableFile(atPath path: String) -> Bool {
        _wsuIsExecutableFile(atPath: path)
    }

    /// Whether an item exists; a program named without its `.exe` does.
    func fileExists(atPath path: String) -> Bool {
        _wsuFileExists(atPath: path)
    }

    /// Whether an item exists, and whether it is a directory.
    func fileExists(atPath path: String, isDirectory: UnsafeMutablePointer<ObjCBool>?) -> Bool {
        _wsuFileExists(atPath: path, isDirectory: isDirectory)
    }
}

extension FileManager {
    // Directory lookups. Windows Foundation spells these as the environment
    // variables they come from do (an 8.3 name, another case, a lower-case
    // drive letter); a Mac gives the file system's own spelling, and Mac code
    // compares them as text with paths that went through `realpath`. These
    // return each directory as its folders list it, links not followed. See
    // FoundationCompat/DirectoryLookups.swift.

    /// The temporary directory for the current user.
    var temporaryDirectory: URL { _wsuTemporaryDirectory }

    /// The home directory for the current user.
    var homeDirectoryForCurrentUser: URL { _wsuHomeDirectoryForCurrentUser }

    /// The home directory for the named user.
    func homeDirectory(forUser userName: String) -> URL? {
        _wsuHomeDirectory(forUser: userName)
    }

    /// The URLs for the directory in the domains.
    func urls(for directory: FileManager.SearchPathDirectory, in domainMask: FileManager.SearchPathDomainMask) -> [URL] {
        _wsuURLs(for: directory, in: domainMask)
    }

    /// The URL for the directory in the domain, created if asked.
    func url(
        for directory: FileManager.SearchPathDirectory, in domain: FileManager.SearchPathDomainMask,
        appropriateFor url: URL?, create shouldCreate: Bool
    ) throws -> URL {
        try _wsuURL(for: directory, in: domain, appropriateFor: url, create: shouldCreate)
    }
}

/// The temporary directory for the current user, in the file system's spelling.
func NSTemporaryDirectory() -> String { _wsuNSTemporaryDirectory() }

/// The home directory for the current user, in the file system's spelling.
func NSHomeDirectory() -> String { _wsuNSHomeDirectory() }

extension ProcessInfo {
    /// The environment, with `PATH` in POSIX form: entries separated by
    /// `:`, each written `/c/Users/...`. A Mac app splits it on colons.
    var environment: [String: String] {
        _wsuEnvironment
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
