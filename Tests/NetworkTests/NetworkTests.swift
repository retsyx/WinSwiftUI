import Foundation
import WSUNetwork
import XCTest

final class NetworkTests: XCTestCase {
    func testPorts() {
        XCTAssertEqual(NWEndpoint.Port(rawValue: 47_512)?.rawValue, 47_512)
        XCTAssertEqual(NWEndpoint.Port("8080"), 8080)
        XCTAssertNil(NWEndpoint.Port("http"))
        XCTAssertNil(NWEndpoint.Port("70000"))
        XCTAssertEqual(NWEndpoint.Port.any.rawValue, 0)
        XCTAssertEqual(NWEndpoint.Port.https.rawValue, 443)
    }

    func testIPv4Addresses() throws {
        XCTAssertEqual(IPv4Address("127.0.0.1"), .loopback)
        XCTAssertEqual(IPv4Address.loopback.rawValue, Data([127, 0, 0, 1]))
        XCTAssertTrue(IPv4Address.loopback.isLoopback)
        XCTAssertEqual(IPv4Address.loopback.debugDescription, "127.0.0.1")
        XCTAssertNil(IPv4Address("256.0.0.1"))
        XCTAssertNil(IPv4Address("1.2.3"))
        XCTAssertNil(IPv4Address("localhost"))
        XCTAssertEqual(try XCTUnwrap(IPv4Address(Data([10, 0, 0, 7]))).debugDescription, "10.0.0.7")
        XCTAssertTrue(try XCTUnwrap(IPv4Address("169.254.1.1")).isLinkLocal)
        XCTAssertTrue(IPv4Address.mdnsGroup.isMulticast)
    }

    func testIPv6Addresses() throws {
        XCTAssertEqual(IPv6Address("::1"), .loopback)
        XCTAssertTrue(IPv6Address.loopback.isLoopback)
        XCTAssertEqual(IPv6Address("::"), .any)
        XCTAssertEqual(try XCTUnwrap(IPv6Address("FE80:0:0:0:0:0:0:1")).debugDescription, "fe80::1")
        XCTAssertTrue(try XCTUnwrap(IPv6Address("fe80::1%eth0")).isLinkLocal)
        XCTAssertEqual(try XCTUnwrap(IPv6Address("2001:db8::8:800:200c:417a")).rawValue.count, 16)
        let mapped = try XCTUnwrap(IPv6Address("::ffff:192.0.2.1"))
        XCTAssertTrue(mapped.isIPv4Mapped)
        XCTAssertEqual(mapped.asIPv4, IPv4Address("192.0.2.1"))
        XCTAssertNil(IPv6Address("1::2::3"))
        XCTAssertNil(IPv6Address("12345::"))
        XCTAssertNil(IPv6Address("1.2.3.4"))
        XCTAssertEqual(IPv6Address.linkLocalNodes.debugDescription, "ff02::1")
    }

    func testHostsAndEndpoints() {
        XCTAssertEqual(NWEndpoint.Host("127.0.0.1"), .ipv4(.loopback))
        XCTAssertEqual(NWEndpoint.Host("::1"), .ipv6(.loopback))
        XCTAssertEqual(NWEndpoint.Host("example.com"), .name("example.com", nil))
        let host: NWEndpoint.Host = "localhost"
        XCTAssertEqual(host, .name("localhost", nil))

        let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: 47_512)
        XCTAssertEqual(endpoint.debugDescription, "127.0.0.1:47512")
        XCTAssertEqual(NWEndpoint.hostPort(host: .ipv6(.loopback), port: 80).debugDescription, "[::1]:80")
        XCTAssertEqual(endpoint, .hostPort(host: "127.0.0.1", port: 47_512))
    }

    /// The setup LAD's loopback server performs before it starts listening.
    func testListenerSetupAsTheLoopbackServerDoesIt() throws {
        let parameters = NWParameters.tcp
        let requested = NWEndpoint.Port(rawValue: 0)!
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: requested)
        parameters.allowLocalEndpointReuse = false
        XCTAssertFalse(NWParameters.tcp === parameters)
        XCTAssertEqual(parameters.copy().requiredLocalEndpoint, parameters.requiredLocalEndpoint)

        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { connection in connection.cancel() }
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready, .cancelled: break
            case .failed(let error), .waiting(let error): XCTFail("\(error)")
            default: break
            }
        }
        XCTAssertEqual(listener.state, .setup)
        XCTAssertNil(listener.port)
        XCTAssertNotNil(listener.stateUpdateHandler)
        listener.cancel()
        XCTAssertEqual(listener.state, .cancelled)
    }

    func testConnectionBeforeStart() {
        let connection = NWConnection(host: "127.0.0.1", port: 9, using: .tcp)
        XCTAssertEqual(connection.endpoint, .hostPort(host: .ipv4(.loopback), port: 9))
        XCTAssertEqual(connection.state, .setup)
        XCTAssertNil(connection.queue)
        connection.stateUpdateHandler = { _ in }
        connection.cancel()
        XCTAssertEqual(connection.state, .cancelled)
        XCTAssertTrue(NWConnection.ContentContext.finalMessage.isFinal)
    }

    func testErrors() {
        let error: any Error = NWError.posix(.EACCES)
        XCTAssertEqual(error as? NWError, .posix(.EACCES))
        XCTAssertNotEqual(NWError.posix(.EPIPE), .tls(-9806))
    }
}
