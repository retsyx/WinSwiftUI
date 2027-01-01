import WinSDK

// What a sandboxed child asks the launcher to do for it:
// Docs/process-and-sandbox.md, "What the child asks for".
//
// This file is security-relevant: it reads what a sandboxed process sends,
// in the app's own process. A sandboxed child can change no access control
// list, so it can make nothing that is kept from itself; where its profile
// denies it the removal of a FIFO, a FIFO it could make itself would be one
// it could take back. So the launcher makes it, on request.
//
// The channel is two anonymous pipes, whose ends only this child inherits:
// no name anybody could open, no list anybody could be on. The child finds
// them by `WSU_SANDBOX_BROKER=<requests>,<replies>`, the values of the two
// handles in decimal. A request is one line of UTF-8:
//
//     mkfifo <mode, in octal> <path>
//
// and the reply one line: an error number of the C runtime's, 0 for done.
// Everything else is answered `ENOSYS`. A line longer than a path can be, or
// that is not UTF-8, ends the channel. Requests are served one at a time, by
// one thread, which ends when the child's ends close: when the child ends.

internal final class SandboxBroker: @unchecked Sendable {
    /// What a child may ask for.
    enum Request: Equatable {
        /// A FIFO at an absolute Windows path, with a mode.
        case makeFIFO(path: String, mode: mode_t)
    }

    /// The variable that tells the child of its channel.
    static let environmentName = "WSU_SANDBOX_BROKER"

    /// The longest line read: a path of the longest kind, its mode and the word.
    static let longestLine = 32_767 * 3 + 32

    private let handler: @Sendable (Request) -> Int32
    private let lock = NSLock()
    /// This process's ends: requests are read from one, replies written to the other.
    private let requests: HANDLE
    private let replies: HANDLE
    /// The child's ends, which it inherits: this process's copies of them
    /// close once the child has them, so that the channel ends with the child.
    private var childRequests: HANDLE?
    private var childReplies: HANDLE?

    /// Makes the channel, or nil with Windows' error set if the pipes cannot be made.
    init?(handler: @escaping @Sendable (Request) -> Int32) {
        self.handler = handler
        var inheritable = SECURITY_ATTRIBUTES(
            nLength: DWORD(MemoryLayout<SECURITY_ATTRIBUTES>.size), lpSecurityDescriptor: nil, bInheritHandle: true)
        var requestsRead: HANDLE?, requestsWrite: HANDLE?, repliesRead: HANDLE?, repliesWrite: HANDLE?
        guard CreatePipe(&requestsRead, &requestsWrite, &inheritable, 0), let requestsRead, let requestsWrite else { return nil }
        guard CreatePipe(&repliesRead, &repliesWrite, &inheritable, 0), let repliesRead, let repliesWrite else {
            let code = GetLastError()
            CloseHandle(requestsRead)
            CloseHandle(requestsWrite)
            SetLastError(code)
            return nil
        }
        // This process's own ends are nobody's to inherit.
        SetHandleInformation(requestsRead, DWORD(HANDLE_FLAG_INHERIT), 0)
        SetHandleInformation(repliesWrite, DWORD(HANDLE_FLAG_INHERIT), 0)
        requests = requestsRead
        replies = repliesWrite
        childRequests = requestsWrite
        childReplies = repliesRead
    }

    deinit { childHasItsEnds() }

    /// The handles the child must inherit, while this process still has them.
    var inheritedHandles: [HANDLE] {
        lock.lock()
        defer { lock.unlock() }
        return [childRequests, childReplies].compactMap { $0 }
    }

    /// What the child's environment says of the channel.
    var environmentValue: String? {
        lock.lock()
        defer { lock.unlock() }
        guard let childRequests, let childReplies else { return nil }
        return "\(UInt(bitPattern: childRequests)),\(UInt(bitPattern: childReplies))"
    }

    /// Closes this process's copies of the child's ends: the child has them,
    /// or there will be no child. From then on the channel ends when the
    /// child does. Safe to call twice.
    func childHasItsEnds() {
        lock.lock()
        let ends = [childRequests, childReplies]
        childRequests = nil
        childReplies = nil
        lock.unlock()
        for end in ends { if let end { CloseHandle(end) } }
    }

    /// Starts serving. The thread owns this process's ends and closes them
    /// when the channel ends.
    func start() {
        // A handle crosses to the thread as the number it is.
        let requestsValue = UInt(bitPattern: requests), repliesValue = UInt(bitPattern: replies)
        let thread = Thread { [handler] in
            guard let requests = HANDLE(bitPattern: requestsValue), let replies = HANDLE(bitPattern: repliesValue) else { return }
            defer {
                CloseHandle(requests)
                CloseHandle(replies)
            }
            var line: [UInt8] = []
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                var read: DWORD = 0
                // Fails once every writing end is closed: the child has ended.
                guard ReadFile(requests, &buffer, DWORD(buffer.count), &read, nil), read > 0 else { return }
                for byte in buffer[..<Int(read)] {
                    guard byte == 0x0A else {
                        line.append(byte)
                        guard line.count <= SandboxBroker.longestLine else { return }
                        continue
                    }
                    guard let text = String(validating: line, as: UTF8.self) else { return }
                    line = []
                    let reply = Array("\(SandboxBroker.answer(text, handler: handler))\n".utf8)
                    var written: DWORD = 0
                    guard WriteFile(replies, reply, DWORD(reply.count), &written, nil), Int(written) == reply.count else { return }
                }
            }
        }
        thread.name = "WSU sandbox requests"
        thread.start()
    }

    /// The reply the serving thread gives to one request line.
    func serve(_ line: String) -> Int32 {
        SandboxBroker.answer(line, handler: handler)
    }

    /// The reply to one request line: an error number, 0 for done.
    static func answer(_ line: String, handler: (Request) -> Int32) -> Int32 {
        guard let request = request(line) else { return WSUDarwin.ENOSYS }
        return handler(request)
    }

    /// What a line asks for, or nil for a line that is no request.
    static func request(_ line: String) -> Request? {
        // A carriage return before the line's end is not part of the path.
        var text = line
        if text.unicodeScalars.last == "\r" { text = String(scalars: text.unicodeScalars.dropLast()) }
        guard let (word, rest) = text.cut(at: " "), word == "mkfifo", let (digits, path) = rest.cut(at: " "),
              !digits.isEmpty, digits.unicodeScalars.count <= 4, digits.unicodeScalars.allSatisfy({ ("0"..."7").contains($0) }),
              let mode = mode_t(digits, radix: 8), !path.isEmpty, !path.holds("\0")
        else { return nil }
        return .makeFIFO(path: path, mode: mode)
    }
}
