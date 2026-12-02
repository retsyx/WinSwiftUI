import Foundation
import WinSDK

// The automation channel's named pipe (Docs/automation.md).
//
// Only the user, only this machine: the pipe's access list has one entry,
// the current user's identity, and is protected; remote clients are refused
// (PIPE_REJECT_REMOTE_CLIENTS); it is created as the name's first instance
// (FILE_FLAG_FIRST_PIPE_INSTANCE), so that a pipe someone else made with the
// name first makes the creation fail rather than share it; and it has one
// instance, so one client is served at a time. A process in an AppContainer,
// or at low integrity, is not let in by an entry for the user alone.

/// Why the automation pipe could not be made.
public struct AutomationPipeError: Error, CustomStringConvertible {
    public let message: String
    /// The Windows error code, 0 when there is none.
    public let code: DWORD
    public var description: String { message }
}

/// The server end: one instance, served on a thread of its own. Each line a
/// client writes is handed to `handler` on that thread, and its answer is
/// written back as one line.
public final class AutomationPipe: @unchecked Sendable {
    /// The pipe's name, without `\\.\pipe\`.
    public let name: String
    /// `\\.\pipe\<name>`.
    public let path: String
    private let handle: HANDLE
    private let stopEvent: HANDLE
    private let handler: @Sendable (String) -> String
    private let lock = NSLock()
    private var thread: Thread?
    private var finished = false
    private let done = DispatchSemaphore(value: 0)

    /// A plain name: letters, digits, `-` and `_`, 1 to 200 of them.
    public static func isValidName(_ name: String) -> Bool {
        guard (1...200).contains(name.utf8.count) else { return false }
        return name.unicodeScalars.allSatisfy {
            ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "-" || $0 == "_"
        }
    }

    /// The security descriptor the pipe is made with, as SDDL: a protected
    /// access list with one entry, full access for the user this process
    /// runs as.
    public static func securityDescriptor() throws -> String {
        "D:P(A;;GA;;;\(try currentUserSID()))"
    }

    /// The current user's SID, as a string (S-1-5-21-…).
    public static func currentUserSID() throws -> String {
        var token: HANDLE?
        guard OpenProcessToken(GetCurrentProcess(), DWORD(TOKEN_QUERY), &token), let token else {
            throw failure("the process's token could not be opened")
        }
        defer { CloseHandle(token) }
        var size: DWORD = 0
        _ = GetTokenInformation(token, TokenUser, nil, 0, &size)
        guard size > 0 else { throw failure("the process's user could not be read") }
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { buffer.deallocate() }
        guard GetTokenInformation(token, TokenUser, buffer, size, &size) else {
            throw failure("the process's user could not be read")
        }
        let user = buffer.assumingMemoryBound(to: TOKEN_USER.self).pointee
        var text: LPWSTR?
        guard ConvertSidToStringSidW(user.User.Sid, &text), let text else {
            throw failure("the user's SID could not be written as text")
        }
        defer { LocalFree(text) }
        return String(decodingCString: text, as: UTF16.self)
    }

    static func failure(_ what: String, code: DWORD = GetLastError()) -> AutomationPipeError {
        AutomationPipeError(message: "\(what): \(windowsErrorDescription(code)) (error \(code))", code: code)
    }

    /// Makes the pipe's one instance. It serves nobody until `start`.
    /// Throws when the name is not plain, or the pipe cannot be made: among
    /// other reasons, because a pipe of that name exists already, made by
    /// this process or another (`ERROR_ACCESS_DENIED`).
    public init(name: String, handler: @escaping @Sendable (String) -> String) throws {
        guard Self.isValidName(name) else {
            throw AutomationPipeError(message: "\"\(name)\" is not a plain name: letters, digits, - and _ only, "
                + "1 to 200 of them", code: 0)
        }
        self.name = name
        path = "\\\\.\\pipe\\" + name
        self.handler = handler

        let sddl = try Self.securityDescriptor()
        var descriptor: PSECURITY_DESCRIPTOR?
        let converted = sddl.withCString(encodedAs: UTF16.self) {
            ConvertStringSecurityDescriptorToSecurityDescriptorW($0, DWORD(SDDL_REVISION_1), &descriptor, nil)
        }
        guard converted, let descriptor else { throw Self.failure("the pipe's access list could not be made") }
        defer { LocalFree(descriptor) }
        var attributes = SECURITY_ATTRIBUTES(nLength: DWORD(MemoryLayout<SECURITY_ATTRIBUTES>.size),
                                             lpSecurityDescriptor: descriptor, bInheritHandle: false)
        let openMode = DWORD(PIPE_ACCESS_DUPLEX) | DWORD(FILE_FLAG_FIRST_PIPE_INSTANCE) | DWORD(FILE_FLAG_OVERLAPPED)
        let pipeMode = DWORD(PIPE_TYPE_BYTE) | DWORD(PIPE_READMODE_BYTE) | DWORD(PIPE_WAIT)
            | DWORD(PIPE_REJECT_REMOTE_CLIENTS)
        let created = path.withCString(encodedAs: UTF16.self) {
            CreateNamedPipeW($0, openMode, pipeMode, 1, 65_536, 65_536, 0, &attributes)
        }
        guard let created, created != INVALID_HANDLE_VALUE else {
            let code = GetLastError()
            // Another's instance refuses a first instance (access denied);
            // the channel's own one instance, a second (all busy).
            let why = code == DWORD(ERROR_ACCESS_DENIED) || code == DWORD(ERROR_PIPE_BUSY)
                ? "a pipe of that name exists already"
                : "it could not be made"
            throw Self.failure("the automation pipe \(path): \(why)", code: code)
        }
        handle = created
        guard let event = CreateEventW(nil, true, false, nil) else {
            let error = Self.failure("the automation pipe's stop event could not be made")
            CloseHandle(created)
            throw error
        }
        stopEvent = event
    }

    deinit {
        CloseHandle(stopEvent)
    }

    /// The pipe's handle, for reading back how it was made.
    public var pipeHandle: HANDLE { handle }

    /// Starts serving clients, one at a time, on a thread of its own.
    public func start() {
        lock.lock()
        defer { lock.unlock() }
        guard thread == nil else { return }
        let thread = Thread { [self] in serve() }
        thread.name = "WinSwiftUI automation pipe"
        self.thread = thread
        thread.start()
    }

    /// Stops serving: a client being served is disconnected, and the pipe
    /// is closed. Waits until the thread has let go of it.
    public func stop() {
        lock.lock()
        let started = thread != nil
        let already = finished
        finished = true
        lock.unlock()
        guard !already else { return }
        SetEvent(stopEvent)
        if started { done.wait() } else { CloseHandle(handle) }
    }

    // MARK: Serving

    private enum Wait { case done(DWORD), stopped, failed(DWORD) }

    /// Waits for an overlapped operation that returned `ok` (and, when it
    /// did not, left `error`), or for the stop.
    private func complete(_ ok: Bool, _ error: DWORD, _ overlapped: inout OVERLAPPED) -> Wait {
        var transferred: DWORD = 0
        if ok {
            return GetOverlappedResult(handle, &overlapped, &transferred, false) ? .done(transferred) : .failed(GetLastError())
        }
        guard error == DWORD(ERROR_IO_PENDING) else { return .failed(error) }
        var events: [HANDLE?] = [overlapped.hEvent, stopEvent]
        let which = WaitForMultipleObjects(2, &events, false, INFINITE)
        if which == WAIT_OBJECT_0 {
            return GetOverlappedResult(handle, &overlapped, &transferred, false) ? .done(transferred) : .failed(GetLastError())
        }
        // Stopped, or the wait failed: the operation is cancelled and its end awaited.
        CancelIoEx(handle, &overlapped)
        _ = GetOverlappedResult(handle, &overlapped, &transferred, true)
        return .stopped
    }

    private func serve() {
        guard let event = CreateEventW(nil, true, false, nil) else {
            CloseHandle(handle)
            done.signal()
            return
        }
        defer {
            DisconnectNamedPipe(handle)
            CloseHandle(handle)
            CloseHandle(event)
            done.signal()
        }
        while WaitForSingleObject(stopEvent, 0) != WAIT_OBJECT_0 {
            var overlapped = OVERLAPPED()
            overlapped.hEvent = event
            ResetEvent(event)
            let connected: Bool
            let ok = ConnectNamedPipe(handle, &overlapped)
            let error = ok ? DWORD(0) : GetLastError()
            if ok || error == DWORD(ERROR_PIPE_CONNECTED) {
                connected = true
            } else {
                switch complete(false, error, &overlapped) {
                case .done: connected = true
                case .stopped: return
                case .failed: connected = false
                }
            }
            if connected, !converse(event) { return }
            DisconnectNamedPipe(handle)
            // A client that came and went before it was served: not a reason to spin.
            if !connected { Sleep(50) }
        }
    }

    /// Serves the connected client until it goes. False when stopped.
    private func converse(_ event: HANDLE) -> Bool {
        var pending: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            var overlapped = OVERLAPPED()
            overlapped.hEvent = event
            ResetEvent(event)
            let ok = buffer.withUnsafeMutableBytes {
                ReadFile(handle, $0.baseAddress, DWORD($0.count), nil, &overlapped)
            }
            switch complete(ok, ok ? 0 : GetLastError(), &overlapped) {
            case .stopped: return false
            case .failed: return true
            case .done(let count):
                pending.append(contentsOf: buffer[0..<Int(count)])
            }
            while let newline = pending.firstIndex(of: 0x0A) {
                var line = Array(pending[..<newline])
                pending.removeSubrange(...newline)
                if line.count > AutomationProtocol.maximumLineLength { return tooLong(event) }
                if line.last == 0x0D { line.removeLast() }
                if line.isEmpty { continue }
                let reply = handler(String(decoding: line, as: UTF8.self))
                switch write(reply + "\n", event) {
                case .stopped: return false
                case .failed: return true
                case .done: break
                }
            }
            if pending.count > AutomationProtocol.maximumLineLength { return tooLong(event) }
        }
    }

    /// Says why, and ends the connection.
    private func tooLong(_ event: HANDLE) -> Bool {
        if case .stopped = write(AutomationProtocol.failure(id: nil, "a line is longer than "
            + "\(AutomationProtocol.maximumLineLength) bytes; the connection is closed") + "\n", event) {
            return false
        }
        return true
    }

    private func write(_ text: String, _ event: HANDLE) -> Wait {
        var bytes = Array(text.utf8)
        var offset = 0
        while offset < bytes.count {
            var overlapped = OVERLAPPED()
            overlapped.hEvent = event
            ResetEvent(event)
            let ok = bytes.withUnsafeMutableBytes {
                WriteFile(handle, $0.baseAddress! + offset, DWORD($0.count - offset), nil, &overlapped)
            }
            switch complete(ok, ok ? 0 : GetLastError(), &overlapped) {
            case .done(let count): offset += Int(count)
            case let other: return other
            }
        }
        return .done(DWORD(bytes.count))
    }
}

/// The client end, for tests and tools written in Swift: a connection to an
/// automation pipe of this machine, one request and its reply at a time.
public final class AutomationPipeClient {
    private let handle: HANDLE
    private var pending: [UInt8] = []

    /// Connects to `\\.\pipe\<name>`. Throws when there is no such pipe, it
    /// is busy with another client, or this process may not open it.
    public init(name: String) throws {
        let path = "\\\\.\\pipe\\" + name
        let opened = path.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ) | DWORD(GENERIC_WRITE), 0, nil, DWORD(OPEN_EXISTING), 0, nil)
        }
        guard let opened, opened != INVALID_HANDLE_VALUE else {
            throw AutomationPipe.failure("\(path) could not be opened")
        }
        handle = opened
    }

    deinit {
        CloseHandle(handle)
    }

    /// The process that made the pipe: the one a client must check it is
    /// talking to.
    public var serverProcessID: DWORD {
        var id: ULONG = 0
        return GetNamedPipeServerProcessId(handle, &id) ? DWORD(id) : 0
    }

    /// Writes `line` and a newline, and returns the reply's line.
    public func request(_ line: String) throws -> String {
        let bytes = Array((line + "\n").utf8)
        var written: DWORD = 0
        let ok = bytes.withUnsafeBytes { WriteFile(handle, $0.baseAddress, DWORD($0.count), &written, nil) }
        guard ok, Int(written) == bytes.count else { throw AutomationPipe.failure("writing to the automation pipe") }
        return try readLine()
    }

    /// The next line the server writes.
    public func readLine() throws -> String {
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            if let newline = pending.firstIndex(of: 0x0A) {
                let line = Array(pending[..<newline])
                pending.removeSubrange(...newline)
                return String(decoding: line, as: UTF8.self)
            }
            var count: DWORD = 0
            let ok = buffer.withUnsafeMutableBytes { ReadFile(handle, $0.baseAddress, DWORD($0.count), &count, nil) }
            guard ok, count > 0 else { throw AutomationPipe.failure("reading from the automation pipe") }
            pending.append(contentsOf: buffer[0..<Int(count)])
        }
    }
}
