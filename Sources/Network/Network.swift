// WSUNetwork: stands in for Apple's Network framework.
//
// Endpoints, ports, addresses, errors and parameters are plain values. TCP
// listeners and connections run over Winsock: `ListenerCore` and
// `ConnectionCore` do the work, on the module's I/O thread (`SocketLoop`).
// UDP, TLS, Bonjour, interface restrictions and path monitoring are not
// implemented and trap.
// Owners: work package 1.5A (declarations), 2.4 (Winsock).

import Foundation
import ShimSupport
import WinSDK

/// A network interface, such as an Ethernet adapter or the loopback device.
public struct NWInterface: Hashable, CustomDebugStringConvertible, Sendable {
    /// The kinds of interface a path can use.
    public enum InterfaceType: Sendable {
        case other
        case wifi
        case cellular
        case wiredEthernet
        case loopback
    }

    public let type: InterfaceType
    public let name: String
    public let index: Int

    internal init(type: InterfaceType, name: String, index: Int) {
        self.type = type
        self.name = name
        self.index = index
    }

    public var debugDescription: String { name }
}

/// A local or remote end of a network connection.
public enum NWEndpoint: Hashable, CustomDebugStringConvertible, Sendable {
    /// A host, as a name or an address, and a port.
    case hostPort(host: NWEndpoint.Host, port: NWEndpoint.Port)
    /// A Bonjour service.
    case service(name: String, type: String, domain: String, interface: NWInterface?)
    /// A Unix domain socket path.
    case unix(path: String)
    /// A URL.
    case url(URL)

    /// A host name or an IP address.
    public enum Host: Hashable, CustomDebugStringConvertible, ExpressibleByStringLiteral, Sendable {
        case name(String, NWInterface?)
        case ipv4(IPv4Address)
        case ipv6(IPv6Address)

        /// An address if the string is one, otherwise a host name.
        public init(_ string: String) {
            if let address = IPv4Address(string) {
                self = .ipv4(address)
            } else if let address = IPv6Address(string) {
                self = .ipv6(address)
            } else {
                self = .name(string, nil)
            }
        }

        public init(stringLiteral value: String) {
            self.init(value)
        }

        /// The interface the host is scoped to, if any.
        public var interface: NWInterface? {
            switch self {
            case .name(_, let interface): return interface
            case .ipv4(let address): return address.interface
            case .ipv6(let address): return address.interface
            }
        }

        public var debugDescription: String {
            switch self {
            case .name(let name, _): return name
            case .ipv4(let address): return address.debugDescription
            case .ipv6(let address): return address.debugDescription
            }
        }
    }

    /// A TCP or UDP port number.
    public struct Port: Hashable, CustomDebugStringConvertible, ExpressibleByIntegerLiteral, RawRepresentable, Sendable {
        public let rawValue: UInt16

        /// Lets the system choose a port.
        public static let any: NWEndpoint.Port = 0
        public static let ssh: NWEndpoint.Port = 22
        public static let smtp: NWEndpoint.Port = 25
        public static let http: NWEndpoint.Port = 80
        public static let pop: NWEndpoint.Port = 110
        public static let imap: NWEndpoint.Port = 143
        public static let https: NWEndpoint.Port = 443
        public static let imaps: NWEndpoint.Port = 993
        public static let socks: NWEndpoint.Port = 1080

        /// A port from its decimal text. Service names are not looked up.
        public init?(_ string: String) {
            guard let value = UInt16(string) else { return nil }
            rawValue = value
        }

        public init?(rawValue: UInt16) {
            self.rawValue = rawValue
        }

        public init(integerLiteral value: UInt16) {
            rawValue = value
        }

        public var debugDescription: String { String(rawValue) }
    }

    /// The interface the endpoint is scoped to, if any.
    public var interface: NWInterface? {
        switch self {
        case .hostPort(let host, _): return host.interface
        case .service(_, _, _, let interface): return interface
        case .unix, .url: return nil
        }
    }

    public var debugDescription: String {
        switch self {
        case .hostPort(let host, let port):
            if case .ipv6 = host { return "[\(host.debugDescription)]:\(port.debugDescription)" }
            return "\(host.debugDescription):\(port.debugDescription)"
        case .service(let name, let type, let domain, _): return "\(name).\(type).\(domain)"
        case .unix(let path): return path
        case .url(let url): return url.absoluteString
        }
    }
}

/// An error from the network stack.
public enum NWError: Error, CustomDebugStringConvertible, Equatable, Sendable {
    /// A POSIX error, such as "address in use".
    case posix(POSIXErrorCode)
    /// A DNS service error, as a `DNSServiceErrorType`.
    case dns(Int32)
    /// A TLS error, as an `OSStatus`.
    case tls(Int32)

    public var debugDescription: String {
        switch self {
        case .posix(let code): return "POSIXErrorCode(rawValue: \(code.rawValue))"
        case .dns(let code): return "DNSServiceErrorType(\(code))"
        case .tls(let status): return "OSStatus(\(status))"
        }
    }
}

extension NWError: LocalizedError {
    /// What an app shows for the error, in the form a Mac gives it:
    /// "The operation couldn’t be completed. (Network.NWError error 5 -
    /// Input/output error)". The words after the number are the C library's
    /// for a POSIX code. A socket error that the C runtime's codes cannot
    /// name reads as the code that stands for it (POSIXErrorCodes.swift).
    public var errorDescription: String? {
        let number: Int32, words: String?
        switch self {
        case .posix(let code):
            number = code.rawValue
            var buffer = [CChar](repeating: 0, count: 256)
            words = strerror_s(&buffer, buffer.count, code.rawValue) == 0
                ? String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self) : nil
        case .dns(let code):
            number = code
            words = nil
        case .tls(let status):
            number = status
            words = nil
        }
        return "The operation couldn’t be completed. (Network.NWError error \(number)" + (words.map { " - " + $0 } ?? "") + ")"
    }
}

/// The protocols, interfaces and options a connection or listener uses.
public final class NWParameters: CustomDebugStringConvertible {
    /// The transport protocol at the bottom of the stack.
    internal enum Transport {
        case tcp
        case udp
    }

    /// How the traffic should be prioritised.
    public enum ServiceClass: Sendable {
        case bestEffort
        case background
        case interactiveVideo
        case interactiveVoice
        case responsiveData
        case signaling
    }

    internal let transport: Transport

    /// Parameters for TCP connections with default options.
    public class var tcp: NWParameters { NWParameters(transport: .tcp) }

    /// Parameters for UDP with default options.
    public class var udp: NWParameters { NWParameters(transport: .udp) }

    internal init(transport: Transport) {
        self.transport = transport
    }

    /// Returns an independent copy.
    public func copy() -> NWParameters {
        let copy = NWParameters(transport: transport)
        copy.requiredInterfaceType = requiredInterfaceType
        copy.requiredInterface = requiredInterface
        copy.prohibitedInterfaceTypes = prohibitedInterfaceTypes
        copy.prohibitedInterfaces = prohibitedInterfaces
        copy.requiredLocalEndpoint = requiredLocalEndpoint
        copy.allowLocalEndpointReuse = allowLocalEndpointReuse
        copy.acceptLocalOnly = acceptLocalOnly
        copy.includePeerToPeer = includePeerToPeer
        copy.serviceClass = serviceClass
        copy.preferNoProxies = preferNoProxies
        return copy
    }

    /// Restricts the connection to interfaces of one type. `.other` means no restriction.
    public var requiredInterfaceType: NWInterface.InterfaceType = .other
    /// Restricts the connection to one interface.
    public var requiredInterface: NWInterface?
    public var prohibitedInterfaceTypes: [NWInterface.InterfaceType]?
    public var prohibitedInterfaces: [NWInterface]?
    /// The local address and port to bind to.
    public var requiredLocalEndpoint: NWEndpoint?
    /// Whether the local endpoint may be bound while another socket uses it.
    public var allowLocalEndpointReuse = false
    /// Whether a listener accepts only connections from this machine.
    public var acceptLocalOnly = false
    public var includePeerToPeer = false
    public var serviceClass: ServiceClass = .bestEffort
    public var preferNoProxies = false

    public var debugDescription: String {
        let name = transport == .tcp ? "tcp" : "udp"
        return requiredLocalEndpoint.map { "\(name), local: \($0.debugDescription)" } ?? name
    }
}

/// Listens for incoming connections.
public final class NWListener: CustomDebugStringConvertible, @unchecked Sendable {
    /// The stages of a listener's life.
    public enum State: Equatable, Sendable {
        /// Created and not started.
        case setup
        /// Waiting for the network to allow listening; the error says why.
        case waiting(NWError)
        /// Accepting connections.
        case ready
        /// Stopped by an error.
        case failed(NWError)
        /// Stopped by `cancel()`.
        case cancelled
    }

    /// Pass as `newConnectionLimit` to accept any number of connections.
    public static let InfiniteConnectionLimit: Int = .max

    internal let core: ListenerCore

    /// The parameters the listener was created with.
    public let parameters: NWParameters

    /// Creates a listener. A port of `.any` lets the system choose one, unless
    /// the parameters' `requiredLocalEndpoint` names it.
    public init(using: NWParameters, on port: NWEndpoint.Port = .any) throws {
        parameters = using
        core = ListenerCore(parameters: using, port: port)
    }

    /// A listener nobody holds stops listening; its handlers are not told.
    deinit {
        core.abandon()
    }

    public final var state: State { core.state }

    /// The port the listener is bound to, once it is ready.
    public final var port: NWEndpoint.Port? { core.port }

    /// The queue given to `start(queue:)`.
    public final var queue: DispatchQueue? { core.queue }

    /// Called on the listener's queue when its state changes.
    public final var stateUpdateHandler: (@Sendable (NWListener.State) -> Void)? {
        get { core.stateUpdateHandler }
        set { core.stateUpdateHandler = newValue }
    }

    /// Called on the listener's queue with each accepted connection, which
    /// the handler must start or cancel.
    public final var newConnectionHandler: (@Sendable (NWConnection) -> Void)? {
        get { core.newConnectionHandler }
        set { core.newConnectionHandler = newValue }
    }

    /// How many more connections the listener delivers before it stops accepting.
    public final var newConnectionLimit: Int {
        get { core.newConnectionLimit }
        set { core.newConnectionLimit = newValue }
    }

    /// Starts listening and delivers events on `queue`: `.ready` once bound,
    /// with `port` set, or `.failed` if the address cannot be bound, such as
    /// a port in use. Starting again does nothing.
    public final func start(queue: DispatchQueue) {
        core.start(queue: queue)
    }

    /// Stops listening and reports `.cancelled` once the socket is closed.
    /// Connections already delivered carry on. A listener that was never
    /// started has no queue, so no handler hears about it.
    public final func cancel() {
        core.cancel()
    }

    public var debugDescription: String { "NWListener(\(parameters.debugDescription))" }
}

/// A bidirectional data connection between a local and a remote endpoint.
public final class NWConnection: CustomDebugStringConvertible, @unchecked Sendable {
    /// The stages of a connection's life.
    public enum State: Equatable, Sendable {
        /// Created and not started.
        case setup
        /// Waiting for the network to allow connecting; the error says why.
        case waiting(NWError)
        /// Establishing the connection.
        case preparing
        /// Ready to send and receive.
        case ready
        /// Ended by an error.
        case failed(NWError)
        /// Ended by `cancel()`.
        case cancelled
    }

    /// Describes one message: its identity, priority and whether it is the last.
    public class ContentContext: @unchecked Sendable {
        public let identifier: String
        public let expirationMilliseconds: UInt64
        public let relativePriority: Double
        /// Whether this is the last message, after which the connection's write side closes.
        public let isFinal: Bool
        public let antecedent: NWConnection.ContentContext?

        public init(
            identifier: String, expiration: UInt64 = 0, priority: Double = 0.5, isFinal: Bool = false,
            antecedent: NWConnection.ContentContext? = nil
        ) {
            self.identifier = identifier
            expirationMilliseconds = expiration
            relativePriority = priority
            self.isFinal = isFinal
            self.antecedent = antecedent
        }

        /// An ordinary message with default priority.
        public static let defaultMessage = ContentContext(identifier: "Default Message")
        /// The last message of the connection.
        public static let finalMessage = ContentContext(identifier: "Final Message", isFinal: true)
        /// The content of a byte stream.
        public static let defaultStream = ContentContext(identifier: "Default Stream")
    }

    /// What to do when sent content has been handed to the network stack.
    public enum SendCompletion {
        /// Call the handler, with an error if the content could not be sent.
        case contentProcessed(@Sendable (NWError?) -> Void)
        /// The content may be sent more than once; no callback is wanted.
        case idempotent
    }

    internal let core: ConnectionCore

    /// The remote endpoint.
    public let endpoint: NWEndpoint
    /// The parameters the connection was created with.
    public let parameters: NWParameters

    /// Creates a connection to an endpoint. Nothing happens until `start(queue:)`.
    public init(to: NWEndpoint, using: NWParameters) {
        endpoint = to
        parameters = using
        core = ConnectionCore(endpoint: to, parameters: using)
    }

    /// Creates a connection to a host and port.
    public convenience init(host: NWEndpoint.Host, port: NWEndpoint.Port, using: NWParameters) {
        self.init(to: .hostPort(host: host, port: port), using: using)
    }

    /// A connection a listener accepted; `endpoint` is the peer.
    internal init(accepted socket: SOCKET, endpoint: NWEndpoint, parameters: NWParameters) {
        self.endpoint = endpoint
        self.parameters = parameters
        core = ConnectionCore(accepted: socket, endpoint: endpoint, parameters: parameters)
    }

    /// A connection nobody holds is closed. Pending receives and sends
    /// complete with the cancellation error; the state handler is not told.
    deinit {
        core.abandon()
    }

    public final var state: State { core.state }

    /// The queue given to `start(queue:)`.
    public final var queue: DispatchQueue? { core.queue }

    /// Called on the connection's queue when its state changes.
    public final var stateUpdateHandler: (@Sendable (NWConnection.State) -> Void)? {
        get { core.stateUpdateHandler }
        set { core.stateUpdateHandler = newValue }
    }

    /// Called when the connection becomes able or unable to carry data.
    /// Viability follows the network path, which is not monitored, so it
    /// never changes and the handler is not called.
    public final var viabilityUpdateHandler: (@Sendable (Bool) -> Void)? {
        get { core.viabilityUpdateHandler }
        set { core.viabilityUpdateHandler = newValue }
    }

    /// Called when a better network path becomes available or goes away.
    /// Paths are not monitored, so the handler is not called.
    public final var betterPathUpdateHandler: (@Sendable (Bool) -> Void)? {
        get { core.betterPathUpdateHandler }
        set { core.betterPathUpdateHandler = newValue }
    }

    /// Starts establishing the connection and delivers events on `queue`:
    /// `.preparing`, then `.ready`, or `.waiting` if no address of the
    /// endpoint can be reached. Starting again does nothing.
    public final func start(queue: DispatchQueue) {
        core.start(queue: queue)
    }

    /// Closes the connection. Data already handed to the system is still
    /// delivered and the peer sees an orderly end; sends and receives still
    /// pending complete with the cancellation error, then the state handler
    /// hears `.cancelled`. A connection that was never started has no queue,
    /// so no handler hears about it.
    public final func cancel() {
        core.cancel(force: false)
    }

    /// Closes the connection at once: the peer sees a reset and data not yet
    /// delivered is dropped.
    public final func forceCancel() {
        core.cancel(force: true)
    }

    /// Receives between `minimumIncompleteLength` and `maximumLength` bytes.
    ///
    /// The completion gets the bytes, their context, whether the message or
    /// stream is complete, and an error if receiving failed. At the end of
    /// the stream it gets what is left, with `isComplete` and no error.
    public final func receive(
        minimumIncompleteLength: Int, maximumLength: Int,
        completion: @escaping @Sendable (
            _ content: Data?, _ contentContext: NWConnection.ContentContext?, _ isComplete: Bool, _ error: NWError?
        ) -> Void
    ) {
        core.receive(minimum: minimumIncompleteLength, maximum: maximumLength, completion: completion)
    }

    /// Receives one complete message. A TCP stream is one message, so this
    /// completes when the peer ends the stream, with everything it sent.
    public final func receiveMessage(
        completion: @escaping @Sendable (
            _ completeContent: Data?, _ contentContext: NWConnection.ContentContext?, _ isComplete: Bool,
            _ error: NWError?
        ) -> Void
    ) {
        core.receive(minimum: .max, maximum: .max, completion: completion)
    }

    /// Sends content. `isComplete` marks the end of the message named by
    /// `contentContext`; on a TCP stream only the end of the final message
    /// means anything, and closes the sending side. Sends complete in order,
    /// once their bytes are handed to the system.
    public final func send<Content: DataProtocol>(
        content: Content?, contentContext: NWConnection.ContentContext = .defaultMessage, isComplete: Bool = true,
        completion: NWConnection.SendCompletion
    ) {
        let bytes = content.map { Data($0) } ?? Data()
        core.send(bytes, closesWrite: isComplete && contentContext.isFinal, completion: completion)
    }

    /// Runs several sends as one batch.
    public final func batch(_ block: () -> Void) {
        block()
    }

    public var debugDescription: String { "NWConnection(\(endpoint.debugDescription))" }
}
