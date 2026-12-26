import FoundationCompat
import ShimSupport
import WSUPlatform
import WSUUniformTypeIdentifiers

// NSWorkspace and other applications: which one opens a document, opening a
// document with one, and their icons. Docs/applications.md.
//
// An application is the bundle that stands for a Windows program
// (Runtime/ApplicationBundles.swift). The platform says which programs open
// a kind of document, by filename extension or URL scheme, and starts them.

extension NSWorkspace {
    /// The options for opening URLs or starting an application.
    ///
    /// Windows starts a program through its shell, which decides most of what
    /// a Mac lets the caller choose. What each option means here:
    /// - `arguments` are passed to a program started by its path, before the
    ///   documents. A packaged app takes none.
    /// - `activates`, `addsToRecentItems`, `promptsUserIfNeeded` and
    ///   `allowsRunningApplicationSubstitution` are the shell's to decide: it
    ///   brings the program forward, keeps its own list of recent documents,
    ///   shows its own prompts, and hands a document to a running instance
    ///   when the program is made so.
    /// - `createsNewApplicationInstance` and `environment` are carried out for
    ///   this application itself, and for another have no counterpart yet: an
    ///   open that asks for one of them stops with its name.
    /// - `hides`, `hidesOthers`, `isForPrinting`, `architecture` and
    ///   `requiresUniversalLinks` have none for any application.
    /// Apple events do not exist here, so there is no `appleEvent`.
    open class OpenConfiguration: NSObject, NSCopying {
        public override init() { super.init() }

        /// Whether the system may ask the user for what the open needs.
        open var promptsUserIfNeeded = true
        /// Whether the documents are added to the recent documents.
        open var addsToRecentItems = true
        /// Whether the application comes to the front.
        open var activates = true
        /// Whether the application is hidden once started.
        open var hides = false
        /// Whether every other application is hidden.
        open var hidesOthers = false
        /// Whether the documents are printed instead of shown.
        open var isForPrinting = false
        /// Whether a new instance is started even when one is running.
        open var createsNewApplicationInstance = false
        /// Whether another running copy of the application may be used.
        open var allowsRunningApplicationSubstitution = true
        /// Command-line arguments for a new instance of the application.
        open var arguments: [String] = []
        /// Environment variables for a new instance of the application.
        open var environment: [String: String] = [:]
        /// The architecture to start the application for.
        open var architecture: cpu_type_t = CPU_TYPE_ANY
        /// Whether a URL must be a universal link of an installed application.
        open var requiresUniversalLinks = false

        open func copy(with zone: NSZone? = nil) -> Any {
            let copy = OpenConfiguration()
            copy.promptsUserIfNeeded = promptsUserIfNeeded
            copy.addsToRecentItems = addsToRecentItems
            copy.activates = activates
            copy.hides = hides
            copy.hidesOthers = hidesOthers
            copy.isForPrinting = isForPrinting
            copy.createsNewApplicationInstance = createsNewApplicationInstance
            copy.allowsRunningApplicationSubstitution = allowsRunningApplicationSubstitution
            copy.arguments = arguments
            copy.environment = environment
            copy.architecture = architecture
            copy.requiresUniversalLinks = requiresUniversalLinks
            return copy
        }

        /// Stops on an option nothing here carries out.
        fileprivate func _requireSupported(packaged: Bool, own: Bool = false) {
            if hides { unimplemented("NSWorkspace.OpenConfiguration.hides") }
            if hidesOthers { unimplemented("NSWorkspace.OpenConfiguration.hidesOthers") }
            if isForPrinting { unimplemented("NSWorkspace.OpenConfiguration.isForPrinting") }
            if !own, createsNewApplicationInstance { unimplemented("NSWorkspace.OpenConfiguration.createsNewApplicationInstance") }
            if !own, !environment.isEmpty { unimplemented("NSWorkspace.OpenConfiguration.environment") }
            if architecture != CPU_TYPE_ANY { unimplemented("NSWorkspace.OpenConfiguration.architecture") }
            if requiresUniversalLinks { unimplemented("NSWorkspace.OpenConfiguration.requiresUniversalLinks") }
            if packaged, !arguments.isEmpty { unimplemented("NSWorkspace.OpenConfiguration.arguments for a packaged app") }
        }
    }

    // MARK: Which application

    /// The kind the platform knows a URL's handlers by: a file's extension
    /// with its dot, or another URL's scheme. Nil for a file without an
    /// extension, which no application is registered for.
    private func _kind(of url: URL) -> String? {
        guard url.isFileURL else { return url.scheme?.lowercased() }
        let ext = url.pathExtension.lowercased()
        return ext.isEmpty ? nil : "." + ext
    }

    /// The bundles of the programs that open the kinds given, the default
    /// of the first kind that has one, and that one first.
    @MainActor
    private func _bundles(opening kinds: [String]) -> (default: URL?, all: [URL]) {
        var preferred: URL?, all: [URL] = []
        for kind in kinds {
            let choice = Platform.current.applications(opening: kind)
            for var application in choice.applications {
                // The system has just said the program opens this extension.
                if kind.hasPrefix("."), !application.extensions.contains(String(kind.dropFirst())) {
                    application.extensions.append(String(kind.dropFirst()))
                }
                guard let url = _ApplicationBundle.url(for: application) else { continue }
                if preferred == nil, application.identifier == choice.defaultApplication?.identifier { preferred = url }
                if !all.contains(url) { all.append(url) }
            }
        }
        if let preferred { all = [preferred] + all.filter { $0 != preferred } }
        return (preferred, all)
    }

    func _applications(toOpen url: URL) -> (default: URL?, all: [URL]) {
        guard let kind = _kind(of: url) else { return (nil, []) }
        return _onMain { _bundles(opening: [kind]) }
    }

    /// By the type's filename extensions, the preferred one first: Windows
    /// registers programs for extensions, not for types.
    func _applications(toOpen contentType: UTType) -> (default: URL?, all: [URL]) {
        let extensions = contentType.tags[.filenameExtension] ?? []
        return _onMain { _bundles(opening: extensions.map { "." + $0.lowercased() }) }
    }

    /// The application with a bundle identifier: one this process or an
    /// earlier one was told of, or one the platform finds by it.
    func _urlsForApplications(withBundleIdentifier identifier: String) -> [URL] {
        _onMain {
            if let application = Platform.current.application(withIdentifier: identifier),
               let url = _ApplicationBundle.url(for: application) {
                return [url]
            }
            return _ApplicationBundle.url(withIdentifier: identifier).map { [$0] } ?? []
        }
    }

    // MARK: Opening

    /// The path or address a program is given for a URL.
    private func _target(_ url: URL) -> String {
        url.isFileURL ? _wsuFileSystemURL(url).path : url.absoluteString
    }

    @MainActor
    func _open(_ urls: [URL], withApplicationAt applicationURL: URL, configuration: OpenConfiguration)
        -> Result<NSRunningApplication, any Error> {
        if _isThisApplication(applicationURL) { return _openWithThisApplication(urls, configuration: configuration) }
        guard let application = _ApplicationBundle.application(at: applicationURL) else {
            let exists = FileManager.default.fileExists(atPath: _target(applicationURL))
            return .failure(CocoaError(exists ? .executableNotLoadable : .fileReadNoSuchFile, userInfo: [NSURLErrorKey: applicationURL]))
        }
        for url in urls where url.isFileURL && !FileManager.default.fileExists(atPath: _target(url)) {
            return .failure(CocoaError(.fileReadNoSuchFile, userInfo: [NSURLErrorKey: url]))
        }
        configuration._requireSupported(packaged: application.isPackaged)
        guard let launch = Platform.current.open(urls.map(_target), with: application, arguments: configuration.arguments) else {
            return .failure(CocoaError(.executableLoad, userInfo: [NSURLErrorKey: applicationURL]))
        }
        return .success(NSRunningApplication(_application: application, bundleURL: applicationURL,
                                             processIdentifier: launch.processIdentifier))
    }

    /// Whether a URL is where this application is: its bundle, which on
    /// Windows is the folder of its executable, or the executable.
    private func _isThisApplication(_ url: URL) -> Bool {
        func key(_ url: URL) -> String { _target(url._wsuStandardizedFileURL).lowercased() }
        guard url.isFileURL else { return false }
        return [Bundle.main.bundleURL, Bundle.main.executableURL].contains { $0.map(key) == key(url) }
    }

    /// This application is asked to open something: the instance that runs
    /// does, as when the system asks it, or with nothing to open does what a
    /// click on its Dock icon does. With `createsNewApplicationInstance` the
    /// program is started again, and opens it as it launches.
    @MainActor
    private func _openWithThisApplication(_ urls: [URL], configuration: OpenConfiguration) -> Result<NSRunningApplication, any Error> {
        for url in urls where url.isFileURL && !FileManager.default.fileExists(atPath: _target(url)) {
            return .failure(CocoaError(.fileReadNoSuchFile, userInfo: [NSURLErrorKey: url]))
        }
        configuration._requireSupported(packaged: false, own: true)
        guard configuration.createsNewApplicationInstance else {
            Platform.current.post {
                if urls.isEmpty { NSApplication.shared._platformDidReopen() } else { NSApplication.shared._platformOpen(urls) }
            }
            return .success(.current)
        }
        // Files first: an argument that begins with a hyphen names a default,
        // and takes what comes after it for its value.
        guard let launch = Platform.current.startAnotherInstance(
            arguments: urls.map(_target) + configuration.arguments, environment: configuration.environment) else {
            return .failure(CocoaError(.executableLoad, userInfo: [NSURLErrorKey: Bundle.main.bundleURL]))
        }
        return .success(NSRunningApplication(_anotherInstance: launch.processIdentifier))
    }

    @MainActor
    func _open(_ url: URL, configuration: OpenConfiguration) -> Result<NSRunningApplication, any Error> {
        configuration._requireSupported(packaged: false)
        if !configuration.arguments.isEmpty { unimplemented("NSWorkspace.OpenConfiguration.arguments without an application") }
        if url.isFileURL, !FileManager.default.fileExists(atPath: _target(url)) {
            return .failure(CocoaError(.fileReadNoSuchFile, userInfo: [NSURLErrorKey: url]))
        }
        // The system opens it its own way, which may be with no program
        // that "Open with" lists.
        let preferred = _kind(of: url).flatMap { Platform.current.applications(opening: $0).defaultApplication }
        guard Platform.current.open(_wsuFileSystemURL(url)) else {
            return .failure(CocoaError(.fileReadUnknown, userInfo: [NSURLErrorKey: url]))
        }
        guard let preferred else { return .success(NSRunningApplication(_unknown: ())) }
        return .success(NSRunningApplication(_application: preferred, bundleURL: _ApplicationBundle.url(for: preferred),
                                             processIdentifier: nil))
    }

    /// Calls a handler on a concurrent queue, as Apple's does.
    func _complete(_ result: Result<NSRunningApplication, any Error>,
                   _ handler: ((NSRunningApplication?, (any Error)?) -> Void)?) {
        guard let handler else { return }
        let call = _UncheckedCall {
            switch result {
            case .success(let application): handler(application, nil)
            case .failure(let error): handler(nil, error)
            }
        }
        DispatchQueue.global().async { call.body() }
    }

    // MARK: Icons

    /// The icon of the program a bundle stands for.
    func _applicationIcon(forFile fullPath: String) -> NSImage? {
        let path = _wsuWin32Path(fullPath)
        guard (path as NSString).pathExtension.lowercased() == "app" else { return nil }
        return _onMain {
            guard let application = _ApplicationBundle.application(at: URL(fileURLWithPath: path, isDirectory: true)),
                  let icon = Platform.current.makeApplicationIcon(application, pointSize: 32) else { return nil }
            return NSImage(_platformImage: icon)
        }
    }

    /// A folder's icon for a type of directory, packages included: Windows
    /// shows a package as the folder it is. Otherwise the icon of files with
    /// the type's extension, or of a file of no known kind.
    func _icon(for contentType: UTType) -> NSImage {
        let isDirectory = contentType.conforms(to: .directory)
        let ext = isDirectory ? "" : contentType.preferredFilenameExtension.map { "." + $0.lowercased() } ?? ""
        guard let icon = _onMain({ _TypeIcons.icon(forExtension: ext, isDirectory: isDirectory) }) else {
            unimplemented("an icon for a type the platform has none for")
        }
        return NSImage(_platformImage: icon)
    }
}

/// The icons of kinds of file the platform has drawn: a list of documents
/// asks for the same few, row after row. Each image handed out is a new
/// `NSImage` over the platform's, so that sizing one leaves the others.
@MainActor
private enum _TypeIcons {
    private static var platform: ObjectIdentifier?
    private static var icons: [String: any PlatformImage] = [:]

    static func icon(forExtension ext: String, isDirectory: Bool) -> (any PlatformImage)? {
        let current = Platform.current
        if platform != ObjectIdentifier(current) {
            platform = ObjectIdentifier(current)
            icons = [:]
        }
        let key = isDirectory ? "/" : ext
        if let icon = icons[key] { return icon }
        let icon = current.makeFileIcon(forExtension: ext, isDirectory: isDirectory, pointSize: 32)
        icons[key] = icon
        return icon
    }
}

/// A call handed to another queue by code that knows it is made once.
private struct _UncheckedCall: @unchecked Sendable {
    let body: () -> Void
}

// MARK: Volumes

extension NSWorkspace {
    /// The platform saw disks arrive or go: observers of the workspace's own
    /// notification center hear of each.
    func _volumesDidChange(mounted: [URL], unmounted: [URL]) {
        for url in mounted {
            var info: [AnyHashable: Any] = [Self.volumeURLUserInfoKey: url, "NSDevicePath": url._wsuPath]
            info[Self.localizedVolumeNameUserInfoKey] = try? url._wsuResourceValues(forKeys: [.volumeNameKey])._wsuVolumeName
            notificationCenter.post(name: Self.didMountNotification, object: self, userInfo: info)
        }
        for url in unmounted {
            notificationCenter.post(name: Self.didUnmountNotification, object: self,
                                    userInfo: [Self.volumeURLUserInfoKey: url, "NSDevicePath": url._wsuPath])
        }
    }
}
