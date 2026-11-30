import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import WinSDK
@testable import WSUNetwork
import XCTest

/// A small HTTP server built on the module the way LAD's `LoopbackHTTPServer`
/// is: main-queue callbacks hopping to the main actor, one request per
/// connection, the response sent and the connection cancelled once it is
/// processed. Requests come from `URLSession`, which is how an agent talks to LAD.
@MainActor
private final class MiniHTTPServer {
    private var listener: NWListener?
    private var startup: CheckedContinuation<UInt16, Error>?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private let respond: (String, Data) -> Data
    private(set) var port: UInt16?

    init(respond: @escaping (String, Data) -> Data) {
        self.respond = respond
    }

    func start(port requestedPort: UInt16 = 0) async throws -> UInt16 {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: requestedPort)!)
        parameters.allowLocalEndpointReuse = false
        let listener = try NWListener(using: parameters)
        self.listener = listener
        listener.newConnectionHandler = { [weak self, weak listener] connection in
            Task { @MainActor in
                guard let self, let listener, self.listener === listener else { connection.cancel(); return }
                self.accept(connection)
            }
        }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            Task { @MainActor in
                guard let self, let listener, self.listener === listener else { return }
                switch state {
                case .ready:
                    self.port = listener.port?.rawValue
                    self.startup?.resume(returning: listener.port!.rawValue)
                    self.startup = nil
                case .failed(let error), .waiting(let error):
                    self.startup?.resume(throwing: error)
                    self.startup = nil
                    self.stop()
                case .cancelled: self.stop()
                default: break
                }
            }
        }
        return try await withCheckedThrowingContinuation { continuation in
            startup = continuation
            listener.start(queue: .main)
        }
    }

    func stop() {
        let old = listener
        listener = nil
        port = nil
        old?.cancel()
        for connection in connections.values { connection.cancel() }
        connections.removeAll()
    }

    private func accept(_ connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        connections[id] = connection
        connection.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                switch state {
                case .failed, .cancelled: self?.connections.removeValue(forKey: id)
                default: break
                }
            }
        }
        connection.start(queue: .main)
        receive(connection, buffered: Data())
    }

    private func receive(_ connection: NWConnection, buffered: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, complete, error in
            Task { @MainActor in
                guard let self else { connection.cancel(); return }
                var buffered = buffered
                if let data { buffered.append(data) }
                guard let separator = buffered.range(of: Data("\r\n\r\n".utf8)) else {
                    if complete || error != nil { connection.cancel() } else { self.receive(connection, buffered: buffered) }
                    return
                }
                let head = String(decoding: buffered[..<separator.lowerBound], as: UTF8.self)
                let length = head.components(separatedBy: "\r\n").lazy
                    .compactMap { line -> Int? in
                        let parts = line.split(separator: ":", maxSplits: 1)
                        guard parts.count == 2, parts[0].lowercased() == "content-length" else { return nil }
                        return Int(parts[1].trimmingCharacters(in: .whitespaces))
                    }.first ?? 0
                let body = buffered[separator.upperBound...]
                guard body.count >= length else {
                    if complete || error != nil { connection.cancel() } else { self.receive(connection, buffered: buffered) }
                    return
                }
                let payload = self.respond(head.components(separatedBy: "\r\n")[0], Data(body))
                var response = Data("HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: \(payload.count)\r\nContent-Type: application/octet-stream\r\n\r\n".utf8)
                response.append(payload)
                // A pipelined request or the end of the stream closes the connection.
                connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, _, _ in
                    Task { @MainActor in connection.cancel() }
                }
                connection.send(content: response, completion: .contentProcessed { _ in
                    Task { @MainActor in connection.cancel() }
                })
            }
        }
    }
}

final class HTTPExchangeTests: XCTestCase {
    @MainActor
    func testURLSessionRequestIsAnsweredAndTheServerStops() async throws {
        let binary = Data([0, 255, 13, 10, 42]) + pattern(100_000)
        var requestLines: [String] = []
        let server = MiniHTTPServer { line, body in
            requestLines.append(line)
            return body
        }
        let port = try await server.start()
        XCTAssertEqual(server.port, port)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/mcp")!)
        request.httpMethod = "POST"
        request.httpBody = binary
        request.timeoutInterval = 10
        let (data, response) = try await session.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(data, binary)
        XCTAssertEqual(requestLines, ["POST /mcp HTTP/1.1"])

        // Several at once.
        try await withThrowingTaskGroup(of: Data.self) { group in
            for index in 0..<8 {
                group.addTask {
                    var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/\(index)")!)
                    request.httpMethod = "POST"
                    request.httpBody = Data("request \(index)".utf8)
                    request.timeoutInterval = 10
                    return try await session.data(for: request).0
                }
            }
            var answers: [String] = []
            for try await answer in group { answers.append(String(decoding: answer, as: UTF8.self)) }
            XCTAssertEqual(answers.sorted(), (0..<8).map { "request \($0)" }.sorted())
        }

        server.stop()
        XCTAssertNil(server.port)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(Raw.probe(Raw.address(port)), WSAECONNREFUSED, "Stopping the server closes its listener.")
        // URLSession on Windows does not hear that a connection was refused
        // and waits out the request's timeout instead, so keep that short.
        request.timeoutInterval = 2
        do {
            _ = try await session.data(for: request)
            XCTFail("Stopping the server must close its listener.")
        } catch {}
    }

    @MainActor
    func testAConflictingServerFailsToStartPromptly() async throws {
        let server = MiniHTTPServer { _, body in body }
        let port = try await server.start()
        defer { server.stop() }
        let conflict = MiniHTTPServer { _, body in body }
        do {
            _ = try await conflict.start(port: port)
            XCTFail("Another listener must not share the port.")
        } catch {
            XCTAssertEqual(error as? NWError, NWError.posix(.EBUSY), "EADDRINUSE, as the C runtime's codes allow.")
        }
        XCTAssertNil(conflict.port)
    }
}
