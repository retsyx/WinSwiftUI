import WinSDK

// What message ports are made of on Windows: named pipes.
//
// A local port's name is the name of a pipe, which its process serves. A
// Mac's port names are the login session's, so the pipe's name holds the user
// and the Windows session, and its access list has the user and the system
// alone; a client also checks that the pipe it found is the user's own. The
// system removes the pipe with the process that serves it, however that ends.
//
// Threads of the port's own serve the pipe, never the receiver's: a message
// is taken over, and acknowledged, while the receiver is busy, and waits
// there for its run loop. A connection carries one message and its reply.

/// A message on its way through a pipe: a header of four 32-bit numbers, and
/// the data.
internal struct MessageFrame {
    enum Kind: UInt32 {
        /// To the port: a message that wants no reply, and one that does.
        case message = 1, request
        /// From the port: the message is here; what the receiver answered.
        case received, reply
    }

    var kind: Kind
    var id: Int32 = 0
    /// Nil and empty data are told apart.
    var data: Data?

    private static let mark: UInt32 = 0x5055_5357
    private static let noData = UInt32.max
    static let headerSize = 16

    var bytes: Data {
        let header = [Self.mark, kind.rawValue, UInt32(bitPattern: id), data.map { UInt32($0.count) } ?? Self.noData]
        return header.withUnsafeBytes { Data($0) } + (data ?? Data())
    }

    /// Reads a frame, or nil if the other end sent something else or went away.
    static func read(from pipe: PipeEnd) -> MessageFrame? {
        guard let header = pipe.read(headerSize) else { return nil }
        let words = header.withUnsafeBytes { raw in
            (0..<4).map { raw.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self) }
        }
        guard words[0] == mark, let kind = Kind(rawValue: words[1]) else { return nil }
        var frame = MessageFrame(kind: kind, id: Int32(bitPattern: words[2]))
        if words[3] != noData {
            guard words[3] <= Int32.max, let data = pipe.read(Int(words[3])) else { return nil }
            frame.data = data
        }
        return frame
    }
}

/// A Windows event.
internal final class PipeEvent: @unchecked Sendable {
    let handle: HANDLE

    init() {
        guard let handle = CreateEventW(nil, true, false, nil) else { fatalError("CreateEventW failed (\(GetLastError()))") }
        self.handle = handle
    }

    deinit { CloseHandle(handle) }

    func set() { SetEvent(handle) }
    func reset() { ResetEvent(handle) }
    var isSet: Bool { wait(milliseconds: 0) }
    /// Whether the event was set in time.
    func wait(milliseconds: DWORD) -> Bool { WaitForSingleObject(handle, milliseconds) == WAIT_OBJECT_0 }
}

/// One end of a pipe. Setting `cancel` ends whatever it waits for.
internal final class PipeEnd: @unchecked Sendable {
    let handle: HANDLE
    private let cancel: PipeEvent
    private let isServer: Bool
    private var isClosed = false

    init(_ handle: HANDLE, cancel: PipeEvent, isServer: Bool) {
        self.handle = handle
        self.cancel = cancel
        self.isServer = isServer
    }

    deinit { close() }

    /// A server's end is disconnected first: otherwise the pipe's name would
    /// last until the client has closed its end.
    func close() {
        guard !isClosed else { return }
        isClosed = true
        if isServer { DisconnectNamedPipe(handle) }
        CloseHandle(handle)
    }

    /// An operation the system is carrying out.
    private final class Operation {
        let done = PipeEvent()
        private let handle: HANDLE
        private let record: UnsafeMutablePointer<OVERLAPPED>
        private(set) var isPending = false
        private(set) var error: DWORD = 0

        init(on handle: HANDLE, _ start: (UnsafeMutablePointer<OVERLAPPED>) -> Bool) {
            self.handle = handle
            record = .allocate(capacity: 1)
            record.initialize(to: OVERLAPPED())
            record.pointee.hEvent = done.handle
            if !start(record) {
                error = GetLastError()
                isPending = error == DWORD(ERROR_IO_PENDING)
            }
        }

        /// The system may write to the record until the operation is over.
        deinit {
            if isPending {
                CancelIoEx(handle, record)
                var count: DWORD = 0
                GetOverlappedResult(handle, record, &count, true)
            }
            record.deallocate()
        }

        /// The number of bytes moved, or nil on failure. The operation is over
        /// or about to be.
        func finish() -> Int? {
            guard isPending || error == 0 else { return nil }
            var count: DWORD = 0
            let succeeded = GetOverlappedResult(handle, record, &count, true)
            isPending = false
            error = succeeded ? 0 : GetLastError()
            return succeeded ? Int(count) : nil
        }
    }

    /// Carries out one operation. Nil if it failed or was cancelled.
    private func perform(_ start: (UnsafeMutablePointer<OVERLAPPED>) -> Bool) -> Int? {
        let operation = Operation(on: handle, start)
        if operation.isPending {
            guard Self.wait(for: [operation.done, cancel]) == 0 else { return nil }
        }
        return operation.finish()
    }

    /// Waits for the first of the events to be set, and returns its place.
    private static func wait(for events: [PipeEvent]) -> Int {
        let handles: [HANDLE?] = events.map(\.handle)
        return Int(WaitForMultipleObjects(DWORD(handles.count), handles, false, INFINITE)) - Int(WAIT_OBJECT_0)
    }

    /// Waits for a client. False if the wait was cancelled or the pipe failed.
    func accept() -> Bool {
        while !cancel.isSet {
            let operation = Operation(on: handle) { ConnectNamedPipe(handle, $0) }
            if operation.isPending {
                guard Self.wait(for: [operation.done, cancel]) == 0 else { return false }
                _ = operation.finish()
            }
            switch operation.error {
            case 0, DWORD(ERROR_PIPE_CONNECTED): return true
            // The client came and went.
            case DWORD(ERROR_NO_DATA), DWORD(ERROR_BROKEN_PIPE): DisconnectNamedPipe(handle)
            default: return false
            }
        }
        return false
    }

    /// Reads exactly `count` bytes.
    func read(_ count: Int) -> Data? {
        var data = Data()
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: max(1, min(count, 65_536)))
        defer { buffer.deallocate() }
        while data.count < count {
            let wanted = DWORD(min(count - data.count, 65_536))
            guard let moved = perform({ ReadFile(handle, buffer, wanted, nil, $0) }), moved > 0 else { return nil }
            data.append(buffer, count: moved)
        }
        return data
    }

    func write(_ data: Data) -> Bool {
        data.withUnsafeBytes { bytes in
            var position = 0
            while position < bytes.count {
                let count = DWORD(min(bytes.count - position, 1 << 20))
                guard let moved = perform({ WriteFile(handle, bytes.baseAddress! + position, count, nil, $0) }), moved > 0 else {
                    return false
                }
                position += moved
            }
            return true
        }
    }

    /// Waits until the other end is closed or, if that comes first, `event` is
    /// set, which it returns.
    @discardableResult
    func waitForClose(or event: PipeEvent? = nil) -> Bool {
        let byte = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        // Freed after the read, which is over once `operation` is gone.
        defer { byte.deallocate() }
        let operation = Operation(on: handle) { ReadFile(handle, byte, 1, nil, $0) }
        return withExtendedLifetime(operation) {
            guard operation.isPending else { return false }
            return Self.wait(for: [operation.done, cancel] + (event.map { [$0] } ?? [])) == 2
        }
    }
}

// MARK: - Names and access

internal enum MessagePipe {
    /// The pipe a port of this name has, or nil if a name is too long for one.
    ///
    /// Windows does not tell a pipe's name in capitals from one without, and
    /// a port's name is told apart, so capitals are marked. What a pipe's name
    /// cannot hold, or could be mistaken for a mark, is written in numbers.
    static func path(for name: String) -> String? {
        var session: DWORD = 0
        guard let user, ProcessIdToSessionId(GetCurrentProcessId(), &session) else { return nil }
        var escaped = ""
        for byte in name.utf8 {
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "0")...UInt8(ascii: "9"),
                UInt8(ascii: "."), UInt8(ascii: "-"), UInt8(ascii: "_"):
                escaped.unicodeScalars.append(Unicode.Scalar(byte))
            case UInt8(ascii: "A")...UInt8(ascii: "Z"):
                escaped += "^"
                escaped.unicodeScalars.append(Unicode.Scalar(byte + 32))
            default:
                escaped += "%" + (byte < 16 ? "0" : "") + String(byte, radix: 16)
            }
        }
        let path = #"\\.\pipe\WSU.CFMessagePort.\#(user).\#(session).\#(escaped)"#
        return path.utf16.count <= 256 ? path : nil
    }

    /// The user the process runs as, as a security identifier.
    static let user: String? = {
        var token: HANDLE?
        guard OpenProcessToken(GetCurrentProcess(), DWORD(TOKEN_QUERY), &token), let token else { return nil }
        defer { CloseHandle(token) }
        var size: DWORD = 0
        GetTokenInformation(token, TokenUser, nil, 0, &size)
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: max(Int(size), 1), alignment: 16)
        defer { buffer.deallocate() }
        guard GetTokenInformation(token, TokenUser, buffer, size, &size) else { return nil }
        return text(of: buffer.assumingMemoryBound(to: TOKEN_USER.self).pointee.User.Sid)
    }()

    private static func text(of identifier: PSID?) -> String? {
        var text: LPWSTR?
        guard let identifier, ConvertSidToStringSidW(identifier, &text), let text else { return nil }
        defer { LocalFree(text) }
        return String(decodingCString: text, as: UTF16.self)
    }

    /// Makes an end for a server, or nil if the name is taken (for the first
    /// one) or the system refuses.
    static func makeServer(_ path: String, isFirst: Bool, cancel: PipeEvent) -> PipeEnd? {
        guard let user else { return nil }
        var descriptor: PSECURITY_DESCRIPTOR?
        let list = "O:\(user)D:P(A;;GA;;;\(user))(A;;GA;;;SY)"
        let made = list.withCString(encodedAs: UTF16.self) {
            ConvertStringSecurityDescriptorToSecurityDescriptorW($0, DWORD(SDDL_REVISION_1), &descriptor, nil)
        }
        guard made, let descriptor else { return nil }
        defer { LocalFree(descriptor) }
        var attributes = SECURITY_ATTRIBUTES(
            nLength: DWORD(MemoryLayout<SECURITY_ATTRIBUTES>.size), lpSecurityDescriptor: descriptor, bInheritHandle: false)
        let handle = path.withCString(encodedAs: UTF16.self) {
            CreateNamedPipeW(
                $0,
                DWORD(PIPE_ACCESS_DUPLEX) | DWORD(FILE_FLAG_OVERLAPPED) | (isFirst ? DWORD(FILE_FLAG_FIRST_PIPE_INSTANCE) : 0),
                DWORD(PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT | PIPE_REJECT_REMOTE_CLIENTS),
                DWORD(PIPE_UNLIMITED_INSTANCES), 65_536, 65_536, 0, &attributes)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { return nil }
        return PipeEnd(handle, cancel: cancel, isServer: true)
    }

    /// Connects to the pipe of another port. Nil if nobody serves it, if it is
    /// not this user's, or once `cancel` is set.
    static func connect(_ path: String, cancel: PipeEvent) -> PipeEnd? {
        path.withCString(encodedAs: UTF16.self) { path in
            while !cancel.isSet {
                // The server learns who the client is, and can do nothing in its name.
                let handle = CreateFileW(
                    path, DWORD(GENERIC_READ) | DWORD(GENERIC_WRITE), 0, nil, DWORD(OPEN_EXISTING),
                    DWORD(FILE_FLAG_OVERLAPPED) | DWORD(SECURITY_SQOS_PRESENT) | DWORD(SecurityIdentification.rawValue) << 16, nil)
                if let handle, handle != INVALID_HANDLE_VALUE {
                    let end = PipeEnd(handle, cancel: cancel, isServer: false)
                    return isOwn(handle) ? end : nil
                }
                // The server has more clients than ends for the moment.
                guard GetLastError() == DWORD(ERROR_PIPE_BUSY) else { return nil }
                WaitNamedPipeW(path, 50)
            }
            return nil
        }
    }

    /// Whether somebody serves the pipe.
    static func isServed(_ path: String) -> Bool {
        connect(path, cancel: PipeEvent()) != nil
    }

    /// Whether a pipe was made by this user: another one's program could have
    /// taken the name first.
    private static func isOwn(_ handle: HANDLE) -> Bool {
        var owner: PSID?
        var descriptor: PSECURITY_DESCRIPTOR?
        guard GetSecurityInfo(
            handle, SE_KERNEL_OBJECT, DWORD(OWNER_SECURITY_INFORMATION), &owner, nil, nil, nil, &descriptor) == DWORD(ERROR_SUCCESS)
        else { return false }
        defer { LocalFree(descriptor) }
        return text(of: owner) == user
    }
}

// MARK: - The two sides

/// Serves the pipe of a local port. It holds nothing of the port, so that a
/// port nobody holds goes away.
internal final class MessageServer: @unchecked Sendable {
    /// A message that has arrived.
    final class Message: @unchecked Sendable {
        let id: Int32
        let data: Data?
        fileprivate let answered = PipeEvent()
        /// Set when the sender has been told, or has gone.
        fileprivate let isOver = PipeEvent()
        private let lock = NSLock()
        private var given: Data?
        fileprivate var answer: Data? { lock.withLock { given } }

        fileprivate init(id: Int32, data: Data?) {
            self.id = id
            self.data = data
        }

        /// Gives the sender its reply, if it wants one and still waits. The
        /// first reply counts.
        func reply(with data: Data?) {
            lock.withLock {
                guard !answered.isSet else { return }
                given = data
                answered.set()
            }
        }
    }

    private let path: String
    private let cancel = PipeEvent()
    private let threads = DispatchGroup()
    private let lock = NSLock()
    private var messages: [Message] = []
    /// Those the receiver has taken and not answered yet.
    private var taken: [Message] = []
    private var arrival: (() -> Void)?

    /// Nil if the name is taken.
    init?(path: String) {
        self.path = path
        guard let first = MessagePipe.makeServer(path, isFirst: true, cancel: cancel) else { return nil }
        run { server in server.listen(first) }
    }

    /// Runs `body` on a thread that `stop` waits for.
    private func run(_ body: @escaping @Sendable (MessageServer) -> Void) {
        threads.enter()
        let threads = threads
        Thread.detachNewThread { [self] in
            body(self)
            threads.leave()
        }
    }

    private func listen(_ first: PipeEnd) {
        var end: PipeEnd? = first
        defer { end?.close() }
        while let current = end, current.accept() {
            // The next end is there before this one is used, so that the name
            // is never gone.
            end = MessagePipe.makeServer(path, isFirst: false, cancel: cancel)
            if end == nil {
                // Out of something. Serve this client, and go on after it.
                serve(current)
                DisconnectNamedPipe(current.handle)
                end = current
            } else {
                run { server in
                    server.serve(current)
                    current.close()
                }
            }
        }
    }

    private func serve(_ client: PipeEnd) {
        guard let frame = MessageFrame.read(from: client), frame.kind == .message || frame.kind == .request else { return }
        let message = Message(id: frame.id, data: frame.data)
        defer { message.isOver.set() }
        let arrival: (() -> Void)? = lock.withLock {
            messages.append(message)
            return self.arrival
        }
        let isHeard = client.write(MessageFrame(kind: .received).bytes)
        arrival?()
        guard isHeard else { return }
        if frame.kind == .request {
            guard client.waitForClose(or: message.answered),
                  client.write(MessageFrame(kind: .reply, id: frame.id, data: message.answer).bytes)
            else { return }
        }
        // Closing this end takes back what the client has not read.
        client.waitForClose()
    }

    /// Has `arrival` called, on any thread, when there is a message.
    func onArrival(_ arrival: (() -> Void)?) {
        let isWaiting: Bool = lock.withLock {
            self.arrival = arrival
            return !messages.isEmpty
        }
        if isWaiting { arrival?() }
    }

    /// Takes the next message, and says whether there are more.
    func next() -> (message: Message, hasMore: Bool)? {
        lock.withLock {
            guard !messages.isEmpty else { return nil }
            let message = messages.removeFirst()
            taken.append(message)
            return (message, !messages.isEmpty)
        }
    }

    /// Answers a message `next` gave.
    func answer(_ message: Message, with data: Data?) {
        message.reply(with: data)
        lock.withLock { taken.removeAll { $0 === message } }
    }

    /// Gives up the name. It is free when this returns.
    func stop() {
        onArrival(nil)
        // A receiver that ends its port while it answers a message has the
        // message, so its sender is told so. The reply itself would be late.
        let taken = lock.withLock { self.taken }
        for message in taken { message.reply(with: nil) }
        for message in taken { _ = message.isOver.wait(milliseconds: 1000) }
        cancel.set()
        threads.wait()
        lock.withLock { messages = [] }
    }
}

/// One message on its way to a remote port, on a thread of its own: the sender
/// waits with a run loop, which cannot wait for a pipe.
internal final class MessageDelivery: @unchecked Sendable {
    enum Failure { case notThere, wentAway }

    /// Set when the port has the message, or it failed.
    let isTaken = PipeEvent()
    /// Set when the reply is there, if one is wanted, or it failed.
    let isFinished = PipeEvent()
    private let cancelled = PipeEvent()
    private let lock = NSLock()
    private var outcome: (failure: Failure?, reply: Data?) = (nil, nil)

    var failure: Failure? { lock.withLock { outcome.failure } }
    var reply: Data? { lock.withLock { outcome.reply } }

    init(_ frame: MessageFrame, to path: String) {
        Thread.detachNewThread { [self] in
            let (failure, reply) = deliver(frame, to: path)
            lock.withLock { outcome = (failure, reply) }
            isFinished.set()
            isTaken.set()
        }
    }

    private func deliver(_ frame: MessageFrame, to path: String) -> (Failure?, Data?) {
        guard let port = MessagePipe.connect(path, cancel: cancelled) else { return (.notThere, nil) }
        guard port.write(frame.bytes), MessageFrame.read(from: port)?.kind == .received else { return (.wentAway, nil) }
        guard frame.kind == .request else { return (nil, nil) }
        isTaken.set()
        guard let reply = MessageFrame.read(from: port), reply.kind == .reply else { return (.wentAway, nil) }
        return (nil, reply.data)
    }

    /// Stops waiting. A message the port has stays with it.
    func cancel() { cancelled.set() }
}
