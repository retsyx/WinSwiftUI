import Foundation
import WinSDK

// Activities: work the process tells the system about, so that the system
// does not sleep, or turn the display off, while it runs.
//
// On Windows an activity that disables idle system sleep holds a power
// request that keeps the system awake (`PowerRequestSystemRequired`), and one
// that disables idle display sleep a request that keeps the display on
// (`PowerRequestDisplayRequired`), until it ends. The other options say what
// the system may not do to the process (terminate it suddenly or
// automatically), or how urgent its work is, and a Windows process is
// neither terminated nor throttled for them: they change nothing here.

extension ProcessInfo {
    /// Options for an activity.
    public struct ActivityOptions: OptionSet, Sendable {
        public let rawValue: UInt64
        public init(rawValue: UInt64) { self.rawValue = rawValue }

        /// A flag to require the screen to stay powered on.
        public static let idleDisplaySleepDisabled = ActivityOptions(rawValue: 1 << 40)
        /// A flag to prevent idle sleep.
        public static let idleSystemSleepDisabled = ActivityOptions(rawValue: 1 << 20)
        /// A flag to prevent sudden termination.
        public static let suddenTerminationDisabled = ActivityOptions(rawValue: 1 << 14)
        /// A flag to prevent automatic termination.
        public static let automaticTerminationDisabled = ActivityOptions(rawValue: 1 << 15)
        /// A flag to track the activity with an animation signpost interval.
        public static let animationTrackingEnabled = ActivityOptions(rawValue: 1 << 45)
        /// A flag to track the activity with a signpost interval.
        public static let trackingEnabled = ActivityOptions(rawValue: 1 << 46)
        /// A flag to indicate the app is performing a user-requested action:
        /// the system does not sleep on idle meanwhile.
        public static let userInitiated = ActivityOptions(rawValue: 0x00FF_FFFF | idleSystemSleepDisabled.rawValue)
        /// A flag to indicate the app is performing a user-requested action,
        /// but that the system can sleep on idle.
        public static let userInitiatedAllowingIdleSystemSleep =
            ActivityOptions(rawValue: userInitiated.rawValue & ~idleSystemSleepDisabled.rawValue)
        /// A flag to indicate the app has initiated some kind of work, but not
        /// as the direct result of user request.
        public static let background = ActivityOptions(rawValue: 0x0000_00FF)
        /// A flag to indicate the activity requires the highest amount of
        /// timer and I/O precision available.
        public static let latencyCritical = ActivityOptions(rawValue: 0xFF_0000_0000)
        /// A flag to indicate the app is responding to user interaction.
        public static let userInteractive = ActivityOptions(rawValue: userInitiated.rawValue | latencyCritical.rawValue)
    }

    /// Begins an activity with the given options. End it with `endActivity(_:)`
    /// and the object returned; an activity whose object is released ends too.
    public func beginActivity(options: ActivityOptions = [], reason: String) -> any NSObjectProtocol {
        _ProcessActivity(options: options, reason: reason)
    }

    /// Ends an activity that `beginActivity(options:reason:)` began. An
    /// activity that has ended already, and an object that is no activity,
    /// are left as they are.
    public func endActivity(_ activity: any NSObjectProtocol) {
        (activity as? _ProcessActivity)?.end()
    }

    /// Runs `block` as an activity with the given options, which ends when
    /// the block returns.
    public func performActivity(options: ActivityOptions = [], reason: String, using block: @escaping () -> Void) {
        let activity = beginActivity(options: options, reason: reason)
        block()
        endActivity(activity)
    }
}

/// An activity, and the power request it holds while it keeps the system or
/// the display awake.
internal final class _ProcessActivity: NSObject, @unchecked Sendable {
    let options: ProcessInfo.ActivityOptions
    let reason: String
    /// The power request, while the activity holds one.
    private(set) var request: HANDLE?
    /// The kinds of request set on it.
    private(set) var requestTypes: [POWER_REQUEST_TYPE] = []
    private let lock = NSLock()

    init(options: ProcessInfo.ActivityOptions, reason: String) {
        self.options = options
        self.reason = reason
        super.init()
        var types: [POWER_REQUEST_TYPE] = []
        if options.contains(.idleSystemSleepDisabled) { types.append(PowerRequestSystemRequired) }
        if options.contains(.idleDisplaySleepDisabled) { types.append(PowerRequestDisplayRequired) }
        guard !types.isEmpty else { return }
        // The reason is copied when the request is made.
        var context = REASON_CONTEXT()
        context.Version = ULONG(POWER_REQUEST_CONTEXT_VERSION)
        context.Flags = DWORD(POWER_REQUEST_CONTEXT_SIMPLE_STRING)
        let made: HANDLE? = reason.withCString(encodedAs: UTF16.self) { text in
            context.Reason.SimpleReasonString = UnsafeMutablePointer(mutating: text)
            return PowerCreateRequest(&context)
        }
        guard let made, made != INVALID_HANDLE_VALUE else { return }
        request = made
        for type in types where PowerSetRequest(made, type) { requestTypes.append(type) }
    }

    /// Takes back the power request, once.
    func end() {
        lock.lock()
        defer { lock.unlock() }
        guard let request else { return }
        for type in requestTypes { PowerClearRequest(request, type) }
        CloseHandle(request)
        self.request = nil
        requestTypes = []
    }

    deinit { end() }

    override var description: String { "<activity \(reason)>" }
}
