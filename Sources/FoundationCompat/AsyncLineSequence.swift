import Foundation

// `AsyncSequence.lines`, which Windows Foundation lacks.

extension AsyncSequence where Element == UInt8 {
    /// The lines of the UTF-8 text the bytes are, each as soon as its end
    /// arrives.
    public var lines: AsyncLineSequence<Self> { AsyncLineSequence(base: self) }
}

/// The lines of a sequence of bytes, read as UTF-8.
///
/// A line ends at a line feed, a carriage return, the two together, or
/// Unicode's next line, line separator or paragraph separator. As with
/// Apple's sequence, the end is not part of the line and empty lines are
/// left out.
public struct AsyncLineSequence<Base>: AsyncSequence where Base: AsyncSequence, Base.Element == UInt8 {
    public typealias Element = String
    public typealias Failure = Base.Failure

    let base: Base

    public func makeAsyncIterator() -> AsyncIterator { AsyncIterator(source: base.makeAsyncIterator()) }

    public struct AsyncIterator: AsyncIteratorProtocol {
        public typealias Element = String
        public typealias Failure = Base.Failure

        private var source: Base.AsyncIterator
        /// The bytes of the line read so far.
        private var line: [UInt8] = []
        /// The last byte was a carriage return, which ended a line: a line
        /// feed after it is part of that end.
        private var endedAtReturn = false

        init(source: Base.AsyncIterator) { self.source = source }

        public mutating func next() async throws(Base.Failure) -> String? { try await next(isolation: nil) }

        public mutating func next(isolation actor: isolated (any Actor)?) async throws(Base.Failure) -> String? {
            while let byte = try await source.next(isolation: actor) {
                let followsReturn = endedAtReturn
                endedAtReturn = byte == 0x0D
                switch byte {
                case 0x0A where followsReturn: continue
                case 0x0A, 0x0D: break
                case 0x85 where line.last == 0xC2: line.removeLast()
                case 0xA8 where line.suffix(2) == [0xE2, 0x80], 0xA9 where line.suffix(2) == [0xE2, 0x80]: line.removeLast(2)
                default:
                    line.append(byte)
                    continue
                }
                if let ended = takeLine() { return ended }
            }
            return takeLine()
        }

        private mutating func takeLine() -> String? {
            guard !line.isEmpty else { return nil }
            defer { line.removeAll(keepingCapacity: true) }
            return String(decoding: line, as: UTF8.self)
        }
    }
}

extension AsyncLineSequence: Sendable where Base: Sendable {}
