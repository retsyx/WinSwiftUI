/// A position in the Metal source: 1-based line and column.
public struct SourceLocation: Hashable, Sendable, CustomStringConvertible {
    public var line: Int
    public var column: Int

    public init(line: Int, column: Int) {
        self.line = line
        self.column = column
    }

    public var description: String { "\(line):\(column)" }
}

/// The only error the translator throws. Every rejection names what was not
/// understood and where; nothing unknown is ever passed through to HLSL.
public struct TranslationError: Error, Equatable, Sendable, CustomStringConvertible {
    public var message: String
    public var location: SourceLocation
    /// Set when the source was assembled from several pieces (a SceneKit
    /// shader modifier spliced into the host shader): which piece the
    /// location refers to, with `location` already mapped into that piece.
    public var origin: String?

    public init(_ message: String, at location: SourceLocation, origin: String? = nil) {
        self.message = message
        self.location = location
        self.origin = origin
    }

    public var description: String {
        if let origin { return "\(origin), line \(location.line): \(message)" }
        return "line \(location.line):\(location.column): \(message)"
    }
}
