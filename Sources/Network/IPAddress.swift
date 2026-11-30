import Foundation

/// An IP address, version 4 or 6.
public protocol IPAddress {
    /// The address in network byte order.
    var rawValue: Data { get }
    /// An address from its bytes in network byte order, or nil if the count is wrong.
    init?(_ rawValue: Data, _ interface: NWInterface?)
    /// An address from its text, or nil if the text is not an address.
    init?(_ string: String)
    /// The interface the address is scoped to, if any.
    var interface: NWInterface? { get }
    var isLoopback: Bool { get }
    var isLinkLocal: Bool { get }
    var isMulticast: Bool { get }
}

/// An IP version 4 address.
public struct IPv4Address: IPAddress, Hashable, CustomDebugStringConvertible, Sendable {
    public let rawValue: Data
    public let interface: NWInterface?

    /// 0.0.0.0, which stands for every local address.
    public static let any = IPv4Address(bytes: [0, 0, 0, 0])
    /// 255.255.255.255.
    public static let broadcast = IPv4Address(bytes: [255, 255, 255, 255])
    /// 127.0.0.1.
    public static let loopback = IPv4Address(bytes: [127, 0, 0, 1])
    /// 224.0.0.1.
    public static let allHostsGroup = IPv4Address(bytes: [224, 0, 0, 1])
    /// 224.0.0.2.
    public static let allRoutersGroup = IPv4Address(bytes: [224, 0, 0, 2])
    /// 224.0.0.22.
    public static let allReportsGroup = IPv4Address(bytes: [224, 0, 0, 22])
    /// 224.0.0.251.
    public static let mdnsGroup = IPv4Address(bytes: [224, 0, 0, 251])

    private init(bytes: [UInt8]) {
        rawValue = Data(bytes)
        interface = nil
    }

    public init?(_ rawValue: Data, _ interface: NWInterface? = nil) {
        guard rawValue.count == 4 else { return nil }
        self.rawValue = Data(rawValue)
        self.interface = interface
    }

    /// An address from dotted-decimal text such as `127.0.0.1`.
    public init?(_ string: String) {
        guard let bytes = IPv4Address.parse(string) else { return nil }
        self.init(bytes: bytes)
    }

    fileprivate static func parse<Text: StringProtocol>(_ string: Text) -> [UInt8]? {
        let parts = string.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var bytes: [UInt8] = []
        for part in parts {
            guard !part.isEmpty, part.count <= 3, part.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let value = UInt8(part) else { return nil }
            bytes.append(value)
        }
        return bytes
    }

    private var bytes: [UInt8] { Array(rawValue) }

    public var isLoopback: Bool { bytes[0] == 127 }
    public var isLinkLocal: Bool { bytes[0] == 169 && bytes[1] == 254 }
    public var isMulticast: Bool { bytes[0] & 0xF0 == 224 }

    public var debugDescription: String {
        bytes.map(String.init).joined(separator: ".")
    }
}

/// An IP version 6 address.
public struct IPv6Address: IPAddress, Hashable, CustomDebugStringConvertible, Sendable {
    public let rawValue: Data
    public let interface: NWInterface?

    /// `::`, which stands for every local address.
    public static let any = IPv6Address(bytes: [UInt8](repeating: 0, count: 16))
    /// `::1`.
    public static let loopback = IPv6Address(bytes: [UInt8](repeating: 0, count: 15) + [1])
    /// `ff01::1`.
    public static let nodeLocalNodes = IPv6Address(groups: [0xFF01, 0, 0, 0, 0, 0, 0, 1])
    /// `ff02::1`.
    public static let linkLocalNodes = IPv6Address(groups: [0xFF02, 0, 0, 0, 0, 0, 0, 1])
    /// `ff02::2`.
    public static let linkLocalRouters = IPv6Address(groups: [0xFF02, 0, 0, 0, 0, 0, 0, 2])

    private init(bytes: [UInt8]) {
        rawValue = Data(bytes)
        interface = nil
    }

    private init(groups: [UInt16]) {
        self.init(bytes: groups.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] })
    }

    public init?(_ rawValue: Data, _ interface: NWInterface? = nil) {
        guard rawValue.count == 16 else { return nil }
        self.rawValue = Data(rawValue)
        self.interface = interface
    }

    /// An address from colon-separated hexadecimal text such as `fe80::1`,
    /// which may end with a dotted-decimal IPv4 address.
    public init?(_ string: String) {
        guard let groups = IPv6Address.parse(string) else { return nil }
        self.init(groups: groups)
    }

    private static func parse(_ string: String) -> [UInt16]? {
        // A zone such as `%eth0` names an interface, which is not resolved here.
        let text = string.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false)[0]
        guard text.contains(":") else { return nil }

        func groups(_ part: Substring, allowingIPv4Tail: Bool) -> [UInt16]? {
            if part.isEmpty { return [] }
            var result: [UInt16] = []
            let pieces = part.split(separator: ":", omittingEmptySubsequences: false)
            for (index, piece) in pieces.enumerated() {
                if allowingIPv4Tail, index == pieces.count - 1, piece.contains(".") {
                    guard let bytes = IPv4Address.parse(piece) else { return nil }
                    result.append(UInt16(bytes[0]) << 8 | UInt16(bytes[1]))
                    result.append(UInt16(bytes[2]) << 8 | UInt16(bytes[3]))
                } else {
                    guard !piece.isEmpty, piece.count <= 4, let value = UInt16(piece, radix: 16) else { return nil }
                    result.append(value)
                }
            }
            return result
        }

        let halves = text.components(separatedBy: "::")
        switch halves.count {
        case 1:
            guard let all = groups(Substring(halves[0]), allowingIPv4Tail: true), all.count == 8 else { return nil }
            return all
        case 2:
            guard let head = groups(Substring(halves[0]), allowingIPv4Tail: false),
                  let tail = groups(Substring(halves[1]), allowingIPv4Tail: true),
                  head.count + tail.count <= 7 else { return nil }
            return head + [UInt16](repeating: 0, count: 8 - head.count - tail.count) + tail
        default:
            return nil
        }
    }

    private var groups: [UInt16] {
        let bytes = Array(rawValue)
        return stride(from: 0, to: 16, by: 2).map { UInt16(bytes[$0]) << 8 | UInt16(bytes[$0 + 1]) }
    }

    public var isLoopback: Bool { self.rawValue == IPv6Address.loopback.rawValue }
    public var isLinkLocal: Bool { groups[0] & 0xFFC0 == 0xFE80 }
    public var isMulticast: Bool { groups[0] & 0xFF00 == 0xFF00 }

    /// Whether this is an IPv4 address mapped into IPv6, `::ffff:a.b.c.d`.
    public var isIPv4Mapped: Bool { groups[0..<5].allSatisfy { $0 == 0 } && groups[5] == 0xFFFF }

    /// The IPv4 address inside an IPv4-mapped address.
    public var asIPv4: IPv4Address? {
        isIPv4Mapped ? IPv4Address(rawValue.suffix(4)) : nil
    }

    /// The canonical text: lowercase, with the longest run of zero groups as `::`.
    public var debugDescription: String {
        let groups = self.groups
        var best = 0..<0, start = 0
        while start < 8 {
            guard groups[start] == 0 else {
                start += 1
                continue
            }
            var end = start
            while end < 8, groups[end] == 0 { end += 1 }
            if end - start > best.count, end - start > 1 { best = start..<end }
            start = end
        }
        func text(_ range: Range<Int>) -> String {
            groups[range].map { String($0, radix: 16) }.joined(separator: ":")
        }
        return best.isEmpty ? text(0..<8) : text(0..<best.lowerBound) + "::" + text(best.upperBound..<8)
    }
}
