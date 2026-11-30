import Foundation
import WinSDK
@testable import WSUNetwork
import XCTest

/// `NWListener` over Winsock. Every listener here binds the loopback address
/// on a port the system chooses, and every socket is closed.
final class ListenerTests: XCTestCase {
    func testListenerOnPortZeroExchangesDataBothWaysAndEachSideSeesTheOtherEnd() throws {
        let server = try LoggedListener()
        XCTAssertNil(server.listener.port)
        XCTAssertEqual(server.startAndWait(), .ready)
        let port = server.port
        XCTAssertNotEqual(port, 0, "A listener asked for port zero reports the port it got.")

        let client = try Raw.connected(to: port)
        defer { closesocket(client) }
        XCTAssertTrue(server.accepted.wait(count: 1))
        let accepted = server.accepted.all[0]
        XCTAssertEqual(accepted.connection.endpoint,
                       .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: Winsock.localAddress(client)!.port)!))

        Raw.send(client, Data("hello".utf8))
        XCTAssertEqual(accepted.receive()?.data, Data("hello".utf8))
        XCTAssertNil(accepted.send(Data("world".utf8)))
        XCTAssertEqual(Raw.receive(client), Data("world".utf8))

        // The client ends its side: the server's receive completes, with no error.
        Raw.shutdownSending(client)
        let end = accepted.receive()
        XCTAssertEqual(end?.isComplete, true)
        XCTAssertNil(end?.error)
        XCTAssertNil(end?.data)

        // The server ends its side with the final message: the client reads it, then the end.
        XCTAssertNil(accepted.send(Data("bye".utf8), final: true))
        XCTAssertEqual(Raw.receiveAll(client), Data("bye".utf8))

        accepted.cancelAndWait()
        server.cancelAndWait()
        XCTAssertEqual(accepted.states.all, [.preparing, .ready, .cancelled])
        XCTAssertEqual(server.states.all, [.ready, .cancelled])
        XCTAssertEqual(server.callbacks.callbacksOffQueue, [])
    }

    func testAListenerOnLoopbackBindsThatAddressAndNoOther() throws {
        let server = try LoggedListener()
        XCTAssertEqual(server.startAndWait(), .ready)
        defer { server.cancelAndWait() }
        let port = server.port

        let socket = try XCTUnwrap(server.listener.core.currentSocket)
        let bound = try XCTUnwrap(Winsock.localAddress(socket))
        XCTAssertEqual(bound.family, AF_INET)
        XCTAssertEqual(bound.host, .ipv4(.loopback))
        XCTAssertEqual(bound.port, port)

        XCTAssertEqual(Raw.probe(Raw.address(port)), 0, "The control: 127.0.0.1 takes connections.")
        var others = [Raw.address(port, ipv4: Data([127, 0, 0, 2])), SocketAddress(ipv6: IPv6Address.loopback.rawValue, port: port)]
        others += Raw.machineAddresses(port: port)
        XCTAssertGreaterThan(others.count, 2, "The machine has addresses besides loopback to try.")
        for address in others {
            let error = Raw.probe(address)
            print("Connecting to \(address.debugDescription) on the port of a listener bound to 127.0.0.1: Winsock error \(error)")
            XCTAssertNotEqual(error, 0, "\(address) reached a listener bound to 127.0.0.1.")
            XCTAssertEqual(error, WSAECONNREFUSED, "\(address)")
        }
    }

    func testNoOtherSocketCanBindTheListenersPortAndASecondListenerFailsAsOnMacOS() throws {
        let server = try LoggedListener()
        XCTAssertEqual(server.startAndWait(), .ready)
        defer { server.cancelAndWait() }
        let port = server.port

        // A socket that asks to share the port.
        let sharing = Raw.makeSocket()
        _ = Winsock.setOption(sharing, level: SOL_SOCKET, name: SO_REUSEADDR, value: 1)
        XCTAssertNotEqual(Raw.bind(sharing, to: Raw.address(port)), 0, "SO_REUSEADDR must not take an exclusive port.")
        closesocket(sharing)
        let plain = Raw.makeSocket()
        XCTAssertEqual(Raw.bind(plain, to: Raw.address(port)), WSAEADDRINUSE)
        closesocket(plain)

        // A second listener, as LAD would start one: failed with "address in
        // use", never waiting; then cancelled when cancelled.
        for reuse in [false, true] {
            let second = try LoggedListener(port: port, reuse: reuse)
            second.start()
            XCTAssertTrue(second.states.wait(count: 1))
            XCTAssertEqual(second.states.all, [.failed(NWError(posixName: .EADDRINUSE))], "reuse: \(reuse)")
            XCTAssertNil(second.listener.core.currentSocket)
            second.cancelAndWait()
            XCTAssertEqual(second.states.all, [.failed(NWError(posixName: .EADDRINUSE)), .cancelled])
        }

        // The first listener is untouched.
        let client = try Raw.connected(to: port)
        XCTAssertTrue(server.accepted.wait(count: 1))
        server.connections[0].cancel()
        closesocket(client)
    }

    /// LAD's own test: a listener on a chosen port serves a request, which
    /// the server closes first, stops, and starts again on the same port.
    func testAListenerRestartsOnItsPortAfterServingARequest() throws {
        let probe = try LoggedListener()
        XCTAssertEqual(probe.startAndWait(), .ready)
        let port = probe.port
        probe.cancelAndWait()

        let server = try LoggedListener(port: port) { connection, queue in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1024) { _, _, _, _ in
                connection.send(content: Data("bound".utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        XCTAssertEqual(server.startAndWait(), .ready)
        XCTAssertEqual(server.port, port)
        let client = try Raw.connected(to: port)
        Raw.send(client, Data("GET".utf8))
        XCTAssertEqual(Raw.receiveAll(client), Data("bound".utf8))
        closesocket(client)
        server.cancelAndWait()

        let restarted = try LoggedListener(port: port)
        XCTAssertEqual(restarted.startAndWait(), .ready, "The port is free again once the listener is cancelled.")
        XCTAssertEqual(restarted.port, port)
        restarted.cancelAndWait()
    }

    func testAListenerNobodyHoldsStopsListening() throws {
        var server: LoggedListener? = try LoggedListener()
        XCTAssertEqual(server?.startAndWait(), .ready)
        let port = try XCTUnwrap(server?.port)
        let states = try XCTUnwrap(server?.states)
        server = nil

        // Once the socket is closed the port can be taken exclusively.
        let deadline = Date(timeIntervalSinceNow: 5)
        var bound = false
        while !bound, Date() < deadline {
            let socket = Raw.makeSocket()
            _ = Winsock.setOption(socket, level: SOL_SOCKET, name: Winsock.exclusiveAddressUse, value: 1)
            bound = Raw.bind(socket, to: Raw.address(port)) == 0
            closesocket(socket)
            if !bound { Thread.sleep(forTimeInterval: 0.01) }
        }
        XCTAssertTrue(bound, "Dropping the last reference closes the listening socket.")
        XCTAssertEqual(states.all, [.ready], "Nobody is left to tell.")
    }

    func testCancellingAListenerLeavesItsConnectionsAndResetsThoseNotYetAccepted() throws {
        let server = try LoggedListener()
        server.listener.newConnectionLimit = 1
        XCTAssertEqual(server.startAndWait(), .ready)
        let port = server.port

        let first = try Raw.connected(to: port)
        defer { closesocket(first) }
        XCTAssertTrue(server.accepted.wait(count: 1))
        let accepted = server.accepted.all[0]
        XCTAssertTrue(accepted.waitReady())

        // The limit is spent: the second client waits in the system's queue.
        let second = try Raw.connected(to: port)
        defer { closesocket(second) }
        XCTAssertFalse(server.accepted.wait(count: 2, timeout: 0.3))
        XCTAssertEqual(server.listener.newConnectionLimit, 0)

        server.cancelAndWait()
        // Closing the listening socket resets the connection nobody accepted.
        XCTAssertNil(Raw.receive(second))
        XCTAssertEqual(WSAGetLastError(), WSAECONNRESET)
        XCTAssertEqual(server.accepted.all.count, 1)

        // The accepted connection carries on.
        Raw.send(first, Data("still here".utf8))
        XCTAssertEqual(accepted.receive(minimum: 10)?.data, Data("still here".utf8))
        XCTAssertNil(accepted.send(Data("yes".utf8)))
        XCTAssertEqual(Raw.receive(first), Data("yes".utf8))
        accepted.cancelAndWait()
    }

    func testRaisingTheConnectionLimitDeliversWaitingConnections() throws {
        let server = try LoggedListener()
        server.listener.newConnectionLimit = 1
        XCTAssertEqual(server.startAndWait(), .ready)
        defer { server.cancelAndWait() }
        let clients = try (0..<3).map { _ in try Raw.connected(to: server.port) }
        defer { clients.forEach { closesocket($0) } }
        XCTAssertTrue(server.accepted.wait(count: 1))
        XCTAssertFalse(server.accepted.wait(count: 2, timeout: 0.3))
        server.listener.newConnectionLimit = NWListener.InfiniteConnectionLimit
        XCTAssertTrue(server.accepted.wait(count: 3))
        server.connections.forEach { $0.cancel() }
    }

    func testCancelInsideCallbacksAndTwice() throws {
        let states = Log<NWListener.State>()
        let listener = try NWListener(using: .loopback())
        let callbacks = CallbackQueue()
        listener.newConnectionHandler = { connection in
            // Refuse it from inside the callback, and cancel the listener too.
            connection.cancel()
            connection.cancel()
            listener.cancel()
            listener.cancel()
        }
        listener.stateUpdateHandler = { state in
            states.append(state)
            if state == .cancelled { listener.cancel() }
        }
        listener.start(queue: callbacks.queue)
        XCTAssertTrue(states.wait(count: 1))
        let port = try XCTUnwrap(listener.port).rawValue
        let client = try Raw.connected(to: port)
        defer { closesocket(client) }
        XCTAssertEqual(Raw.receive(client), Data(), "A connection cancelled unstarted is closed.")
        XCTAssertTrue(states.wait { $0.last == .cancelled })
        Thread.sleep(forTimeInterval: 0.1)
        XCTAssertEqual(states.all, [.ready, .cancelled], "Cancelled is reported exactly once.")
        listener.cancel()
    }

    func testAConnectionTheHandlerDropsIsClosed() throws {
        let server = try LoggedListener { _, _ in }
        XCTAssertEqual(server.startAndWait(), .ready)
        defer { server.cancelAndWait() }
        let client = try Raw.connected(to: server.port)
        defer { closesocket(client) }
        XCTAssertTrue(server.accepted.wait(count: 1))
        server.accepted.removeAllForTesting()
        XCTAssertEqual(Raw.receive(client), Data(), "Dropping an unstarted connection closes its socket.")
    }

    func testSocketsAreNotInheritedByChildProcesses() throws {
        let server = try LoggedListener()
        XCTAssertEqual(server.startAndWait(), .ready)
        defer { server.cancelAndWait() }
        XCTAssertFalse(Raw.isInheritable(try XCTUnwrap(server.listener.core.currentSocket)))
        let client = try Raw.connected(to: server.port)
        defer { closesocket(client) }
        XCTAssertTrue(server.accepted.wait(count: 1))
        let accepted = server.connections[0]
        XCTAssertFalse(Raw.isInheritable(try XCTUnwrap(accepted.core.currentSocket)))
        accepted.cancel()
    }

    func testAListenerThatAcceptsOnlyLocalPeersTakesThisMachinesConnections() throws {
        let parameters = NWParameters.loopback()
        parameters.acceptLocalOnly = true
        let listener = try NWListener(using: parameters)
        let callbacks = CallbackQueue()
        let states = Log<NWListener.State>()
        let connections = Log<NWConnection>()
        listener.stateUpdateHandler = { states.append($0) }
        listener.newConnectionHandler = { connection in
            connection.start(queue: callbacks.queue)
            connections.append(connection)
        }
        listener.start(queue: callbacks.queue)
        XCTAssertTrue(states.wait(count: 1))
        let client = try Raw.connected(to: try XCTUnwrap(listener.port).rawValue)
        defer { closesocket(client) }
        XCTAssertTrue(connections.wait(count: 1), "A loopback peer is local.")
        let accepted = try XCTUnwrap(connections.all[0].core.currentSocket)
        XCTAssertTrue(ListenerCore.isLocal(peer: Winsock.localAddress(client)!, on: accepted))
        connections.all[0].cancel()
        listener.cancel()
        XCTAssertTrue(states.wait { $0.last == .cancelled })
    }

    func testWhereAListenerBinds() {
        let any = ListenerCore.plan(parameters: .tcp, port: 8080)
        XCTAssertEqual(any, .bind([ListenerCore.BindTarget(address: SocketAddress(ipv6: IPv6Address.any.rawValue, port: 8080),
                                                           dualStack: true)]),
                       "Without a local endpoint a listener takes every interface, IPv4 and IPv6.")
        XCTAssertEqual(ListenerCore.plan(parameters: .loopback(port: 0), port: 9000),
                       .bind([ListenerCore.BindTarget(address: Raw.address(9000))]))
        XCTAssertEqual(ListenerCore.plan(parameters: .loopback(port: 9000), port: .any),
                       .bind([ListenerCore.BindTarget(address: Raw.address(9000))]))
        XCTAssertEqual(ListenerCore.plan(parameters: .loopback(port: 9000), port: 9001),
                       .failure(NWError(posixName: .EINVAL)))
        let v6 = NWParameters.tcp
        v6.requiredLocalEndpoint = .hostPort(host: .ipv6(.loopback), port: 1234)
        XCTAssertEqual(ListenerCore.plan(parameters: v6, port: .any),
                       .bind([ListenerCore.BindTarget(address: SocketAddress(ipv6: IPv6Address.loopback.rawValue, port: 1234))]))
        let named = NWParameters.tcp
        named.requiredLocalEndpoint = .hostPort(host: "localhost", port: 1234)
        XCTAssertEqual(ListenerCore.plan(parameters: named, port: .any), .resolve(name: "localhost", port: 1234))
    }

    func testWinsockErrorsBecomePOSIXErrors() {
        XCTAssertEqual(NWError.PosixName(winsock: WSAEADDRINUSE), .EADDRINUSE)
        XCTAssertEqual(NWError.PosixName(winsock: WSAECONNREFUSED), .ECONNREFUSED)
        XCTAssertEqual(NWError.PosixName(winsock: WSAECONNRESET), .ECONNRESET)
        XCTAssertEqual(NWError.PosixName(winsock: WSAEWOULDBLOCK), .EAGAIN)
        XCTAssertEqual(NWError(winsock: WSAEACCES), .posix(.EACCES))
        XCTAssertEqual(NWError(winsock: WSAEINVAL), .posix(.EINVAL))
        // The C runtime's POSIXErrorCode has no socket errors; these are the stand-ins.
        XCTAssertEqual(NWError(winsock: WSAEADDRINUSE), .posix(.EBUSY))
        XCTAssertEqual(NWError.cancelled, .posix(.EINTR))
    }
}
