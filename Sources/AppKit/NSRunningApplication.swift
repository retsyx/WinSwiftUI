import ShimSupport
import WSUPlatform

/// One running instance of an application, which need not be this one.
///
/// What is known about the current process without asking the system is
/// answered here. Finding and controlling other applications needs the
/// platform layer.
open class NSRunningApplication: NSObject, @unchecked Sendable {
    private let _processIdentifier: pid_t
    private let _isCurrent: Bool
    /// What is known of an application this one started or opened something
    /// with (NSWorkspaceApplications.swift): its bundle, and the program
    /// the bundle stands for.
    private let _bundleURL: URL?
    private let _application: PlatformApplication?

    private init(_current: Void) {
        _processIdentifier = pid_t(ProcessInfo.processInfo.processIdentifier)
        _isCurrent = true
        _bundleURL = nil
        _application = nil
        super.init()
    }

    /// An application that was asked to open something. The system does not
    /// always say which process took the request (a running instance may
    /// have); the identifier is then -1, as Apple's is for an application
    /// without a process.
    init(_application application: PlatformApplication, bundleURL: URL?, processIdentifier: Int32?) {
        _processIdentifier = processIdentifier.map { pid_t($0) } ?? -1
        _isCurrent = false
        _bundleURL = bundleURL
        _application = application
        super.init()
    }

    /// An application the system opened something with and did not name.
    init(_unknown: Void) {
        _processIdentifier = -1
        _isCurrent = false
        _bundleURL = nil
        _application = nil
        super.init()
    }

    private static let _current = NSRunningApplication(_current: ())

    /// The application this code is running in.
    open class var current: NSRunningApplication { _current }

    /// The running applications whose bundle has an identifier.
    open class func runningApplications(withBundleIdentifier bundleIdentifier: String) -> [NSRunningApplication] {
        unimplemented()
    }

    /// The running application with a process identifier, if there is one.
    public convenience init?(processIdentifier pid: pid_t) { unimplemented() }

    open var processIdentifier: pid_t { _processIdentifier }

    open var bundleIdentifier: String? {
        _isCurrent ? Bundle.main.bundleIdentifier : _application?.identifier
    }

    /// Where the application's bundle is.
    open var bundleURL: URL? {
        _isCurrent ? Bundle.main.bundleURL : _bundleURL
    }

    open var executableURL: URL? {
        _isCurrent ? Bundle.main.executableURL : _application?.executablePath.map { URL(fileURLWithPath: $0) }
    }

    open var localizedName: String? {
        guard !_isCurrent else { unimplemented() }
        return _application?.name
    }

    open var icon: NSImage? { unimplemented() }
    open var launchDate: Date? { unimplemented() }

    /// Whether the application is the one receiving key events.
    open var isActive: Bool { unimplemented() }
    open var isHidden: Bool { unimplemented() }
    open var isFinishedLaunching: Bool { unimplemented() }
    open var isTerminated: Bool { unimplemented() }
    open var activationPolicy: NSApplication.ActivationPolicy { unimplemented() }

    /// Brings the application to the front. Returns whether it could.
    @discardableResult
    open func activate(options: NSApplication.ActivationOptions = []) -> Bool { unimplemented() }

    @discardableResult
    open func hide() -> Bool { unimplemented() }

    @discardableResult
    open func unhide() -> Bool { unimplemented() }

    /// Asks the application to quit. Returns whether the request was sent.
    @discardableResult
    open func terminate() -> Bool { unimplemented() }

    /// Ends the application without asking. Returns whether the request was sent.
    @discardableResult
    open func forceTerminate() -> Bool { unimplemented() }
}
