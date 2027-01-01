import ShimSupport
import WSUPlatform

/// One running instance of an application, which need not be this one.
///
/// Windows does not tell an application from another program, so any program
/// that runs in the user's session is one. See Docs/applications.md,
/// "Running applications".
open class NSRunningApplication: NSObject, @unchecked Sendable {
    private let _processIdentifier: pid_t
    private let _isCurrent: Bool
    /// What is known of an application this one started or opened something
    /// with (NSWorkspaceApplications.swift): its bundle, and the program
    /// the bundle stands for.
    private let _bundleURL: URL?
    private let _application: PlatformApplication?
    /// The program that ran as the process when it was looked up.
    private let _program: PlatformProgram?

    private init(_current: Void) {
        _processIdentifier = pid_t(ProcessInfo.processInfo.processIdentifier)
        _isCurrent = true
        _bundleURL = nil
        _application = nil
        _program = nil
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
        _program = processIdentifier.flatMap { identifier in _onMain { Platform.current.program(withProcessIdentifier: identifier) } }
        super.init()
    }

    /// An application the system opened something with and did not name.
    init(_unknown: Void) {
        _processIdentifier = -1
        _isCurrent = false
        _bundleURL = nil
        _application = nil
        _program = nil
        super.init()
    }

    /// This application, started again.
    init(_anotherInstance processIdentifier: Int32?) {
        _processIdentifier = processIdentifier.map { pid_t($0) } ?? -1
        _isCurrent = false
        _bundleURL = Bundle.main.bundleURL
        _application = nil
        _program = processIdentifier.flatMap { identifier in _onMain { Platform.current.program(withProcessIdentifier: identifier) } }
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
    public init?(processIdentifier pid: pid_t) {
        guard let program = _onMain({ Platform.current.program(withProcessIdentifier: Int32(pid)) }) else { return nil }
        _processIdentifier = pid
        _isCurrent = Int32(pid) == ProcessInfo.processInfo.processIdentifier
        // A program's bundle is the folder it is in, as `Bundle.main` is for
        // this one.
        _bundleURL = URL(fileURLWithPath: program.executablePath).deletingLastPathComponent()
        _application = nil
        _program = program
        super.init()
    }

    open var processIdentifier: pid_t { _processIdentifier }

    /// Two objects for one process are the same application.
    open override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? NSRunningApplication else { return false }
        return other === self || _processIdentifier != -1 && other._processIdentifier == _processIdentifier
    }

    open override var hash: Int { _processIdentifier.hashValue }

    open var bundleIdentifier: String? {
        _isCurrent || _isThisProgram ? Bundle.main.bundleIdentifier : _application?.identifier
    }

    /// Whether it is an instance of the program this code is in.
    private var _isThisProgram: Bool {
        guard let program = _program, let own = Bundle.main.executableURL else { return false }
        return _wsuFileSystemPath(own.path).lowercased() == URL(fileURLWithPath: program.executablePath).path.lowercased()
    }

    /// Where the application's bundle is.
    open var bundleURL: URL? {
        _isCurrent ? Bundle.main.bundleURL : _bundleURL
    }

    open var executableURL: URL? {
        if _isCurrent { return Bundle.main.executableURL }
        return (_application?.executablePath ?? _program?.executablePath).map { URL(fileURLWithPath: $0) }
    }

    open var localizedName: String? {
        if let _application { return _application.name }
        if let _program { return _program.name }
        guard !_isCurrent else { unimplemented() }
        return nil
    }

    open var icon: NSImage? { unimplemented() }

    /// When the application was started, if it is known which process it is.
    open var launchDate: Date? {
        if _isCurrent { return _onMain { Platform.current.program(withProcessIdentifier: Int32(_processIdentifier)) }?.launchDate }
        return _program?.launchDate
    }

    /// Whether the application is the one receiving key events.
    open var isActive: Bool {
        _onMain {
            if _isCurrent { return NSApplication.shared.isActive }
            return _processIdentifier != -1 && Platform.current.isProgramActive(Int32(_processIdentifier))
        }
    }

    open var isHidden: Bool { unimplemented() }

    open var isFinishedLaunching: Bool {
        guard _isCurrent else { unimplemented("NSRunningApplication.isFinishedLaunching of another application") }
        return _onMain { NSApplication.shared._launchStage == .finished }
    }

    /// Whether the process has ended.
    open var isTerminated: Bool {
        if _isCurrent { return false }
        guard _processIdentifier != -1 else {
            unimplemented("NSRunningApplication.isTerminated of an application whose process the system did not name")
        }
        // Its identifier can be another process's since.
        guard let _program else { return true }
        return _onMain { Platform.current.program(withProcessIdentifier: Int32(_processIdentifier)) }?.launchDate != _program.launchDate
    }

    open var activationPolicy: NSApplication.ActivationPolicy { unimplemented() }

    /// Brings the application to the front, by its front window. Returns
    /// whether it could: Windows lets only the program the user is working
    /// with put another in front.
    @discardableResult
    open func activate(options: NSApplication.ActivationOptions = []) -> Bool {
        _onMain {
            guard !_isCurrent else {
                NSApplication.shared.activate(ignoringOtherApps: options.contains(.activateIgnoringOtherApps))
                return NSApplication.shared.isActive
            }
            return _processIdentifier != -1 && Platform.current.activateProgram(Int32(_processIdentifier))
        }
    }

    /// Brings the application to the front in the place of another, which
    /// has yielded to it (`NSApplication.yieldActivation(to:)`).
    @discardableResult
    open func activate(from application: NSRunningApplication, options: NSApplication.ActivationOptions = []) -> Bool {
        activate(options: options)
    }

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
