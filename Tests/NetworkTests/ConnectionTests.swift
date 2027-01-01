import Foundation
import WinSDK
@testable import WSUNetwork
import XCTest

/// `NWConnection` over Winsock, against peers written directly on Winsock.
final class ConnectionTests: XCTestCase {
    func testOutboundConnectionExchangesDataAndSeesTheServerEnd() throws {
        let (listening, port) = Raw.listening()
        defer { closesocket(listening) }
        let client = LoggedConnection(port: port)
        client.start()
        let peer = Raw.accept(listening)
        defer { closesocket(peer) }
        XCTAssertTrue(client.waitReady())

        XCTAssertNil(client.send(Data("ping".utf8)))
        XCTAssertEqual(Raw.receive(peer), Data("ping".utf8))
        Raw.send(peer, Data("pong".utf8))
        Raw.shutdownSending(peer)

        // The data and the end may come together or apart.
        var received = Data()
        var complete = false
        while !complete {
            let result = try XCTUnwrap(client.receive())
            XCTAssertNil(result.error)
            received.append(result.data ?? Data())
            complete = result.isComplete
        }
        XCTAssertEqual(received, Data("pong".utf8))

        // The client ends its side; the peer sees the end.
        XCTAssertNil(client.send(Data(), final: true))
        XCTAssertEqual(Raw.receive(peer), Data())
        client.cancelAndWait()
        XCTAssertEqual(client.states.all, [.preparing, .ready, .cancelled])
        XCTAssertEqual(client.callbacks.callbacksOffQueue, [])
    }

    func testReceiveWaitsForTheMinimumAndNeverReturnsMoreThanTheMaximum() throws {
        let server = try LoggedListener()
        XCTAssertEqual(server.startAndWait(), .ready)
        defer { server.cancelAndWait() }
        let client = try Raw.connected(to: server.port)
        defer { closesocket(client) }
        XCTAssertTrue(server.accepted.wait(count: 1))
        let connection = server.connections[0]

        // Five bytes do not satisfy a minimum of ten.
        let pending = Log<Received>()
        connection.receive(minimumIncompleteLength: 10, maximumLength: 20) { data, _, complete, error in
            pending.append(Received(data: data, isComplete: complete, error: error))
        }
        Raw.send(client, pattern(5))
        XCTAssertFalse(pending.wait(count: 1, timeout: 0.3), "A receive waits for its minimum.")
        Raw.send(client, pattern(7, seed: 9))
        XCTAssertTrue(pending.wait(count: 1))
        XCTAssertEqual(pending.all[0].data, pattern(5) + pattern(7, seed: 9))
        XCTAssertEqual(pending.all[0].isComplete, false)

        // Fifty bytes come out at most twenty at a time.
        Raw.send(client, pattern(50))
        let logged = server.accepted.all[0]
        var collected = Data()
        while collected.count < 50 {
            let chunk = try XCTUnwrap(logged.receive(minimum: 1, maximum: 20)?.data)
            XCTAssertLessThanOrEqual(chunk.count, 20)
            collected.append(chunk)
        }
        XCTAssertEqual(collected, pattern(50))

        // At the end of the stream, what is left comes with isComplete and no error.
        Raw.send(client, pattern(3))
        Raw.shutdownSending(client)
        let last = try XCTUnwrap(logged.receive(minimum: 10, maximum: 20))
        XCTAssertEqual(last.data, pattern(3))
        XCTAssertTrue(last.isComplete)
        XCTAssertNil(last.error)
        let after = try XCTUnwrap(logged.receive(minimum: 1, maximum: 20))
        XCTAssertNil(after.data)
        XCTAssertTrue(after.isComplete)
        XCTAssertNil(after.error)
        connection.cancel()
    }

    func testReceiveMessageGetsTheWholeStream() throws {
        let server = try LoggedListener()
        XCTAssertEqual(server.startAndWait(), .ready)
        defer { server.cancelAndWait() }
        let client = try Raw.connected(to: server.port)
        defer { closesocket(client) }
        XCTAssertTrue(server.accepted.wait(count: 1))
        let message = Log<Received>()
        server.connections[0].receiveMessage { data, _, complete, error in
            message.append(Received(data: data, isComplete: complete, error: error))
        }
        Raw.send(client, pattern(100_000))
        XCTAssertFalse(message.wait(count: 1, timeout: 0.2))
        Raw.shutdownSending(client)
        XCTAssertTrue(message.wait(count: 1))
        XCTAssertEqual(message.all[0].data, pattern(100_000))
        XCTAssertTrue(message.all[0].isComplete)
        server.connections[0].cancel()
    }

    func testSendsCompleteInOrderAndALargeSendReachesASlowReaderIntact() throws {
        let (listening, port) = Raw.listening()
        defer { closesocket(listening) }
        let client = LoggedConnection(port: port)
        // Sends queued before the connection is ready go out once it is.
        let order = Log<Int>()
        let errors = Log<NWError>()
        let small = (0..<20).map { pattern(100 + $0, seed: UInt32($0)) }
        let large = pattern(8 * 1024 * 1024, seed: 99)
        let expected = small.reduce(Data(), +) + large
        for (index, chunk) in small.enumerated() {
            client.connection.send(content: chunk, completion: .contentProcessed { error in
                if let error { errors.append(error) }
                order.append(index)
            })
        }
        client.connection.send(content: large, completion: .contentProcessed { error in
            if let error { errors.append(error) }
            order.append(20)
        })
        client.connection.send(content: nil as Data?, contentContext: .finalMessage, isComplete: true,
                               completion: .contentProcessed { error in
                                   if let error { errors.append(error) }
                                   order.append(21)
                               })
        client.start()
        let peer = Raw.accept(listening)
        defer { closesocket(peer) }

        // A slow reader: small reads with pauses, so the sender must wait for room.
        var received = Data()
        var reads = 0
        while true {
            let chunk = try XCTUnwrap(Raw.receive(peer, maximum: 16 * 1024))
            if chunk.isEmpty { break }
            received.append(chunk)
            reads += 1
            if reads % 16 == 0 { Thread.sleep(forTimeInterval: 0.001) }
        }
        XCTAssertEqual(received.count, expected.count)
        XCTAssertTrue(received == expected, "The bytes arrive intact and in order.")
        XCTAssertTrue(order.wait(count: 22))
        XCTAssertEqual(order.all, Array(0...21), "Sends complete in the order they were made.")
        XCTAssertEqual(errors.all, [])
        client.cancelAndWait()
    }

    /// An app ends a connection whose peer has stopped reading by the send
    /// that does not complete (LAD's loopback server gives a response's part
    /// a time to be taken). A Mac reports a send as processed when its stack
    /// has taken it, which for more than the socket buffers hold is when the
    /// peer has read.
    func testASendIsNotProcessedWhileThePeerReadsNothingOfIt() throws {
        let (listening, port) = Raw.listening()
        defer { closesocket(listening) }
        let client = LoggedConnection(port: port)
        client.start()
        let peer = Raw.accept(listening)
        defer { closesocket(peer) }
        XCTAssertTrue(client.waitReady())
        let done = Log<String>()
        let large = pattern(24 * 1024 * 1024, seed: 7)
        client.connection.send(content: large, completion: .contentProcessed { error in
            done.append(error.map { "\($0)" } ?? "processed")
        })
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(done.all, [], "The send was reported as processed while the peer had read nothing.")

        // Once the peer reads, it is.
        var received = 0
        while received < large.count {
            let chunk = try XCTUnwrap(Raw.receive(peer, maximum: 1 << 20))
            if chunk.isEmpty { break }
            received += chunk.count
        }
        XCTAssertEqual(received, large.count)
        XCTAssertTrue(done.wait(count: 1))
        XCTAssertEqual(done.all, ["processed"])
        client.cancelAndWait()
    }

    /// Once a peer has finished sending, Winsock reports a hang-up on every
    /// wait. A large send to such a peer must still finish, and an idle
    /// connection in that state must not keep the I/O thread busy.
    func testAPeerThatHasFinishedSendingStillReceivesAndCostsNothingWhileIdle() throws {
        let server = try LoggedListener()
        XCTAssertEqual(server.startAndWait(), .ready)
        defer { server.cancelAndWait() }
        let client = try Raw.connected(to: server.port)
        defer { closesocket(client) }
        XCTAssertTrue(server.accepted.wait(count: 1))
        let accepted = server.accepted.all[0]
        XCTAssertTrue(accepted.waitReady())
        Raw.shutdownSending(client)
        Thread.sleep(forTimeInterval: 0.1)

        // Idle, with the peer's end not yet read: no work for a second.
        let before = Raw.processorTime
        Thread.sleep(forTimeInterval: 1)
        XCTAssertLessThan(Raw.processorTime - before, 0.3, "The I/O thread spins on a hung-up connection.")

        let end = try XCTUnwrap(accepted.receive())
        XCTAssertTrue(end.isComplete)
        // Winsock takes a couple of large sends whole; the rest wait for room.
        let large = pattern(32 * 1024 * 1024, seed: 5)
        let chunk = 4 * 1024 * 1024
        for start in stride(from: 0, to: large.count, by: chunk) {
            accepted.connection.send(content: large[start..<(start + chunk)], completion: .idempotent)
        }
        let sent = Log<NWError?>()
        accepted.connection.send(content: nil as Data?, contentContext: .finalMessage, isComplete: true,
                                 completion: .contentProcessed { sent.append($0) })
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(sent.all.count, 0, "The sends wait for the reader.")
        let received = Raw.receiveAll(client)
        XCTAssertEqual(received?.count, large.count)
        XCTAssertTrue(received == large)
        XCTAssertTrue(sent.wait(count: 1))
        XCTAssertEqual(sent.all, [nil])
        accepted.cancelAndWait()
    }

    func testCancellingCompletesPendingReceivesAndSendsThenReportsCancelled() throws {
        let (listening, port) = Raw.listening()
        defer { closesocket(listening) }
        let events = Log<String>()
        let connection = NWConnection(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        let callbacks = CallbackQueue()
        connection.stateUpdateHandler = { state in events.append("state \(state)") }
        connection.start(queue: callbacks.queue)
        let peer = Raw.accept(listening)
        defer { closesocket(peer) }
        XCTAssertTrue(events.wait { $0.contains("state ready") })

        connection.receive(minimumIncompleteLength: 1, maximumLength: 10) { data, _, complete, error in
            events.append("receive \(data?.count ?? -1) \(complete) \(error.map { "\($0)" } ?? "nil")")
        }
        // Winsock takes the whole of a send, however large, while its buffer
        // has room, so it takes several of these before the rest must wait
        // for a peer that never reads.
        let sends = 16
        for index in 0..<sends {
            connection.send(content: Data(count: 4 * 1024 * 1024), completion: .contentProcessed { error in
                events.append("send \(index) \(error.map { "\($0)" } ?? "nil")")
            })
        }
        Thread.sleep(forTimeInterval: 0.3)
        let processed = events.all.count - 2
        XCTAssertEqual(events.all, ["state preparing", "state ready"] + (0..<processed).map { "send \($0) nil" })
        XCTAssertLessThan(processed, sends, "Some sends are still waiting.")
        connection.cancel()
        connection.cancel()
        XCTAssertTrue(events.wait { $0.last == "state cancelled" })
        Thread.sleep(forTimeInterval: 0.1)
        let cancelled = "\(NWError.cancelled)"
        XCTAssertEqual(events.all, ["state preparing", "state ready"] + (0..<processed).map { "send \($0) nil" }
                           + ["receive -1 false \(cancelled)"] + (processed..<sends).map { "send \($0) \(cancelled)" }
                           + ["state cancelled"])

        // Calls after the cancel complete at once with the same error.
        let late = Log<NWError?>()
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, _, error in late.append(error) }
        connection.send(content: Data([1]), completion: .contentProcessed { late.append($0) })
        XCTAssertTrue(late.wait(count: 2))
        XCTAssertEqual(late.all, [.cancelled, .cancelled])
    }

    func testCancelFromInsideCallbacks() throws {
        let server = try LoggedListener()
        XCTAssertEqual(server.startAndWait(), .ready)
        defer { server.cancelAndWait() }

        // Cancelled from its own state handler, as soon as it is ready.
        let first = NWConnection(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: server.port)!, using: .tcp)
        let firstStates = Log<NWConnection.State>()
        first.stateUpdateHandler = { state in
            firstStates.append(state)
            if state == .ready { first.cancel() }
        }
        first.start(queue: CallbackQueue().queue)
        XCTAssertTrue(firstStates.wait { $0.last == .cancelled })
        XCTAssertEqual(firstStates.all, [.preparing, .ready, .cancelled])

        // Cancelled from a receive completion.
        let second = LoggedConnection(port: server.port)
        second.start()
        XCTAssertTrue(second.waitReady())
        XCTAssertTrue(server.accepted.wait(count: 2))
        let done = Log<NWError?>()
        second.connection.receive(minimumIncompleteLength: 1, maximumLength: 10) { _, _, _, error in
            second.connection.cancel()
            done.append(error)
        }
        server.connections[1].send(content: Data("x".utf8), completion: .idempotent)
        XCTAssertTrue(second.states.wait { $0.last == .cancelled })
        XCTAssertEqual(done.all, [nil])
        XCTAssertEqual(second.states.all, [.preparing, .ready, .cancelled])
        server.connections.forEach { $0.cancel() }
    }

    func testForceCancelResetsThePeer() throws {
        let (listening, port) = Raw.listening()
        defer { closesocket(listening) }
        let client = LoggedConnection(port: port)
        client.start()
        let peer = Raw.accept(listening)
        defer { closesocket(peer) }
        XCTAssertTrue(client.waitReady())
        client.connection.forceCancel()
        XCTAssertTrue(client.states.wait { $0.last == .cancelled })
        XCTAssertNil(Raw.receive(peer))
        XCTAssertEqual(WSAGetLastError(), WSAECONNRESET)
    }

    func testAPeerResetFailsTheConnection() throws {
        let (listening, port) = Raw.listening()
        defer { closesocket(listening) }
        let client = LoggedConnection(port: port)
        client.start()
        let peer = Raw.accept(listening)
        XCTAssertTrue(client.waitReady())
        Winsock.closeAbortively(peer)
        // Nothing is pending, but the reset is still noticed.
        XCTAssertTrue(client.states.wait { $0.count == 3 })
        XCTAssertEqual(client.states.all, [.preparing, .ready, .failed(NWError(posixName: .ECONNRESET))])
        let after = try XCTUnwrap(client.receive())
        XCTAssertEqual(after.error, NWError(posixName: .ECONNRESET))
        client.cancelAndWait()
        XCTAssertEqual(client.states.all.last, .cancelled)
    }

    func testAConnectionNobodyHoldsIsClosed() throws {
        let (listening, port) = Raw.listening()
        defer { closesocket(listening) }
        var client: LoggedConnection? = LoggedConnection(port: port)
        client?.start()
        let peer = Raw.accept(listening)
        defer { closesocket(peer) }
        XCTAssertEqual(client?.waitReady(), true)
        client = nil
        XCTAssertEqual(Raw.receive(peer), Data(), "Dropping a started connection closes its socket.")
    }

    func testARefusedConnectionWaitsAsApplesDoes() throws {
        // A port that was free a moment ago.
        let (listening, port) = Raw.listening()
        closesocket(listening)
        let client = LoggedConnection(port: port)
        client.start()
        XCTAssertTrue(client.states.wait(timeout: 15) { $0.count == 2 })
        XCTAssertEqual(client.states.all, [.preparing, .waiting(NWError(posixName: .ECONNREFUSED))])
        let receive = Log<NWError?>()
        client.connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, _, error in receive.append(error) }
        client.cancelAndWait()
        XCTAssertTrue(receive.wait(count: 1))
        XCTAssertEqual(receive.all, [.cancelled])
        XCTAssertEqual(client.states.all.last, .cancelled)
    }

    func testANameIsResolvedAndIPv6Works() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv6(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        let states = Log<NWListener.State>()
        let connections = Log<NWConnection>()
        let callbacks = CallbackQueue()
        listener.stateUpdateHandler = { states.append($0) }
        listener.newConnectionHandler = { connection in
            connection.start(queue: callbacks.queue)
            connection.send(content: Data("v6".utf8), contentContext: .finalMessage, completion: .idempotent)
            connections.append(connection)
        }
        listener.start(queue: callbacks.queue)
        XCTAssertTrue(states.wait(count: 1))
        XCTAssertEqual(states.all, [.ready])
        let port = try XCTUnwrap(listener.port)
        XCTAssertEqual(Winsock.localAddress(try XCTUnwrap(listener.core.currentSocket))?.host, .ipv6(.loopback))

        let client = LoggedConnection(NWConnection(host: "localhost", port: port, using: .tcp))
        client.start()
        XCTAssertTrue(client.waitReady())
        var received = Data()
        while received.count < 2 {
            received.append(try XCTUnwrap(client.receive()?.data))
        }
        XCTAssertEqual(received, Data("v6".utf8))
        XCTAssertTrue(connections.wait(count: 1))
        XCTAssertEqual(connections.all[0].endpoint, .hostPort(
            host: .ipv6(.loopback), port: NWEndpoint.Port(rawValue: Winsock.localAddress(client.connection.core.currentSocket!)!.port)!))
        client.cancelAndWait()
        connections.all[0].cancel()
        listener.cancel()
        XCTAssertTrue(states.wait { $0.last == .cancelled })

        let nowhere = LoggedConnection(NWConnection(host: "nonexistent.invalid", port: 80, using: .tcp))
        nowhere.start()
        XCTAssertTrue(nowhere.states.wait(timeout: 30) { $0.count == 2 })
        XCTAssertEqual(nowhere.states.all, [.preparing, .waiting(.dns(Resolver.noSuchRecord))])
        nowhere.cancelAndWait()
    }

    func testNoHandlesAreLeftAfterAThousandConnections() throws {
        let server = try LoggedListener { connection, queue in
            connection.start(queue: queue)
            connection.send(content: Data([42]), contentContext: .finalMessage, completion: .contentProcessed { _ in
                connection.cancel()
            })
        }
        XCTAssertEqual(server.startAndWait(), .ready)
        let port = NWEndpoint.Port(rawValue: server.port)!
        let callbacks = CallbackQueue()

        func round() {
            let connection = NWConnection(host: .ipv4(.loopback), port: port, using: .tcp)
            let done = Log<Bool>()
            connection.stateUpdateHandler = { state in if state == .cancelled { done.append(true) } }
            connection.start(queue: callbacks.queue)
            connection.receive(minimumIncompleteLength: 2, maximumLength: 2) { data, _, complete, _ in
                XCTAssertEqual(data, Data([42]))
                XCTAssertTrue(complete)
                connection.cancel()
            }
            XCTAssertTrue(done.wait(count: 1))
        }

        // The I/O thread, the queues' threads and Winsock's own handles exist after the first rounds.
        for _ in 0..<20 { round() }
        Thread.sleep(forTimeInterval: 0.5)
        let before = Raw.handleCount
        for _ in 0..<1000 { round() }
        XCTAssertTrue(server.accepted.wait(count: 1020))
        server.accepted.removeAllForTesting()
        // Dispatch's worker threads can hold more handles after the rounds,
        // more of them on a loaded machine (`swift test --parallel`), and let
        // them go when they end, idle a few seconds. A connection's would stay.
        let deadline = Date().addingTimeInterval(15)
        var after = Raw.handleCount
        while after - before >= 20, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.25)
            after = Raw.handleCount
        }
        print("Process handles before 1000 connections: \(before), after: \(after)")
        XCTAssertLessThan(after - before, 20, "Handles before: \(before), after: \(after).")
        server.cancelAndWait()
    }
}
