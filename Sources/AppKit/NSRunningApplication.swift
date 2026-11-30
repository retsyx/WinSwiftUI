import ShimSupport

/// One running instance of an application, which need not be this one.
///
/// What is known about the current process without asking the system is
/// answered here. Finding and controlling other applications needs the
/// platform layer.
open class NSRunningApplication: NSObject {
    private let _processIdentifier: pid_t
    private let _isCurrent: Bool

    private init(_current: Void) {
        _processIdentifier = pid_t(ProcessInfo.processInfo.processIdentifier)
        _isCurrent = true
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
        guard _isCurrent else { unimplemented() }
        return Bundle.main.bundleIdentifier
    }

    /// Where the application's bundle is.
    open var bundleURL: URL? {
        guard _isCurrent else { unimplemented() }
        return Bundle.main.bundleURL
    }

    open var executableURL: URL? {
        guard _isCurrent else { unimplemented() }
        return Bundle.main.executableURL
    }

    open var localizedName: String? { unimplemented() }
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
