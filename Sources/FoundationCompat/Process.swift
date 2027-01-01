import ShimSupport
import WinSDK

// `Process`: Docs/process-and-sandbox.md, "A `Process` of the shim's own".
//
// This type has Foundation's API and takes the place of Foundation's
// `Process` in every app module. A type declared in a module that re-exports
// Foundation wins over Foundation's where it is called (`Process()`); where
// the name is written as a type, a file that also imports Foundation finds
// both, so the standard overlay names this one inside the app's module
// (`typealias Process`, in Overlay/Standard/FoundationPins.swift).
//
// It uses nothing of Foundation's `Process`. That one starts a child with
// handle inheritance on and no handle list, so the child gets every
// inheritable handle in the app; it cannot be told to pass one more handle
// (the marker of a `flock` lock), and it cannot create a child in an
// AppContainer or a job. All three are decided in the one call that creates
// the process, so wrapping could not add them. What is kept of Foundation is
// what an app hands in: `Pipe` and `FileHandle` for the standard streams.

/// A process the app starts.
open class Process: NSObject, @unchecked Sendable {
    /// Why a process ended.
    public enum TerminationReason: Int, Sendable {
        case exit = 1
        case uncaughtSignal = 2
    }

    /// Posted when a process that has no termination handler ends.
    public static let didTerminateNotification = NSNotification.Name("NSTaskDidTerminateNotification")

    private let state = NSCondition()
    private var launched = false
    private var finished = false
    private var process: HANDLE?
    private var identifier: DWORD = 0
    private var exitCode: DWORD = 0
    /// The sandbox of a launch through `sandbox-exec`, while it runs.
    internal private(set) var session: Sandbox.Session?
    /// The job an unsandboxed child was born in, with everything it starts:
    /// what `terminate()` ends (see there). It limits nothing, and nothing
    /// ends when this handle closes.
    private var group: HANDLE?

    public override init() {
        super.init()
    }

    deinit {
        if let process { CloseHandle(process) }
        if let group { CloseHandle(group) }
    }

    // MARK: What to run

    open var executableURL: URL?
    open var arguments: [String]?
    /// The child's environment, or nil for this process's own.
    open var environment: [String: String]?
    open var currentDirectoryURL: URL?
    /// A `Pipe` or a `FileHandle`, or nil for this process's own stream.
    open var standardInput: Any?
    open var standardOutput: Any?
    open var standardError: Any?
    open var qualityOfService: QualityOfService = .default
    /// Called, on a thread of its own, when the process has ended.
    open var terminationHandler: (@Sendable (Process) -> Void)?

    /// Whether the process, and whatever it starts, is ended when this app
    /// ends, however the app ends: quits, crashes or is killed. Not
    /// Foundation API.
    ///
    /// A Mac app that needs this arranges it for itself, with a process
    /// that watches a pipe only the app holds open and kills the child when
    /// the pipe closes; Windows does it with a job that ends its processes
    /// when its last handle closes, which the app holds. Set before `run()`.
    /// A launch for which the job cannot be made fails. A sandboxed child
    /// ends with the app in any case.
    open var _wsuEndsWithApp = false

    /// Starts a process and returns it.
    open class func run(
        _ url: URL, arguments: [String], terminationHandler: (@Sendable (Process) -> Void)? = nil
    ) throws -> Process {
        let process = Process()
        process.executableURL = url
        process.arguments = arguments
        process.terminationHandler = terminationHandler
        try process.run()
        return process
    }

    // MARK: Running

    /// Starts the process.
    ///
    /// Throws if there is nothing to run at the path, and, for a launch
    /// through `/usr/bin/sandbox-exec`, if the sandbox its profile asks for
    /// cannot be made in full. Such a launch never runs unsandboxed. A
    /// profile that is refused for what it says does not throw: the launch
    /// ends as a Mac's `sandbox-exec` that could not apply its sandbox
    /// (`startSandboxThatCannotBeApplied`).
    open func run() throws {
        state.lock()
        guard !launched else {
            state.unlock()
            throw LaunchFailure(code: WSUDarwin.EINVAL, message: "The process was already launched").asNSError
        }
        launched = true
        state.unlock()
        do {
            try start()
        } catch {
            state.lock()
            launched = false
            state.unlock()
            if let failure = error as? LaunchFailure { throw failure.asNSError }
            if let refusal = error as? SandboxProfileError {
                throw LaunchFailure(code: WSUDarwin.EPERM, message: refusal.message + ". Nothing was started.").asNSError
            }
            throw error
        }
    }

    private func start() throws {
        guard let executableURL else { throw LaunchFailure(code: WSUDarwin.ENOENT, message: "No executable was set") }
        let parent = ProcessInfo.processInfo.environment
        let system = ProcessLaunch.systemDirectory(parent)
        // Arguments, environment and paths mean what they would as C
        // strings: each ends at its first zero. See `ProcessLaunch.cString`.
        var written = ProcessLaunch.cString(executableURL.path)
        var arguments = (self.arguments ?? []).map(ProcessLaunch.cString)
        let explicitEnvironment = self.environment.map(ProcessLaunch.cStrings)

        // Step 1: `sandbox-exec` is not a program but the switch into
        // sandbox mode. The command is among its arguments.
        var policy: SandboxPolicy?
        if ProcessLaunch.builtInVirtualExecutables(systemDirectory: system)[written] == .sandbox {
            let invocation = try SandboxProfile.invocation(arguments: arguments) {
                try String(contentsOfFile: _wsuWindowsPath($0), encoding: .utf8)
            }
            do {
                policy = try SandboxProfile.policy(profile: invocation.profile, parameters: invocation.parameters)
            } catch let refusal as SandboxProfileError {
                try startSandboxThatCannotBeApplied(refusal)
                return
            }
            written = invocation.command
            arguments = invocation.arguments
        }

        // Step 4 comes before step 2 here only because a script's
        // `#!/usr/bin/env name` is looked up in the child's `PATH`.
        var environment = ProcessLaunch.childEnvironment(
            explicit: explicitEnvironment, parent: parent, systemDirectory: system, sandboxed: policy != nil)
        let configured = parent.first { $0.key.caseInsensitiveCompare(ProcessLaunch.configurationVariable) == .orderedSame }?.value
        let context = ProcessLaunch.Context(
            systemDirectory: system,
            configured: policy == nil ? ProcessLaunch.configuredVirtualExecutables(configured) : [:],
            searchDirectories: ProcessLaunch.searchDirectories(childEnvironment: environment, parent: parent))

        // Steps 1 and 2.
        let resolution = try ProcessLaunch.resolve(written, context: context)
        var program = resolution.program
        if let policy {
            guard !resolution.isSandbox else {
                throw LaunchFailure(code: WSUDarwin.EPERM, message: "sandbox-exec cannot run sandbox-exec. Nothing was started.")
            }
            // A script is two programs, the interpreter and the script it
            // reads. Inside a sandbox only what the profile names may start.
            guard resolution.leadingArguments.isEmpty else {
                throw LaunchFailure(
                    code: WSUDarwin.EPERM,
                    message: "\(written) is a script, and scripts are not started in a sandbox: name its interpreter as the command. Nothing was started.",
                    path: written)
            }
            // Compared scalar by scalar, as the file system compares names:
            // another spelling of a program's name is another file's.
            let isAllowed: (String) -> Bool = { path in policy.executables.contains { $0.isSamePath(as: path) } }
            guard SandboxProfile.windowsLocation(written).map(isAllowed) == true || isAllowed(resolution.program) else {
                throw LaunchFailure(
                    code: WSUDarwin.EPERM,
                    message: "The sandbox profile does not allow starting \(written) (process-exec). Nothing was started.", path: written)
            }

            // A virtual environment's `python.exe` is CPython's redirector:
            // it would start the real interpreter as a second process, which
            // the sandbox forbids. The real interpreter is started in its
            // place and told which environment it is for. It must be a file
            // the profile lets the child read; where the profile does not
            // name it under process-exec itself, it runs on the strength of
            // the environment's own `python.exe` being named there.
            //
            // The file checked is the file started: the interpreter's path
            // as the system resolves it, with `..`, links and junctions
            // followed, against the profile's locations resolved the same
            // way. A `home` that only reads as if it were inside a readable
            // location is refused.
            if let environmentOfProgram = ProcessLaunch.virtualEnvironment(ofProgram: resolution.program) {
                let named = environmentOfProgram.interpreter
                guard let interpreter = ProcessLaunch.finalPath(named),
                      ProcessLaunch.policy(policy, letsRead: interpreter, resolving: ProcessLaunch.finalPath)
                else {
                    throw LaunchFailure(
                        code: WSUDarwin.EPERM,
                        message: "\(written) belongs to a Python virtual environment whose interpreter is \(named) (the home in its pyvenv.cfg)\(ProcessLaunch.finalPath(named).map { $0.lowercased() == named.lowercased() ? "" : ", which is \($0)" } ?? ""). The sandbox profile does not let the child read that file, and the environment's own python.exe would have to start it as a second process, which the sandbox forbids. Nothing was started.",
                        path: named)
                }
                var changed = environment ?? parent.filter { $0.key.caseInsensitiveCompare(ProcessLaunch.configurationVariable) != .orderedSame }
                for name in changed.keys where name.caseInsensitiveCompare("__PYVENV_LAUNCHER__") == .orderedSame {
                    changed.removeValue(forKey: name)
                }
                // With backslashes: given `C:/...`, Python starts outside the environment.
                changed["__PYVENV_LAUNCHER__"] = resolution.program
                environment = changed
                program = interpreter
            }
        }

        // A Python a test environment's `WSU_VIRTUAL_EXECUTABLES` gave for a
        // Mac path (`/usr/bin/python3`) is to be a Mac's python3: it gets a
        // site folder of the shim's own first in `PYTHONPATH` (MacPython.swift).
        // `WSU_VIRTUAL_EXECUTABLES` never applies in a sandbox.
        if resolution.isMacPython, policy == nil {
            let site = try MacPython.siteFolder(in: MacPython.baseFolder())
            environment = MacPython.environment(environment ?? parent, siteFolder: site, temporaryFolder: _wsuMacTemporaryFolder())
        }
        // A shell it gave gets a `kill` that ends nothing of another program's (MacShell.swift).
        if resolution.isMacShell, policy == nil { environment = MacShell.environment(environment ?? parent) }

        // Step 3, and paths in a Mac app's form (`/C:/...`), which the child,
        // a Windows program, is given without their first slash.
        let replaced = ProcessLaunch.replacingFIFOs(in: arguments)
        let directory = currentDirectoryURL.map { _wsuWindowsPath(ProcessLaunch.cString($0.path)).backslashed }
        var given = ProcessLaunch.windowsArguments(resolution.leadingArguments + replaced.arguments)
        // A script that such a shell is given as a file is read the same way (MacShell.swift).
        if resolution.isMacShell, policy == nil {
            let base = URL(fileURLWithPath: directory ?? FileManager.default.currentDirectoryPath, isDirectory: true)
            given = MacShell.arguments(given) { name in
                (try? Data(contentsOf: URL(fileURLWithPath: name, relativeTo: base))).map { String(decoding: $0, as: UTF8.self) }
            }
        }
        let commandLine = ProcessLaunch.commandLine(program: program, arguments: given)
        // A Mac takes about a megabyte of arguments; Windows takes a command
        // line of 32,767 UTF-16 units with its ending zero, and no more, and
        // refuses a longer one with "the file name is too long". Said here
        // in words that name the cause, as a Mac's "argument list too long".
        guard commandLine.utf16.count < ProcessLaunch.commandLineLimit else {
            throw LaunchFailure(
                code: WSUDarwin.E2BIG,
                message: "\(written) could not be started: with its arguments its command line is \(commandLine.utf16.count) characters, and Windows takes fewer than \(ProcessLaunch.commandLineLimit). Nothing was started.",
                path: written)
        }

        // Step 5.
        let session = try policy.map { try Sandbox.Session(policy: $0) }
        try session?.prepare(fifos: replaced.fifos)
        if let session {
            // The channel on which the child asks the launcher for what it
            // cannot do for itself (SandboxBroker.swift) is this launch's
            // own: its handles' values mean nothing in another process, so a
            // value the app's environment carries is never passed on.
            let isChannel: (String) -> Bool = { $0.caseInsensitiveCompare(SandboxBroker.environmentName) == .orderedSame }
            let channel = session.broker?.environmentValue
            if channel != nil || (environment ?? parent).keys.contains(where: isChannel) {
                var changed = environment ?? parent.filter { $0.key.caseInsensitiveCompare(ProcessLaunch.configurationVariable) != .orderedSame }
                for name in changed.keys where isChannel(name) { changed.removeValue(forKey: name) }
                if let channel { changed[SandboxBroker.environmentName] = channel }
                environment = changed
            }
        }

        var sources: [HANDLE?] = []
        var descriptors: [Int32] = []
        for (value, standard) in [(standardInput, STD_INPUT_HANDLE), (standardOutput, STD_OUTPUT_HANDLE), (standardError, STD_ERROR_HANDLE)] {
            if let pipe = value as? Pipe {
                let end = standard == STD_INPUT_HANDLE ? pipe.fileHandleForReading : pipe.fileHandleForWriting
                sources.append(end._handle)
            } else if let file = value as? FileHandle {
                if file === FileHandle.nullDevice || String(describing: type(of: file)).contains("NullDevice") {
                    sources.append(nil)
                } else {
                    sources.append(file._handle)
                    // A `flock` lock held through this stream must reach the child.
                    descriptors.append(_wsuFileDescriptor(of: file))
                }
            } else if value == nil {
                sources.append(GetStdHandle(standard))
            } else {
                session?.end()
                throw LaunchFailure(code: WSUDarwin.EINVAL, message: "A standard stream must be a Pipe or a FileHandle")
            }
        }

        // An unsandboxed child gets a job of its own to be born in (a
        // sandboxed one has its session's). Without one, which only a
        // failure to make it leaves, the child is started as before, unless
        // it was to end with the app, which only the job sees to.
        let group = session == nil ? Process.makeGroup(endingWithApp: _wsuEndsWithApp) : nil
        if session == nil, _wsuEndsWithApp, group == nil {
            throw LaunchFailure(
                code: WSUDarwin.EPERM,
                message: "\(written) could not be started so as to end with this app: no job could be made for it (Windows error \(GetLastError())). Nothing was started.",
                path: written)
        }
        let created: PROCESS_INFORMATION
        do {
            created = try _wsuWithLockHandles(heldThrough: descriptors) { markers in
                try Process.create(
                    program: program, commandLine: commandLine, environment: environment, directory: directory,
                    sources: sources, markers: markers, session: session, group: group, written: written)
            }
        } catch {
            session?.end()
            if let group { CloseHandle(group) }
            throw error
        }
        // The child has its ends of the channel to the launcher.
        session?.broker?.childHasItsEnds()

        // The child has its ends of the pipes now. This process's copies of
        // them go, as on a Mac, so that reading a pipe ends when the child does.
        if let pipe = standardInput as? Pipe { try? pipe.fileHandleForReading.close() }
        if let pipe = standardOutput as? Pipe { try? pipe.fileHandleForWriting.close() }
        if let pipe = standardError as? Pipe { try? pipe.fileHandleForWriting.close() }

        watch(created, session: session, group: group)
    }

    /// Takes a process that was created as this object's, and tells whoever
    /// waits when it has ended.
    private func watch(_ created: PROCESS_INFORMATION, session: Sandbox.Session?, group: HANDLE?) {
        state.lock()
        process = created.hProcess
        identifier = created.dwProcessId
        self.session = session
        self.group = group
        state.unlock()

        let address = UInt(bitPattern: created.hProcess)
        let watcher = Thread { [self] in
            let handle = HANDLE(bitPattern: address)
            WaitForSingleObject(handle, INFINITE)
            var code: DWORD = 0
            GetExitCodeProcess(handle, &code)
            // The launch is over: what was granted for it is taken away
            // before anyone is told, so that whoever waits finds the access
            // control lists as they were.
            session?.end()
            state.lock()
            exitCode = code
            finished = true
            state.broadcast()
            state.unlock()
            if let terminationHandler {
                terminationHandler(self)
            } else {
                NotificationCenter.default.post(name: Process.didTerminateNotification, object: self)
            }
        }
        watcher.name = "WSU process \(created.dwProcessId)"
        watcher.start()
    }

    /// The exit status of a Mac's `sandbox-exec` that could not apply its
    /// sandbox: `EX_OSERR`.
    internal static let sandboxNotAppliedStatus: Int32 = 71

    /// A launch through `sandbox-exec` whose profile is refused, done as a
    /// Mac does one whose sandbox cannot be applied: `sandbox-exec` starts
    /// there, writes "sandbox-exec: sandbox_apply: Operation not permitted" on
    /// its standard error and ends with status 71, and the command is never
    /// run. An app that asks whether a sandbox is to be had asks it so.
    ///
    /// Here the launch's standard error gets the refusal, which names the
    /// rule, and then that line, and a process that never runs an
    /// instruction ends with 71 in `sandbox-exec`'s place. The command is not
    /// started, in a sandbox or out of one.
    ///
    /// The text is written by a thread of its own, after which the process
    /// ends, as `sandbox-exec` writes it and then ends: a pipe takes what
    /// its buffer holds and no more until the app reads it, and the app
    /// reads it once `run()` has returned.
    private func startSandboxThatCannotBeApplied(_ refusal: SandboxProfileError) throws {
        for stream in [standardInput, standardOutput, standardError] {
            guard stream == nil || stream is Pipe || stream is FileHandle else {
                throw LaunchFailure(code: WSUDarwin.EINVAL, message: "A standard stream must be a Pipe or a FileHandle")
            }
        }
        let failure = LaunchFailure(code: WSUDarwin.EPERM, message: refusal.message + ". Nothing was started.")

        // The process that stands for `sandbox-exec`: the system's command
        // interpreter, created suspended and ended with the status without
        // ever running. It inherits nothing and is given nothing of the
        // command.
        var directory = [UInt16](repeating: 0, count: Int(MAX_PATH) + 1)
        let length = Int(GetSystemDirectoryW(&directory, DWORD(directory.count)))
        guard length > 0, length < directory.count else { throw failure }
        let image = String(decoding: directory[..<length], as: UTF16.self) + "\\cmd.exe"
        var startup = STARTUPINFOW()
        startup.cb = DWORD(MemoryLayout<STARTUPINFOW>.size)
        var information = PROCESS_INFORMATION()
        var command = Array("cmd.exe".utf16) + [0]
        // CREATE_SUSPENDED | DETACHED_PROCESS | CREATE_UNICODE_ENVIRONMENT.
        let made = image.withCString(encodedAs: UTF16.self) {
            CreateProcessW($0, &command, nil, nil, false, 0x0000_0004 | 0x0000_0008 | 0x0000_0400, nil, nil, &startup, &information)
        }
        guard made else { throw failure }
        CloseHandle(information.hThread)
        let status = UINT(Process.sandboxNotAppliedStatus)

        // What `sandbox-exec` would have written, on the stream it would
        // have had: a pipe's writing end, a file, or this process's own
        // standard error. The null device takes nothing.
        let text = Array("sandbox-exec: \(refusal.message)\nsandbox-exec: sandbox_apply: Operation not permitted\n".utf8)
        var destination: HANDLE?
        if let pipe = standardError as? Pipe {
            destination = pipe.fileHandleForWriting._handle
        } else if let file = standardError as? FileHandle {
            if !(file === FileHandle.nullDevice || String(describing: type(of: file)).contains("NullDevice")) { destination = file._handle }
        } else {
            destination = GetStdHandle(STD_ERROR_HANDLE)
        }
        // The writing thread's own handles: to the stream, as `sandbox-exec`
        // would have had its own (the app's closes below), and to the
        // process, which it ends. A handle crosses to the thread as the
        // number it is.
        var writer: (stream: UInt, process: UInt)?
        if let destination, destination != INVALID_HANDLE_VALUE {
            let current = GetCurrentProcess()
            var stream: HANDLE?, process: HANDLE?
            if DuplicateHandle(current, destination, current, &stream, 0, false, DWORD(DUPLICATE_SAME_ACCESS)), let stream {
                if DuplicateHandle(current, information.hProcess, current, &process, DWORD(PROCESS_TERMINATE), false, 0), let process {
                    writer = (UInt(bitPattern: stream), UInt(bitPattern: process))
                } else {
                    CloseHandle(stream)
                }
            }
        }
        if writer == nil {
            // Nothing is written: it ends at once.
            guard TerminateProcess(information.hProcess, status) else {
                // It is suspended and holds nothing; it is not let run.
                TerminateProcess(information.hProcess, 1)
                CloseHandle(information.hProcess)
                throw failure
            }
        }

        // As after any launch: this process's copies of the pipes' far ends
        // go, so that reading one ends.
        if let pipe = standardInput as? Pipe { try? pipe.fileHandleForReading.close() }
        if let pipe = standardOutput as? Pipe { try? pipe.fileHandleForWriting.close() }
        if let pipe = standardError as? Pipe { try? pipe.fileHandleForWriting.close() }
        watch(information, session: nil, group: nil)

        guard let writer else { return }
        let thread = Thread {
            guard let stream = HANDLE(bitPattern: writer.stream), let process = HANDLE(bitPattern: writer.process) else { return }
            var written = 0
            while written < text.count {
                var count: DWORD = 0
                let wrote = text[written...].withUnsafeBufferPointer { WriteFile(stream, $0.baseAddress, DWORD($0.count), &count, nil) }
                // Nobody will read the rest.
                guard wrote, count > 0 else { break }
                written += Int(count)
            }
            CloseHandle(stream)
            // It is suspended and holds nothing; it is not let run. Ended
            // already, by `terminate()`, it keeps the status that gave it.
            if !TerminateProcess(process, status) { TerminateProcess(process, 1) }
            CloseHandle(process)
        }
        thread.name = "WSU sandbox-exec refusal"
        thread.start()
    }

    /// A job for an unsandboxed child and what it starts: it only holds them
    /// together, for `terminate()`. It limits nothing, nothing ends when its
    /// handle closes, and a program that starts something to outlive it, by
    /// asking Windows to leave the job, may (JOB_OBJECT_LIMIT_BREAKAWAY_OK):
    /// without that such a program could not start it at all. Nil if it
    /// cannot be made, and the child is then started outside any job of ours.
    ///
    /// With `endingWithApp` (`_wsuEndsWithApp`) the job instead ends what is
    /// in it when its last handle closes (JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE),
    /// and nothing may leave it. This process holds the only handle, until
    /// the child has ended: the thread that waits for the child keeps this
    /// object, and so the handle, for that long.
    private static func makeGroup(endingWithApp: Bool) -> HANDLE? {
        guard let job = CreateJobObjectW(nil, nil) else { return nil }
        var limits = JOBOBJECT_EXTENDED_LIMIT_INFORMATION()
        limits.BasicLimitInformation.LimitFlags = endingWithApp ? 0x2000 : 0x0800  // KILL_ON_JOB_CLOSE, or BREAKAWAY_OK
        guard SetInformationJobObject(
            job, JobObjectExtendedLimitInformation, &limits, DWORD(MemoryLayout<JOBOBJECT_EXTENDED_LIMIT_INFORMATION>.size))
        else {
            CloseHandle(job)
            return nil
        }
        return job
    }

    /// Creates the process: the one call in which the handles it inherits,
    /// its identity and its job are decided.
    private static func create(
        program: String, commandLine: String, environment: [String: String]?, directory: String?, sources: [HANDLE?],
        markers: [UnsafeMutableRawPointer], session: Sandbox.Session?, group: HANDLE?, written: String
    ) throws -> PROCESS_INFORMATION {
        // The child's standard streams: copies it can inherit, made for this
        // launch and closed after it. A stream there is nothing for is the
        // null device.
        let current = GetCurrentProcess()
        var streams: [HANDLE] = []
        defer { for stream in streams { CloseHandle(stream) } }
        for source in sources {
            var copy: HANDLE?
            if let source, source != INVALID_HANDLE_VALUE,
               DuplicateHandle(current, source, current, &copy, 0, true, DWORD(DUPLICATE_SAME_ACCESS)), let copy {
                streams.append(copy)
                continue
            }
            var inheritable = SECURITY_ATTRIBUTES(
                nLength: DWORD(MemoryLayout<SECURITY_ATTRIBUTES>.size), lpSecurityDescriptor: nil, bInheritHandle: true)
            let null = "NUL".withCString(encodedAs: UTF16.self) {
                CreateFileW(
                    $0, DWORD(GENERIC_READ) | DWORD(GENERIC_WRITE), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE), &inheritable,
                    DWORD(OPEN_EXISTING), 0, nil)
            }
            guard let null, null != INVALID_HANDLE_VALUE else {
                throw LaunchFailure(code: WSUDarwin.EIO, message: "The null device could not be opened (Windows error \(GetLastError()))")
            }
            streams.append(null)
        }

        // Only what is on this list reaches the child, whatever else in the
        // app happens to be inheritable.
        let inherited = streams + markers.map { HANDLE($0) } + (session?.broker?.inheritedHandles ?? [])
        let handleList = UnsafeMutablePointer<HANDLE?>.allocate(capacity: inherited.count)
        defer { handleList.deallocate() }
        for (index, handle) in inherited.enumerated() { handleList[index] = handle }

        // The sandbox: the AppContainer's identity and capabilities, and no
        // child processes.
        let capabilities = session?.capabilities ?? []
        let capabilityList = UnsafeMutablePointer<SID_AND_ATTRIBUTES>.allocate(capacity: max(capabilities.count, 1))
        defer { capabilityList.deallocate() }
        for (index, capability) in capabilities.enumerated() {
            capabilityList[index] = SID_AND_ATTRIBUTES(Sid: capability.pointer, Attributes: 0x4)  // SE_GROUP_ENABLED
        }
        let security = UnsafeMutablePointer<SECURITY_CAPABILITIES>.allocate(capacity: 1)
        defer { security.deallocate() }
        security.initialize(to: SECURITY_CAPABILITIES(
            AppContainerSid: session?.container.pointer, Capabilities: capabilityList, CapabilityCount: DWORD(capabilities.count),
            Reserved: 0))
        let childPolicy = UnsafeMutablePointer<DWORD>.allocate(capacity: 1)
        defer { childPolicy.deallocate() }
        childPolicy.initialize(to: 1)  // PROCESS_CREATION_CHILD_PROCESS_RESTRICTED
        // A less-privileged AppContainer: entries that name ALL APPLICATION
        // PACKAGES, which much of a machine grants, do not let it in.
        let packagesPolicy = UnsafeMutablePointer<DWORD>.allocate(capacity: 1)
        defer { packagesPolicy.deallocate() }
        packagesPolicy.initialize(to: 1)  // PROCESS_CREATION_ALL_APPLICATION_PACKAGES_OPT_OUT
        // The job the process is born in. Putting it in the job after
        // creating it suspended would leave, if the app were killed between
        // the two calls, a suspended process outside any job for ever.
        let jobList = UnsafeMutablePointer<HANDLE?>.allocate(capacity: 1)
        defer { jobList.deallocate() }
        jobList.initialize(to: session?.job ?? group)

        let lessPrivileged = session?.lessPrivileged ?? false
        let attributeCount: DWORD = session == nil ? (group == nil ? 1 : 2) : (lessPrivileged ? 5 : 4)
        var size: SIZE_T = 0
        InitializeProcThreadAttributeList(nil, attributeCount, 0, &size)
        let storage = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { storage.deallocate() }
        let attributes = OpaquePointer(storage)
        guard InitializeProcThreadAttributeList(attributes, attributeCount, 0, &size) else {
            throw LaunchFailure(code: WSUDarwin.EIO, message: "The process could not be set up (Windows error \(GetLastError()))")
        }
        defer { DeleteProcThreadAttributeList(attributes) }
        // PROC_THREAD_ATTRIBUTE_HANDLE_LIST, _SECURITY_CAPABILITIES, _CHILD_PROCESS_POLICY.
        guard UpdateProcThreadAttribute(
            attributes, 0, 0x0002_0002, handleList, SIZE_T(inherited.count * MemoryLayout<HANDLE?>.size), nil, nil)
        else {
            throw LaunchFailure(code: WSUDarwin.EIO, message: "The list of inherited handles was refused (Windows error \(GetLastError()))")
        }
        if session == nil, group != nil {
            // PROC_THREAD_ATTRIBUTE_JOB_LIST: born in its job, so that
            // nothing it starts is ever outside it.
            guard UpdateProcThreadAttribute(attributes, 0, 0x0002_000D, jobList, SIZE_T(MemoryLayout<HANDLE?>.size), nil, nil) else {
                throw LaunchFailure(code: WSUDarwin.EIO, message: "The process could not be set up in a job of its own (Windows error \(GetLastError()))")
            }
        }
        if session != nil {
            guard UpdateProcThreadAttribute(
                attributes, 0, 0x0002_0009, security, SIZE_T(MemoryLayout<SECURITY_CAPABILITIES>.size), nil, nil)
            else {
                throw LaunchFailure(code: WSUDarwin.EPERM, message: "The sandbox cannot be made: the AppContainer was refused (Windows error \(GetLastError())). Nothing was started.")
            }
            guard UpdateProcThreadAttribute(attributes, 0, 0x0002_000E, childPolicy, SIZE_T(MemoryLayout<DWORD>.size), nil, nil)
            else {
                throw LaunchFailure(code: WSUDarwin.EPERM, message: "The sandbox cannot be made: the ban on child processes was refused (Windows error \(GetLastError())). Nothing was started.")
            }
            // PROC_THREAD_ATTRIBUTE_ALL_APPLICATION_PACKAGES_POLICY: Windows 10 version 1607 and later.
            if lessPrivileged {
                guard UpdateProcThreadAttribute(attributes, 0, 0x0002_000F, packagesPolicy, SIZE_T(MemoryLayout<DWORD>.size), nil, nil)
                else {
                    throw LaunchFailure(code: WSUDarwin.EPERM, message: "The sandbox cannot be made: this Windows has no less-privileged AppContainer (Windows error \(GetLastError())); it needs Windows 10 version 1607 or later. Nothing was started.")
                }
            }
            // PROC_THREAD_ATTRIBUTE_JOB_LIST: Windows 10 and later.
            guard session?.job != nil,
                  UpdateProcThreadAttribute(attributes, 0, 0x0002_000D, jobList, SIZE_T(MemoryLayout<HANDLE?>.size), nil, nil)
            else {
                throw LaunchFailure(code: WSUDarwin.EPERM, message: "The sandbox cannot be made: the process cannot be created inside its job (Windows error \(GetLastError())); that needs Windows 10 or later. Nothing was started.")
            }
        }

        var startup = STARTUPINFOEXW()
        startup.StartupInfo.cb = DWORD(MemoryLayout<STARTUPINFOEXW>.size)
        startup.StartupInfo.dwFlags = DWORD(STARTF_USESTDHANDLES)
        startup.StartupInfo.hStdInput = streams[0]
        startup.StartupInfo.hStdOutput = streams[1]
        startup.StartupInfo.hStdError = streams[2]
        startup.lpAttributeList = attributes

        // EXTENDED_STARTUPINFO_PRESENT | CREATE_UNICODE_ENVIRONMENT.
        var flags: DWORD = 0x0008_0000 | 0x0000_0400
        if session != nil {
            // DETACHED_PROCESS: a console would be a second process in a job
            // that allows one. CREATE_SUSPENDED: the process is born in its
            // job, and is let run only once that has been checked, so that
            // no instruction of it runs if the check fails.
            flags |= 0x0000_0008 | 0x0000_0004
        } else if GetConsoleWindow() == nil {
            flags |= 0x0800_0000  // CREATE_NO_WINDOW: a windowed app's tools show no console.
        }

        var command = Array(commandLine.utf16) + [0]
        var block = environment.map(ProcessLaunch.environmentBlock)
        var information = PROCESS_INFORMATION()
        let made: Bool = program.withCString(encodedAs: UTF16.self) { program in
            withUnsafeMutablePointer(to: &startup) {
                $0.withMemoryRebound(to: STARTUPINFOW.self, capacity: 1) { startup in
                    func start(_ directory: UnsafePointer<UInt16>?) -> Bool {
                        if block != nil {
                            return block!.withUnsafeMutableBytes {
                                CreateProcessW(program, &command, nil, nil, true, flags, $0.baseAddress, directory, startup, &information)
                            }
                        }
                        return CreateProcessW(program, &command, nil, nil, true, flags, nil, directory, startup, &information)
                    }
                    if let directory { return directory.withCString(encodedAs: UTF16.self) { start($0) } }
                    return start(nil)
                }
            }
        }
        guard made else {
            let code = GetLastError()
            let number: Int32
            switch Int32(bitPattern: code) {
            case ERROR_FILE_NOT_FOUND, ERROR_PATH_NOT_FOUND, ERROR_DIRECTORY: number = WSUDarwin.ENOENT
            case ERROR_ACCESS_DENIED: number = WSUDarwin.EACCES
            case ERROR_BAD_EXE_FORMAT: number = WSUDarwin.ENOEXEC
            default: number = WSUDarwin.EIO
            }
            let sandboxed = session == nil ? "" : " in the sandbox. Nothing was started"
            throw LaunchFailure(code: number, message: "\(written) could not be started\(sandboxed) (Windows error \(code))", path: written)
        }

        if let session {
            // The process was asked to be born in the job. That it was is
            // checked, not taken on trust, before it runs; a process that is
            // not in its job is ended without having run.
            var isInJob: WindowsBool = false
            guard let job = session.job, IsProcessInJob(information.hProcess, job, &isInJob), isInJob.boolValue else {
                let code = GetLastError()
                TerminateProcess(information.hProcess, 1)
                CloseHandle(information.hThread)
                CloseHandle(information.hProcess)
                throw LaunchFailure(
                    code: WSUDarwin.EPERM,
                    message: "The sandbox cannot be made: the process was not created inside its job (Windows error \(code)). It was ended before it ran. Nothing was started.")
            }
            guard ResumeThread(information.hThread) != DWORD.max else {
                let code = GetLastError()
                TerminateProcess(information.hProcess, 1)
                CloseHandle(information.hThread)
                CloseHandle(information.hProcess)
                throw LaunchFailure(
                    code: WSUDarwin.EPERM, message: "\(written) could not be let run in the sandbox (Windows error \(code)). It was ended. Nothing was started.",
                    path: written)
            }
        }
        CloseHandle(information.hThread)
        return information
    }

    /// Blocks until the process has ended.
    ///
    /// On a Mac this runs the calling thread's run loop while it waits.
    /// Here the thread only waits.
    open func waitUntilExit() {
        state.lock()
        while launched, !finished { state.wait() }
        state.unlock()
    }

    // MARK: State

    open var isRunning: Bool {
        state.lock()
        defer { state.unlock() }
        return launched && !finished && process != nil
    }

    open var processIdentifier: Int32 {
        state.lock()
        defer { state.unlock() }
        return Int32(bitPattern: identifier)
    }

    /// The exit code, or the signal's number if a signal ended the process.
    ///
    /// Windows has no signals. A process ended by `terminate()`, by the
    /// Darwin shim's `kill`, or by a fault has an exit code with its top
    /// bits set, and is reported as ended by a signal: the one a Mac sends
    /// for that fault (`signal(forFault:)`), or else the code's low bits,
    /// where `terminate()` and `kill` put the signal's number.
    open var terminationStatus: Int32 {
        state.lock()
        defer { state.unlock() }
        precondition(finished, "terminationStatus was read before the process ended")
        guard Process.endedBySignal(exitCode) else { return Int32(bitPattern: exitCode) }
        return Process.signal(forFault: exitCode) ?? Int32(exitCode & 0x3FFF_FFFF)
    }

    open var terminationReason: TerminationReason {
        state.lock()
        defer { state.unlock() }
        precondition(finished, "terminationReason was read before the process ended")
        return Process.endedBySignal(exitCode) ? .uncaughtSignal : .exit
    }

    internal static func endedBySignal(_ code: DWORD) -> Bool {
        code & 0xF000_0000 == 0xC000_0000 || code & 0xF000_0000 == 0x8000_0000 || code == 0xE06D_7363
    }

    /// The signal a Mac ends a process with for the fault that an exit code
    /// of Windows' names, or nil for a code that names none.
    ///
    /// A process that faults ends with the fault's status as its exit code.
    /// A Mac app tells a crash of the child's own code from its being ended
    /// from outside by the signal's number, so the number must be the one a
    /// Mac gives the same fault:
    /// - reading or writing memory that is not there, and running out of
    ///   stack: `SIGSEGV`;
    /// - a page that could not be read in, and misaligned data: `SIGBUS`;
    /// - an instruction that is none, or not allowed: `SIGILL`;
    /// - division by zero and the floating-point faults: `SIGFPE`;
    /// - a breakpoint: `SIGTRAP`;
    /// - a program that ends itself as broken, which a Mac's does with
    ///   `abort`: Windows' fast failure, which is what its C runtime's
    ///   `abort` and a failed check of the stack or the heap come to, a C++
    ///   exception nothing caught, and a library that could not be loaded at
    ///   the start, for which a Mac's loader aborts: `SIGABRT`;
    /// - Ctrl-C: `SIGINT`.
    ///
    /// `terminate()` and the Darwin shim's `kill` end a process with
    /// `0xC0000000` and the signal's number, 2, 9 or 15, none of which is a
    /// fault's status below.
    internal static func signal(forFault code: DWORD) -> Int32? {
        switch code {
        case 0xC000_0005, 0xC000_00FD, 0x8000_0001, 0xC000_008C: return WSUDarwin.SIGSEGV
        case 0xC000_0006, 0x8000_0002: return WSUDarwin.SIGBUS
        case 0xC000_001D, 0xC000_0096: return WSUDarwin.SIGILL
        case 0xC000_008D...0xC000_0095, 0xC000_02B4, 0xC000_02B5: return WSUDarwin.SIGFPE
        case 0x8000_0003, 0x8000_0004: return WSUDarwin.SIGTRAP
        case 0xC000_0409, 0xC000_0374, 0xC000_0420, 0xC000_0602, 0xE06D_7363, 0xC000_0135, 0xC000_0139, 0xC000_0142, 0xC000_007B:
            return WSUDarwin.SIGABRT
        case 0xC000_013A: return WSUDarwin.SIGINT
        default: return nil
        }
    }

    // MARK: Ending

    /// Ends the process, as `SIGTERM` does on a Mac, except that the process
    /// cannot catch it, and so cannot end what it started in its turn, as a
    /// program on a Mac does when it is told to stop (a shell its command, an
    /// agent's command-line tool the commands it runs). So what it started
    /// ends with it: the whole job the process was born in, a sandboxed
    /// process's or an unsandboxed one's. A process that ends by itself, or
    /// that Darwin's `kill` ends, leaves what it started running, as on a Mac.
    open func terminate() {
        end(signal: 15)
    }

    /// Ends the process, as `SIGINT` does on a Mac when nothing handles it.
    ///
    /// Windows can interrupt only a process that shares the caller's
    /// console, which a child started here does not, so there is no
    /// interrupt the child could handle.
    open func interrupt() {
        end(signal: 2)
    }

    private func end(signal: DWORD) {
        state.lock()
        let process = finished ? nil : self.process
        let job = session?.job ?? group
        state.unlock()
        guard let process else { return }
        if let job {
            TerminateJobObject(job, 0xC000_0000 | signal)
        } else {
            TerminateProcess(process, 0xC000_0000 | signal)
        }
    }

    /// Lets go of an unsandboxed child's job the way the system does when
    /// the app is killed: the handle closes, and nothing else happens. For
    /// tests, which cannot kill the process they run in.
    internal func abandonGroup() {
        state.lock()
        let job = group
        group = nil
        state.unlock()
        if let job { CloseHandle(job) }
    }

    /// Suspends the process.
    open func suspend() -> Bool {
        unimplemented()
    }

    /// Resumes a suspended process.
    open func resume() -> Bool {
        unimplemented()
    }

    // MARK: Older spellings

    // The paths these give are in a Mac app's form (PathForm.swift), as the
    // pinned `URL.path` gives them.

    open var launchPath: String? {
        get { executableURL?._wsuPath }
        set { executableURL = newValue.map { URL(fileURLWithPath: $0) } }
    }

    open var currentDirectoryPath: String {
        get { currentDirectoryURL?._wsuPath ?? FileManager.default._wsuCurrentDirectoryPath }
        set { currentDirectoryURL = URL(fileURLWithPath: newValue) }
    }

    /// Starts the process. A launch that fails is a programming error here, as on a Mac.
    open func launch() {
        do {
            try run()
        } catch {
            fatalError("Process.launch(): \(error.localizedDescription)")
        }
    }
}
