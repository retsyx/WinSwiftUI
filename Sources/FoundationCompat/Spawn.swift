import ShimSupport

// `posix_spawn` and `waitpid`, over `Process`: what a path stands for, the
// arguments and the environment are read as a launch of `Process` reads them.
// Here rather than in the Darwin shim, since the launcher is.

/// What a child does to its descriptors before it runs. There is no making
/// one: use `Process`, which sets a child's standard streams.
public typealias posix_spawn_file_actions_t = UnsafeMutableRawPointer
/// How a child is started. There is no making one.
public typealias posix_spawnattr_t = UnsafeMutableRawPointer

/// `waitpid` does not wait.
public let WNOHANG: Int32 = 0x0000_0001
/// `waitpid` tells of children that were stopped, too. None ever is.
public let WUNTRACED: Int32 = 0x0000_0002

/// Starts a program with this process's standard streams and its current
/// folder. Returns 0, or the error's number, and leaves `errno` alone.
///
/// The program is given its path as its first argument, whatever `argv`
/// begins with. An `envp` of nil is an empty environment. No descriptor of
/// this process reaches the child, as with `Process`.
@discardableResult
public func posix_spawn(
    _ pid: UnsafeMutablePointer<pid_t>!, _ path: UnsafePointer<CChar>!,
    _ file_actions: UnsafePointer<posix_spawn_file_actions_t?>!, _ attrp: UnsafePointer<posix_spawnattr_t?>!,
    _ argv: UnsafePointer<UnsafeMutablePointer<CChar>?>!, _ envp: UnsafePointer<UnsafeMutablePointer<CChar>?>!
) -> Int32 {
    guard file_actions == nil else { unimplemented("posix_spawn with file actions") }
    guard attrp == nil else { unimplemented("posix_spawn with attributes") }
    guard let path else { return WSUDarwin.EFAULT }
    guard path.pointee != 0 else { return WSUDarwin.ENOENT }
    func strings(_ list: UnsafePointer<UnsafeMutablePointer<CChar>?>?) -> [String] {
        var result: [String] = []
        while let next = list?[result.count] { result.append(String(cString: next)) }
        return result
    }
    let kept = WSUDarwin.errno
    defer { WSUDarwin.errno = kept }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: String(cString: path))
    process.arguments = Array(strings(argv).dropFirst())
    process.environment = Dictionary(
        strings(envp).compactMap { entry in entry.cut(at: "=").map { ($0.before, $0.after) } }, uniquingKeysWith: { first, _ in first })
    do {
        let identifier = try SpawnedChildren.shared.run(process)
        pid?.pointee = identifier
        return 0
    } catch let error as NSError {
        switch (error.domain, error.code) {
        case (NSPOSIXErrorDomain, let code): return Int32(code)
        case (NSCocoaErrorDomain, CocoaError.Code.fileNoSuchFile.rawValue): return WSUDarwin.ENOENT
        default: return WSUDarwin.EIO
        }
    }
}

/// Waits until a child that `posix_spawn` started has ended, any of them for
/// a `pid` of -1, and returns its identifier. `stat_loc` receives how it
/// ended: its exit code's low byte times 256, or the signal that ended it.
///
/// With `WNOHANG` it returns 0 when the child still runs. It fails with
/// `ECHILD` for a process that is no such child, one that was waited for
/// already, or one of `Process`, which waits for its own as on a Mac; and
/// with `ENOTSUP` for a process group, of which there are none.
@discardableResult
public func waitpid(_ pid: pid_t, _ stat_loc: UnsafeMutablePointer<Int32>!, _ options: Int32) -> pid_t {
    func fail(_ number: Int32) -> pid_t {
        WSUDarwin.errno = number
        return -1
    }
    guard options & ~(WNOHANG | WUNTRACED) == 0 else { return fail(WSUDarwin.EINVAL) }
    guard pid > 0 || pid == -1 else { return fail(WSUDarwin.ENOTSUP) }
    switch SpawnedChildren.shared.wait(for: pid == -1 ? nil : pid, blocking: options & WNOHANG == 0) {
    case .none: return fail(WSUDarwin.ECHILD)
    case .running: return 0
    case .ended(let identifier, let status):
        stat_loc?.pointee = status
        return identifier
    }
}

/// The children `posix_spawn` started and `waitpid` has not told of. Each is
/// kept as its `Process`, and so its identifier is given to no other process.
private final class SpawnedChildren: @unchecked Sendable {
    static let shared = SpawnedChildren()

    enum Answer {
        case none, running
        case ended(pid_t, status: Int32)
    }

    private final class Child {
        let process: Process
        let identifier: pid_t

        init(_ process: Process) {
            self.process = process
            identifier = process.processIdentifier
        }
    }

    private let condition = NSCondition()
    private var children: [Child] = []

    /// Starts a child, and returns its identifier.
    func run(_ process: Process) throws -> pid_t {
        process.terminationHandler = { [condition] _ in
            condition.lock()
            condition.broadcast()
            condition.unlock()
        }
        try process.run()
        let child = Child(process)
        condition.lock()
        children.append(child)
        // It may have ended already, while somebody waited for any child.
        condition.broadcast()
        condition.unlock()
        return child.identifier
    }

    func wait(for identifier: pid_t?, blocking: Bool) -> Answer {
        condition.lock()
        defer { condition.unlock() }
        while true {
            let asked = children.filter { identifier == nil || $0.identifier == identifier }
            guard !asked.isEmpty else { return .none }
            if let ended = asked.first(where: { !$0.process.isRunning }) {
                children.removeAll { $0 === ended }
                let code = ended.process.terminationStatus
                return .ended(ended.identifier, status: ended.process.terminationReason == .exit ? (code & 0xFF) << 8 : code & 0x7F)
            }
            guard blocking else { return .running }
            condition.wait()
        }
    }
}
