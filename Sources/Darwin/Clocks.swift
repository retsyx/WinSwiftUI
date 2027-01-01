import CRT
import WinSDK

// The system's clocks: `clock_gettime`, `clock_gettime_nsec_np`, and the Mach
// ones. Docs/darwin-descriptors.md, "Clocks".

/// Names a clock.
public struct clockid_t: RawRepresentable, Hashable, Sendable {
    public var rawValue: UInt32

    public init(_ rawValue: UInt32) { self.rawValue = rawValue }
    public init(rawValue: UInt32) { self.rawValue = rawValue }
}

/// The time since 1970, which jumps when the system's clock is set.
public let CLOCK_REALTIME = clockid_t(0)
/// Time since the machine started, asleep or not.
public let CLOCK_MONOTONIC = clockid_t(6)
/// Time since the machine started, asleep or not.
public let CLOCK_MONOTONIC_RAW = clockid_t(4)
public let CLOCK_MONOTONIC_RAW_APPROX = clockid_t(5)
/// Time since the machine started that it was not asleep.
public let CLOCK_UPTIME_RAW = clockid_t(8)
public let CLOCK_UPTIME_RAW_APPROX = clockid_t(9)
/// The processor time the process has used.
public let CLOCK_PROCESS_CPUTIME_ID = clockid_t(12)
/// The processor time the calling thread has used.
public let CLOCK_THREAD_CPUTIME_ID = clockid_t(16)

/// A clock's time in nanoseconds, or 0 with `errno` set to `EINVAL` for a
/// clock there is not.
public func clock_gettime_nsec_np(_ clock_id: clockid_t) -> UInt64 {
    guard let ticks = SystemClock.ticks(of: clock_id) else {
        errno = EINVAL
        return 0
    }
    return ticks * 100
}

/// Reads a clock.
@discardableResult
public func clock_gettime(_ clock_id: clockid_t, _ tp: UnsafeMutablePointer<timespec>!) -> Int32 {
    guard let tp, let ticks = SystemClock.ticks(of: clock_id) else { return fail(EINVAL) }
    tp.pointee = timespec(tv_sec: Int(ticks / 10_000_000), tv_nsec: Int(ticks % 10_000_000) * 100)
    return 0
}

/// Windows' clocks, each as a count of 100 nanoseconds.
private enum SystemClock {
    private typealias InterruptTime = @convention(c) (UnsafeMutablePointer<UInt64>?) -> Void

    // The precise readings have no import library in the SDK's module map.
    private static func precise(_ name: String) -> InterruptTime {
        let library = "kernelbase.dll".withCString(encodedAs: UTF16.self) { GetModuleHandleW($0) }
        guard let address = GetProcAddress(library, name) else { fatalError("kernelbase.dll has no \(name)") }
        return unsafeBitCast(address, to: InterruptTime.self)
    }
    private static let sinceStart = precise("QueryInterruptTimePrecise")
    private static let awake = precise("QueryUnbiasedInterruptTimePrecise")

    static func ticks(of clock: clockid_t) -> UInt64? {
        var time: UInt64 = 0
        switch clock {
        case CLOCK_REALTIME:
            var now = FILETIME()
            GetSystemTimePreciseAsFileTime(&now)
            return ticks(now) - 116_444_736_000_000_000
        case CLOCK_MONOTONIC, CLOCK_MONOTONIC_RAW, CLOCK_MONOTONIC_RAW_APPROX: sinceStart(&time)
        case CLOCK_UPTIME_RAW, CLOCK_UPTIME_RAW_APPROX: awake(&time)
        case CLOCK_PROCESS_CPUTIME_ID, CLOCK_THREAD_CPUTIME_ID:
            var cycles: ULONG64 = 0
            if let megahertz = cycleMegahertz,
               clock == CLOCK_THREAD_CPUTIME_ID ? QueryThreadCycleTime(GetCurrentThread(), &cycles)
                   : QueryProcessCycleTime(GetCurrentProcess(), &cycles) {
                // Two parts: ten times the cycles of a long-lived process
                // on many processors could pass 64 bits.
                return cycles / megahertz * 10 + cycles % megahertz * 10 / megahertz
            }
            var created = FILETIME(), ended = FILETIME(), kernel = FILETIME(), user = FILETIME()
            let read = clock == CLOCK_THREAD_CPUTIME_ID
                ? GetThreadTimes(GetCurrentThread(), &created, &ended, &kernel, &user)
                : GetProcessTimes(GetCurrentProcess(), &created, &ended, &kernel, &user)
            guard read else { return nil }
            return ticks(kernel) + ticks(user)
        default: return nil
        }
        return time
    }

    /// What counts as a cycle of a thread's or a process's time, in
    /// millions a second: on x86-64 those of the time stamp counter, which
    /// runs at the processor's nominal speed whatever its present one. The
    /// processor times proper move in the scheduler's ticks, 64 a second,
    /// where macOS's clocks tell microseconds apart.
    private static let cycleMegahertz: UInt64? = {
        #if arch(x86_64)
        var speed: DWORD = 0, size = DWORD(MemoryLayout<DWORD>.size)
        let status = #"HARDWARE\DESCRIPTION\System\CentralProcessor\0"#.withCString(encodedAs: UTF16.self) { key in
            "~MHz".withCString(encodedAs: UTF16.self) { value in
                RegGetValueW(HKEY_LOCAL_MACHINE, key, value, DWORD(RRF_RT_REG_DWORD), nil, &speed, &size)
            }
        }
        return status == ERROR_SUCCESS && speed > 0 ? UInt64(speed) : nil
        #else
        return nil
        #endif
    }()

    private static func ticks(_ time: FILETIME) -> UInt64 {
        UInt64(time.dwHighDateTime) << 32 | UInt64(time.dwLowDateTime)
    }
}

// MARK: Mach

/// The result of a call to the Mach kernel.
public typealias kern_return_t = Int32
public let KERN_SUCCESS: kern_return_t = 0
public let KERN_INVALID_ARGUMENT: kern_return_t = 4

/// What a unit of `mach_absolute_time` is in nanoseconds: `numer / denom`.
public struct mach_timebase_info_data_t: Sendable {
    public var numer: UInt32
    public var denom: UInt32

    public init() {
        numer = 0
        denom = 0
    }

    public init(numer: UInt32, denom: UInt32) {
        self.numer = numer
        self.denom = denom
    }
}

/// Gives the unit of `mach_absolute_time`, which is a nanosecond here.
@discardableResult
public func mach_timebase_info(_ info: UnsafeMutablePointer<mach_timebase_info_data_t>!) -> kern_return_t {
    guard let info else { return KERN_INVALID_ARGUMENT }
    info.pointee = mach_timebase_info_data_t(numer: 1, denom: 1)
    return KERN_SUCCESS
}

/// Time since the machine started that it was not asleep.
public func mach_absolute_time() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

/// Time since the machine started, asleep or not.
public func mach_continuous_time() -> UInt64 { clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) }

/// Suspends the calling thread for at least a number of microseconds.
@discardableResult
public func usleep(_ microseconds: UInt32) -> Int32 {
    Sleep(DWORD((UInt64(microseconds) + 999) / 1000))
    return 0
}
