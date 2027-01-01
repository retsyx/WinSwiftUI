import FoundationCompat
@testable import WSUNetwork
import XCTest

/// A server on the loopback interface that answers each request with the
/// headers of a stream and then sends what the test tells it to.
@MainActor
private final class StreamServer {
    private var listener: NWListener?
    private var startup: CheckedContinuation<UInt16, Error>?
    private(set) var connection: NWConnection?
    private(set) var isClosedByClient = false
    /// The request, as it came.
    private(set) var heard = ""
    /// The request has been heard and the head sent: what is sent from now
    /// on is the response's body.
    private(set) var hasAnswered = false
    var head = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n"

    func start() async throws -> URL {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: 0)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        listener.newConnectionHandler = { connection in
            Task { @MainActor in self.accept(connection) }
        }
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            startup = continuation
            listener.stateUpdateHandler = { state in
                Task { @MainActor in
                    switch state {
                    case .ready: self.startup?.resume(returning: self.listener!.port!.rawValue)
                    case .failed(let error), .waiting(let error): self.startup?.resume(throwing: error)
                    default: return
                    }
                    self.startup = nil
                }
            }
            listener.start(queue: .main)
        }
        return URL(string: "http://127.0.0.1:\(port)/events")!
    }

    private func accept(_ connection: NWConnection) {
        self.connection = connection
        connection.start(queue: .main)
        hear(connection, Data())
    }

    /// Answers when the request's head is complete, and then listens for
    /// the client to close.
    private func hear(_ connection: NWConnection, _ heard: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, complete, error in
            Task { @MainActor in
                if complete || error != nil {
                    self.isClosedByClient = true
                    return
                }
                let answered = heard.range(of: Data("\r\n\r\n".utf8)) != nil
                let all = heard + (data ?? Data())
                self.heard = String(decoding: all, as: UTF8.self)
                if !answered, all.range(of: Data("\r\n\r\n".utf8)) != nil {
                    self.send(self.head)
                    self.hasAnswered = true
                }
                self.hear(connection, all)
            }
        }
    }

    func send(_ text: String) { connection?.send(content: Data(text.utf8), completion: .contentProcessed { _ in }) }
    /// Sends the last of the response and then closes; a send still pending
    /// when a connection is cancelled is dropped.
    func finish(_ text: String) {
        guard let connection else { return }
        connection.send(content: Data(text.utf8), completion: .contentProcessed { _ in connection.cancel() })
    }

    func stop() {
        connection?.cancel()
        listener?.cancel()
    }
}

/// Counts what the caller's delegate is told, and refuses redirections.
private final class CompletionLog: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var counted = 0
    private var heard: [URLSession] = []
    private var targets: [String] = []
    var completions: Int { lock.withLock { counted } }
    var sessions: [URLSession] { lock.withLock { heard } }
    var redirections: [String] { lock.withLock { targets } }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        lock.withLock {
            counted += 1
            heard.append(session)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        lock.withLock {
            targets.append(request.url?.path ?? "")
            heard.append(session)
        }
        completionHandler(nil)
    }
}

final class URLSessionBytesTests: XCTestCase {
    @MainActor
    private func wait(_ what: String, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition() {
            guard ContinuousClock.now < deadline else { return XCTFail("Timed out: \(what)") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    @MainActor
    private func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        return URLSession(configuration: configuration)
    }

    /// Each line is read while the response is still open.
    @MainActor
    func testLinesArriveWhileTheResponseStaysOpen() async throws {
        let server = StreamServer()
        let url = try await server.start()
        let session = makeSession()
        defer { server.stop(); session.invalidateAndCancel() }
        let log = CompletionLog()

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = Data("{}".utf8)
        let (bytes, response) = try await session.bytes(for: request, delegate: log)
        XCTAssertEqual((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type"), "text/event-stream")
        XCTAssertEqual(bytes.task.originalRequest?.url, url)

        var lines = bytes.lines.makeAsyncIterator()
        for number in 1...3 {
            server.send("data: \(number)\r\n\r\n")
            let line = try await lines.next()
            XCTAssertEqual(line, "data: \(number)")
        }
        // In pieces, one of them inside a character.
        server.connection?.send(content: Data([0x64, 0xC3]), completion: .contentProcessed { _ in })
        try await Task.sleep(for: .milliseconds(30))
        server.connection?.send(content: Data([0xA9, 0x0A]), completion: .contentProcessed { _ in })
        let split = try await lines.next()
        XCTAssertEqual(split, "d\u{E9}")
        XCTAssertEqual(log.completions, 0)

        server.finish("last")
        let last = try await lines.next()
        XCTAssertEqual(last, "last")
        let end = try await lines.next()
        XCTAssertNil(end)
        try await wait("the caller's delegate hears of the end") { log.completions == 1 }
    }

    /// The caller's session gives the request its configuration, and its
    /// delegate decides about redirections.
    @MainActor
    func testTheRequestIsMadeAsItsSessionMakesOne() async throws {
        let server = StreamServer()
        server.head = "HTTP/1.1 302 Found\r\nLocation: /elsewhere\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        let url = try await server.start()
        let log = CompletionLog()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpAdditionalHeaders = ["X-Session": "caller"]
        let session = URLSession(configuration: configuration, delegate: log, delegateQueue: nil)
        defer { server.stop(); session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(from: url)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 302, "the redirection was refused")
        for try await _ in bytes {}
        XCTAssertEqual(log.redirections, ["/elsewhere"])
        XCTAssertTrue(server.heard.contains("X-Session: caller"), server.heard)
        try await wait("the session's delegate hears of the end") { log.completions == 1 }
        XCTAssertTrue(log.sessions.allSatisfy { $0 === session }, "it hears of its own session")
    }

    @MainActor
    func testCancellingTheReaderCancelsTheRequest() async throws {
        let server = StreamServer()
        let url = try await server.start()
        let session = makeSession()
        defer { server.stop(); session.invalidateAndCancel() }
        let (started, start) = AsyncStream.makeStream(of: Void.self)
        let work = Task {
            defer { start.finish() }
            let (bytes, _) = try await session.bytes(from: url)
            for try await _ in bytes.lines { start.yield() }
        }
        try await wait("an answer") { server.hasAnswered }
        server.send("one\n")
        var signals = started.makeAsyncIterator()
        let signal: Void? = await signals.next()
        XCTAssertNotNil(signal, "the request ended before its first line")
        XCTAssertFalse(server.isClosedByClient)
        work.cancel()
        do {
            try await work.value
            XCTFail("A cancelled reader throws.")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .cancelled)
        }
        try await wait("the connection closes") { server.isClosedByClient }
    }

    /// Cancelled before any response has come.
    @MainActor
    func testCancellingTheWaitForTheResponse() async throws {
        let server = StreamServer()
        server.head = ""
        let url = try await server.start()
        let session = makeSession()
        defer { server.stop(); session.invalidateAndCancel() }
        let work = Task { try await session.bytes(from: url).1 }
        try await wait("a connection") { server.connection != nil }
        work.cancel()
        do {
            _ = try await work.value
            XCTFail("A cancelled request throws.")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .cancelled)
        }
        try await wait("the connection closes") { server.isClosedByClient }
    }

    /// The request is one of its session's: invalidating that cancels it.
    @MainActor
    func testInvalidatingTheSessionCancelsTheRequest() async throws {
        let server = StreamServer()
        let url = try await server.start()
        let session = makeSession()
        defer { server.stop() }
        let (bytes, _) = try await session.bytes(from: url)
        session.invalidateAndCancel()
        do {
            for try await _ in bytes {}
            XCTFail("A cancelled request throws.")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .cancelled)
        }
        try await wait("the connection closes") { server.isClosedByClient }
    }

    /// Nothing can read the bytes any more, so the request goes too.
    @MainActor
    func testBytesNobodyReadsAreNotLoaded() async throws {
        let server = StreamServer()
        let url = try await server.start()
        let session = makeSession()
        defer { server.stop(); session.invalidateAndCancel() }
        do {
            let (bytes, _) = try await session.bytes(from: url)
            server.send("ab")
            for try await byte in bytes {
                XCTAssertEqual(byte, UInt8(ascii: "a"))
                break
            }
        }
        try await wait("the connection closes") { server.isClosedByClient }
    }

    /// Bytes given one at a time.
    private struct Bytes: AsyncSequence {
        typealias Element = UInt8
        typealias Failure = Never
        let bytes: [UInt8]
        struct AsyncIterator: AsyncIteratorProtocol {
            typealias Failure = Never
            var rest: ArraySlice<UInt8>
            mutating func next() async -> UInt8? { rest.popFirst() }
            mutating func next(isolation actor: isolated (any Actor)?) async -> UInt8? { rest.popFirst() }
        }
        func makeAsyncIterator() -> AsyncIterator { AsyncIterator(rest: bytes[...]) }
    }

    func testWhereLinesEnd() async {
        let text = "a\nb\r\nc\rd\u{85}e\u{2028}f\u{2029}g \u{E9}\u{2026}\n\n\r\n\r\rh"
        var lines: [String] = []
        for await line in Bytes(bytes: Array(text.utf8)).lines { lines.append(line) }
        XCTAssertEqual(lines, ["a", "b", "c", "d", "e", "f", "g \u{E9}\u{2026}", "h"])
        lines = []
        for await line in Bytes(bytes: Array("a\n".utf8)).lines { lines.append(line) }
        XCTAssertEqual(lines, ["a"])
    }
}
