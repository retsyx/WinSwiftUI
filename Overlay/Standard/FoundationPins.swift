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

/// The temporary directory for the current user, in the file system's
/// spelling and a Mac app's form: `/C:/Users/me/AppData/Local/Temp/`.
func NSTemporaryDirectory() -> String { _wsuNSTemporaryDirectory() }

/// The home directory for the current user, in the file system's spelling
/// and a Mac app's form: `/C:/Users/me`, or the one `CFFIXED_USER_HOME`
/// fixes, when that is set, as on a Mac (FoundationCompat/DirectoryLookups.swift).
func NSHomeDirectory() -> String { _wsuNSHomeDirectory() }

/// The home directory for a user, in the file system's spelling and a Mac app's form.
func NSHomeDirectoryForUser(_ user: String?) -> String? { _wsuNSHomeDirectoryForUser(user) }

/// The directories of a kind, in the file system's spelling and a Mac app's form.
func NSSearchPathForDirectoriesInDomains(
    _ directory: FileManager.SearchPathDirectory, _ domainMask: FileManager.SearchPathDomainMask, _ expandTilde: Bool
) -> [String] {
    _wsuNSSearchPathForDirectoriesInDomains(directory, domainMask, expandTilde)
}

extension ProcessInfo {
    /// The environment, with `PATH` in POSIX form: entries separated by
    /// `:`, each written `/c/Users/...`. A Mac app splits it on colons.
    /// `HOME` and `TMPDIR`, where they are set, are in a Mac app's form;
    /// `HOME` is the home `CFFIXED_USER_HOME` fixes, when that is set.
    var environment: [String: String] {
        _wsuAppEnvironment
    }

    /// The program's arguments, the first, its own path, in a Mac app's form.
    var arguments: [String] {
        _wsuArguments
    }
}

// Paths in a Mac app's form. On a Mac every absolute path starts with `/`,
// and Mac code relies on it (`path.hasPrefix("/")`). Each member here gives
// an absolute drive path as `/C:/Users/me/...`, which is the file URL's own
// path, and anything else as Foundation gives it. Windows Foundation takes
// that form back wherever it takes a path. See Docs/path-form.md and
// FoundationCompat/PathForm.swift. `path(percentEncoded:)` needs no pin: it
// gives the Mac form already.

extension URL {
    /// The path, in a Mac app's form for a file URL.
    var path: String { _wsuPath }

    /// The path as relative to the base URL, in a Mac app's form when it is absolute.
    var relativePath: String { _wsuRelativePath }

    // Windows Foundation makes a relative path of a drive (`C:/`) in these two.

    /// The file URL without `.`, `..` and the like in its path.
    var standardizedFileURL: URL { _wsuStandardizedFileURL }

    /// The file URL with every symbolic link in its path followed.
    func resolvingSymlinksInPath() -> URL { _wsuResolvingSymlinksInPath() }
}

// A name with a `\` in it. A Mac's file name may hold one, and in a path in a
// Mac app's form only `/` separates. Windows Foundation takes a `\` for a
// separator in every member that makes a file URL from a path or lengthens
// one, so `Bob's \lid.step` became a file `lid.step` in a folder `Bob's `.
// Each member here makes the URL so that the `\` stays in the name when the
// path is a Mac app's or the name is appended, and is Foundation's own for
// every other path. See Docs/path-form.md, "Names Windows refuses", and
// FoundationCompat/NamePaths.swift.

extension URL {
    init(fileURLWithPath path: __shared String) { self.init(_wsuFileURLWithPath: path) }
    init(fileURLWithPath path: __shared String, isDirectory: Bool) { self.init(_wsuFileURLWithPath: path, isDirectory: isDirectory) }
    init(fileURLWithPath path: __shared String, relativeTo base: __shared URL?) { self.init(_wsuFileURLWithPath: path, relativeTo: base) }
    init(fileURLWithPath path: __shared String, isDirectory: Bool, relativeTo base: __shared URL?) {
        self.init(_wsuFileURLWithPath: path, isDirectory: isDirectory, relativeTo: base)
    }
    init(filePath path: String, directoryHint: URL.DirectoryHint = .inferFromPath, relativeTo base: URL? = nil) {
        self.init(_wsuFilePath: path, directoryHint: directoryHint, relativeTo: base)
    }

    func appendingPathComponent(_ pathComponent: String) -> URL { _wsuAppendingPathComponent(pathComponent) }
    func appendingPathComponent(_ pathComponent: String, isDirectory: Bool) -> URL {
        _wsuAppendingPathComponent(pathComponent, isDirectory: isDirectory)
    }
    mutating func appendPathComponent(_ pathComponent: String) { self = _wsuAppendingPathComponent(pathComponent) }
    mutating func appendPathComponent(_ pathComponent: String, isDirectory: Bool) {
        self = _wsuAppendingPathComponent(pathComponent, isDirectory: isDirectory)
    }
    func appending(path: String, directoryHint: URL.DirectoryHint = .inferFromPath) -> URL {
        _wsuAppending(path: path, directoryHint: directoryHint)
    }
    mutating func append(path: String, directoryHint: URL.DirectoryHint = .inferFromPath) {
        self = _wsuAppending(path: path, directoryHint: directoryHint)
    }
    func appending(component: String, directoryHint: URL.DirectoryHint = .inferFromPath) -> URL {
        _wsuAppending(component: component, directoryHint: directoryHint)
    }
    mutating func append(component: String, directoryHint: URL.DirectoryHint = .inferFromPath) {
        self = _wsuAppending(component: component, directoryHint: directoryHint)
    }
}

extension FileManager {
    /// The working directory, in a Mac app's form. Windows Foundation gives it with backslashes.
    var currentDirectoryPath: String { _wsuCurrentDirectoryPath }

    /// Changes the working directory, taking a path in any form.
    @discardableResult
    func changeCurrentDirectoryPath(_ path: String) -> Bool { _wsuChangeCurrentDirectoryPath(path) }

    /// What a symbolic link points at: an absolute destination in a Mac app's form.
    func destinationOfSymbolicLink(atPath path: String) throws -> String {
        try _wsuDestinationOfSymbolicLink(atPath: path)
    }
}

extension Bundle {
    // A bundle by a path in a Mac's `/tmp`, or a Mac application's, which
    // names the bundle that stands for the application here.
    convenience init?(path: String) { self.init(_wsuPath: path) }
    convenience init?(url: URL) { self.init(_wsuURL: url) }

    // A bundle's paths, each in a Mac app's form.
    var bundlePath: String { _wsuBundlePath }
    var resourcePath: String? { _wsuResourcePath }
    var executablePath: String? { _wsuExecutablePath }
    var privateFrameworksPath: String? { _wsuPrivateFrameworksPath }
    var sharedFrameworksPath: String? { _wsuSharedFrameworksPath }
    var sharedSupportPath: String? { _wsuSharedSupportPath }
    var builtInPlugInsPath: String? { _wsuBuiltInPlugInsPath }

    func path(forAuxiliaryExecutable executableName: String) -> String? {
        _wsuPath(forAuxiliaryExecutable: executableName)
    }

    func path(forResource name: String?, ofType ext: String?) -> String? {
        _wsuPath(forResource: name, ofType: ext)
    }

    func path(forResource name: String?, ofType ext: String?, inDirectory subpath: String?) -> String? {
        _wsuPath(forResource: name, ofType: ext, inDirectory: subpath)
    }

    func path(
        forResource name: String?, ofType ext: String?, inDirectory subpath: String?, forLocalization localizationName: String?
    ) -> String? {
        _wsuPath(forResource: name, ofType: ext, inDirectory: subpath, forLocalization: localizationName)
    }

    func paths(forResourcesOfType ext: String?, inDirectory subpath: String?) -> [String] {
        _wsuPaths(forResourcesOfType: ext, inDirectory: subpath)
    }

    func paths(forResourcesOfType ext: String?, inDirectory subpath: String?, forLocalization localizationName: String?) -> [String] {
        _wsuPaths(forResourcesOfType: ext, inDirectory: subpath, forLocalization: localizationName)
    }
}

extension NSString {
    // The path members that give a path, each in a Mac app's form for an
    // absolute path. The rest (`appendingPathComponent`, `pathComponents` and
    // the like) keep the form they are given, and need no pin.
    // `abbreviatingWithTildeInPath` is FoundationCompat's own.

    /// The path with `.` and `..` removed and a leading `~` expanded.
    var standardizingPath: String { _wsuStandardizingPath }

    /// The path with its symbolic links resolved.
    var resolvingSymlinksInPath: String { _wsuResolvingSymlinksInPath }

    /// The path with a leading `~` expanded to the home directory.
    var expandingTildeInPath: String { _wsuExpandingTildeInPath }

    // Windows Foundation's cut a name at a `\` in these two, also in a path
    // in a Mac app's form, where it is part of the name (NamePaths.swift).

    /// The path's last name.
    var lastPathComponent: String { _wsuLastPathComponent }

    /// The path without its last name.
    var deletingLastPathComponent: String { _wsuDeletingLastPathComponent }
}

// A Mac's shared temporary folder. On a Mac `/tmp` is a symbolic link to
// `/private/tmp`, and Mac code writes there by literal path. Here a path in
// `/tmp`, `/private/tmp`, `/var/tmp` or `/private/var/tmp` names the same path
// in the user's temporary folder. The path is kept as written (`url.path` is
// `/tmp/x`, as on a Mac) and converted where it reaches the file system: the
// members here, and every pin above that takes a path. Windows Foundation
// alone reads `/tmp/x` as `\tmp\x` at the root of the current drive. See
// Docs/path-form.md, "A Mac's /tmp", and FoundationCompat/TemporaryFolder.swift.
//
// A pin takes Foundation's member's place only if its type is the same, and
// Windows Foundation declares three of the initialisers with a `__shared`
// parameter, so their pins do too.

extension Data {
    /// The contents of a file.
    init(contentsOf url: __shared URL, options: Data.ReadingOptions = []) throws {
        try self.init(_wsuContentsOf: url, options: options)
    }

    /// Writes the data to a file.
    func write(to url: URL, options: Data.WritingOptions = []) throws {
        try _wsuWrite(to: url, options: options)
    }
}

extension String {
    /// The text of a file.
    init(contentsOf url: __shared URL, encoding enc: String.Encoding) throws {
        try self.init(_wsuContentsOf: url, encoding: enc)
    }

    /// The text of a file.
    init(contentsOfFile path: __shared String, encoding enc: String.Encoding) throws {
        try self.init(_wsuContentsOfFile: path, encoding: enc)
    }

    /// Writes the text to a file.
    func write(to url: URL, atomically useAuxiliaryFile: Bool, encoding enc: String.Encoding) throws {
        try _wsuWrite(to: url, atomically: useAuxiliaryFile, encoding: enc)
    }

    /// Writes the text to a file.
    func write(toFile path: String, atomically useAuxiliaryFile: Bool, encoding enc: String.Encoding) throws {
        try _wsuWrite(toFile: path, atomically: useAuxiliaryFile, encoding: enc)
    }
}

extension FileManager {
    /// The contents of a file.
    func contents(atPath path: String) -> Data? { _wsuContents(atPath: path) }

    /// The names of the items in a folder.
    func contentsOfDirectory(atPath path: String) throws -> [String] { try _wsuContentsOfDirectory(atPath: path) }

    /// The items in a folder.
    func contentsOfDirectory(
        at url: URL, includingPropertiesForKeys keys: [URLResourceKey]?, options mask: FileManager.DirectoryEnumerationOptions = []
    ) throws -> [URL] {
        try _wsuContentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: mask)
    }

    /// An enumerator of the items below a folder, by relative path.
    func enumerator(atPath path: String) -> FileManager.DirectoryEnumerator? { _wsuEnumerator(atPath: path) }

    /// An enumerator of the items below a folder.
    func enumerator(
        at url: URL, includingPropertiesForKeys keys: [URLResourceKey]?, options mask: FileManager.DirectoryEnumerationOptions = [],
        errorHandler handler: ((URL, any Error) -> Bool)? = nil
    ) -> FileManager.DirectoryEnumerator? {
        _wsuEnumerator(at: url, includingPropertiesForKeys: keys, options: mask, errorHandler: handler)
    }

    /// Removes an item.
    func removeItem(atPath path: String) throws { try _wsuRemoveItem(atPath: path) }

    /// Removes an item.
    func removeItem(at URL: URL) throws { try _wsuRemoveItem(at: URL) }

    /// Copies an item.
    func copyItem(atPath srcPath: String, toPath dstPath: String) throws { try _wsuCopyItem(atPath: srcPath, toPath: dstPath) }

    /// Copies an item.
    func copyItem(at srcURL: URL, to dstURL: URL) throws { try _wsuCopyItem(at: srcURL, to: dstURL) }

    /// Moves an item.
    func moveItem(atPath srcPath: String, toPath dstPath: String) throws { try _wsuMoveItem(atPath: srcPath, toPath: dstPath) }

    /// Moves an item.
    func moveItem(at srcURL: URL, to dstURL: URL) throws { try _wsuMoveItem(at: srcURL, to: dstURL) }

    // These take the names as the app writes them and give back the app's
    // (FoundationCompat/NamePaths.swift); a Mac's `/tmp` they leave as before.

    func subpathsOfDirectory(atPath path: String) throws -> [String] { try _wsuSubpathsOfDirectory(atPath: path) }
    func subpaths(atPath path: String) -> [String]? { _wsuSubpaths(atPath: path) }
    func createSymbolicLink(atPath path: String, withDestinationPath destPath: String) throws {
        try _wsuCreateSymbolicLink(atPath: path, withDestinationPath: destPath)
    }
    func createSymbolicLink(at url: URL, withDestinationURL destURL: URL) throws {
        try _wsuCreateSymbolicLink(at: url, withDestinationURL: destURL)
    }
    func linkItem(atPath srcPath: String, toPath dstPath: String) throws { try _wsuLinkItem(atPath: srcPath, toPath: dstPath) }
    func linkItem(at srcURL: URL, to dstURL: URL) throws { try _wsuLinkItem(at: srcURL, to: dstURL) }
}

// The six initialisers also open the file so that it can be removed and
// renamed while it is open, by this app or another program, as on a Mac:
// through WSUDarwin's `open`, which shares deletion. See
// Docs/mac-file-semantics.md, "A file held open", and
// FoundationCompat/FileHandleOpening.swift.
extension FileHandle {
    /// A file handle for reading a file.
    convenience init?(forReadingAtPath path: String) { self.init(_wsuForReadingAtPath: path) }

    /// A file handle for writing a file.
    convenience init?(forWritingAtPath path: String) { self.init(_wsuForWritingAtPath: path) }

    /// A file handle for reading and writing a file.
    convenience init?(forUpdatingAtPath path: String) { self.init(_wsuForUpdatingAtPath: path) }

    /// A file handle for reading a file.
    convenience init(forReadingFrom url: URL) throws { try self.init(_wsuForReadingFrom: url) }

    /// A file handle for writing a file.
    convenience init(forWritingTo url: URL) throws { try self.init(_wsuForWritingTo: url) }

    /// A file handle for reading and writing a file.
    convenience init(forUpdating url: URL) throws { try self.init(_wsuForUpdating: url) }
}

extension URL {
    /// The resource values of the item the URL names.
    func resourceValues(forKeys keys: Set<URLResourceKey>) throws -> URLResourceValues {
        try _wsuResourceValues(forKeys: keys)
    }

    /// Whether the item the URL names can be reached.
    func checkResourceIsReachable() throws -> Bool { try _wsuCheckResourceIsReachable() }

    /// Sets resource values of the item the URL names; quarantine properties
    /// mark it as received from elsewhere.
    mutating func setResourceValues(_ values: URLResourceValues) throws {
        try _wsuSetResourceValues(values)
    }
}

// What a file is, as a Mac says it. Windows Foundation says no file is
// executable and no folder an application, keeps no quarantine properties
// and knows little of volumes; `resourceValues(forKeys:)` above answers
// those itself, and these read its answers. See Docs/mac-file-semantics.md, "What a file is",
// and FoundationCompat/FileFacts.swift.

extension URLResourceValues {
    // The names the file system answers with are the app's own: `3" bracket`
    // is kept on the disk written otherwise (FoundationCompat/NamePaths.swift).

    /// The item's name, as the disk spells it.
    var name: String? { _wsuName }

    /// The item's name as it is shown.
    var localizedName: String? { _wsuLocalizedName }

    /// The folder the item is in.
    var parentDirectory: URL? { _wsuParentDirectory }

    /// Whether the user may execute the file, or search the directory.
    var isExecutable: Bool? { _wsuIsExecutable }

    /// Whether the item is an application.
    var isApplication: Bool? { _wsuIsApplication }

    /// What marks the item as received from elsewhere.
    var quarantineProperties: [String: Any]? {
        get { _wsuQuarantineProperties }
        set { _wsuQuarantineProperties = newValue }
    }

    /// The volume the item is on: its place, its name, its identity.
    var volume: URL? { _wsuVolume }
    var volumeName: String? { _wsuVolumeName }
    var volumeLocalizedName: String? { _wsuVolumeLocalizedName }
    var volumeUUIDString: String? { _wsuVolumeUUIDString }
    /// Whether the volume is on this computer and not in the network.
    var volumeIsLocal: Bool? { _wsuVolumeIsLocal }

    /// Whether the item is in iCloud.
    var isUbiquitousItem: Bool? { _wsuIsUbiquitousItem }

    /// Every value, by key.
    var allValues: [URLResourceKey: Any] { _wsuAllValues }
}

extension FileManager {
    /// The name to show for an item; an application's is without `.app`.
    func displayName(atPath path: String) -> String { _wsuDisplayName(atPath: path) }
}

// Replacing an item safely, as Mac code saves a document. Windows Foundation
// declares it and traps. See Docs/mac-file-semantics.md, "Replacing an item",
// and FoundationCompat/ItemReplacement.swift.

extension FileManager {
    /// Puts the new item in the original's place, keeping a backup if asked.
    func replaceItemAt(
        _ originalItemURL: URL, withItemAt newItemURL: URL, backupItemName: String? = nil,
        options: FileManager.ItemReplacementOptions = []
    ) throws -> URL? {
        try _wsuReplaceItemAt(originalItemURL, withItemAt: newItemURL, backupItemName: backupItemName, options: options)
    }
}

// AppKit's event-tracking and modal-panel run-loop modes are common modes on
// a Mac, and cannot be made so on Windows Foundation. Here running the loop
// in either runs the default mode, so that what was added for `.common` runs,
// and what is added for either is added for the default mode; `currentMode`
// says the mode that was asked for. Apple's `acceptInput(forMode:before:)`
// takes a mode, where Windows Foundation's takes its name. See
// Docs/mac-file-semantics.md, "Run-loop modes", and
// FoundationCompat/RunLoopModes.swift.

extension RunLoop {
    /// The mode the loop is running in, or nil when it is not running.
    var currentMode: RunLoop.Mode? { _wsuCurrentMode }

    /// Runs the loop once in a mode, waiting until the date at most. Its
    /// result may be ignored, as a Mac imports it from Objective-C.
    @available(*, noasync)
    @discardableResult
    func run(mode: RunLoop.Mode, before limitDate: Date) -> Bool { _wsuRun(mode: mode, before: limitDate) }

    /// Runs the loop once in a mode, accepting input until the date at most.
    @available(*, noasync)
    func acceptInput(forMode mode: RunLoop.Mode, before limitDate: Date) { _wsuAcceptInput(forMode: mode, before: limitDate) }

    /// Performs one pass in a mode and gives the date of the next timer.
    func limitDate(forMode mode: RunLoop.Mode) -> Date? { _wsuLimitDate(forMode: mode) }

    /// Adds a timer for a mode.
    func add(_ timer: Timer, forMode mode: RunLoop.Mode) { _wsuAdd(timer, forMode: mode) }

    /// Runs a block the next time the loop runs in one of the modes.
    func perform(inModes modes: [RunLoop.Mode], block: @escaping @Sendable () -> Void) {
        _wsuPerform(inModes: modes, block: block)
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

// Blocks run on another thread or queue. A Mac imports these members from
// Objective-C, which makes them `@preconcurrency`; Windows Foundation declares
// the block plainly `@Sendable`, which warns where a Mac does not.
// FoundationCompat/SendableBlocks.swift.

extension NotificationCenter {
    /// Adds a block that runs for each matching notification.
    @preconcurrency
    func addObserver(
        forName name: NSNotification.Name?, object obj: Any?, queue: OperationQueue?,
        using block: @escaping @Sendable (Notification) -> Void
    ) -> any NSObjectProtocol {
        _wsuAddObserver(forName: name, object: obj, queue: queue, using: block)
    }
}

extension Thread {
    /// A thread that runs the block once started.
    @preconcurrency
    convenience init(block: @escaping @Sendable () -> Void) {
        self.init(_wsuBlock: block, ())
    }
}

// A value set in `UserDefaults` is saved moments later, as on a Mac, where
// apps do not call `synchronize()`; Windows Foundation saves only when it is
// called. And the app's stores are kept in the local application data folder
// the environment names, where Windows Foundation takes the account's
// whatever the environment says. Both are the work of the class of the store
// these two give, so the setters are not pinned, and an app's own subclass
// can override them. See FoundationCompat/UserDefaultsPersistence.swift.
extension UserDefaults {
    class var standard: UserDefaults { _wsuStandardDefaults }

    convenience init?(suiteName suitename: String?) {
        self.init(_wsuSuiteName: suitename)
    }

    func persistentDomain(forName domainName: String) -> [String: Any]? {
        _wsuPersistentDomain(forName: domainName)
    }

    func setPersistentDomain(_ domain: [String: Any], forName domainName: String) {
        _wsuSetPersistentDomain(domain, forName: domainName)
    }

    func removePersistentDomain(forName domainName: String) {
        _wsuRemovePersistentDomain(forName: domainName)
    }
}


// MARK: Numbers and characters

// A string a number formatter does not read to its end is no number, as on
// a Mac; Windows Foundation gives the number at its start. See
// FoundationCompat/NumberParsing.swift.
extension NumberFormatter {
    func number(from string: String) -> NSNumber? { _wsuNumber(from: string) }
}

// Unicode's control and format characters (Cc and Cf) and no others; Windows
// Foundation's set has thousands more in plane 14. See
// FoundationCompat/CharacterCategories.swift.
extension CharacterSet {
    static var controlCharacters: CharacterSet { _wsuControlCharacters }
}

extension NSCharacterSet {
    class var controlCharacters: CharacterSet { _wsuControlCharacters }
}

// The operations between two sets, right for characters of every plane;
// Windows Foundation's lose and add members beyond the basic plane. See
// FoundationCompat/CharacterSetAlgebra.swift.
extension CharacterSet {
    func union(_ other: CharacterSet) -> CharacterSet { _wsuUnion(other) }
    func intersection(_ other: CharacterSet) -> CharacterSet { _wsuIntersection(other) }
    func subtracting(_ other: CharacterSet) -> CharacterSet { _wsuSubtracting(other) }
    func symmetricDifference(_ other: CharacterSet) -> CharacterSet { _wsuSymmetricDifference(other) }
    mutating func formUnion(_ other: CharacterSet) { self = _wsuUnion(other) }
    mutating func formIntersection(_ other: CharacterSet) { self = _wsuIntersection(other) }
    mutating func subtract(_ other: CharacterSet) { self = _wsuSubtracting(other) }
    mutating func formSymmetricDifference(_ other: CharacterSet) { self = _wsuSymmetricDifference(other) }
    func isSubset(of other: CharacterSet) -> Bool { _wsuIsSubset(of: other) }
    func isSuperset(of other: CharacterSet) -> Bool { other._wsuIsSubset(of: self) }
    func isDisjoint(with other: CharacterSet) -> Bool { _wsuIsDisjoint(with: other) }
    func isStrictSubset(of other: CharacterSet) -> Bool { _wsuIsStrictSubset(of: other) }
    func isStrictSuperset(of other: CharacterSet) -> Bool { other._wsuIsStrictSubset(of: self) }
}


// MARK: XML

// Apple's `XMLParser.parse()` stops at the first fatal error and returns
// false; Windows Foundation's goes on and returns true. See
// Docs/mac-file-semantics.md, "XML", and FoundationCompat/XMLParsing.swift.

extension XMLParser {
    /// Parses the document; false after a fatal error, which ends what the
    /// delegate hears. Its result may be ignored, as a Mac imports it from
    /// Objective-C.
    @discardableResult
    func parse() -> Bool { _wsuParse() }
}


// MARK: Data detectors

// Windows Foundation declares the types of what a data detector finds, all
// deprecated, since it has no detector. FoundationCompat has one
// (FoundationCompat/DataDetector.swift).

extension NSTextCheckingResult.CheckingType {
    static var orthography: Self { Self(rawValue: 1 << 0) }
    static var spelling: Self { Self(rawValue: 1 << 1) }
    static var grammar: Self { Self(rawValue: 1 << 2) }
    static var date: Self { Self(rawValue: 1 << 3) }
    static var address: Self { Self(rawValue: 1 << 4) }
    static var link: Self { Self(rawValue: 1 << 5) }
    static var quote: Self { Self(rawValue: 1 << 6) }
    static var dash: Self { Self(rawValue: 1 << 7) }
    static var replacement: Self { Self(rawValue: 1 << 8) }
    static var correction: Self { Self(rawValue: 1 << 9) }
    static var phoneNumber: Self { Self(rawValue: 1 << 11) }
    static var transitInformation: Self { Self(rawValue: 1 << 12) }
}

extension NSTextCheckingResult {
    /// The same result, its ranges moved by `offset`.
    func adjustingRanges(offset: Int) -> NSTextCheckingResult { _wsuAdjustingRanges(offset: offset) }
}
