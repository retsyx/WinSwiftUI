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

extension StringProtocol {
    /// Without leading and trailing spaces and tabs.
    var trimmingBlanks: String {
        var slice = self[...]
        while let first = slice.first, first == " " || first == "\t" { slice = slice.dropFirst() }
        while let last = slice.last, last == " " || last == "\t" { slice = slice.dropLast() }
        return String(slice)
    }

    /// Split at line endings of either kind, keeping empty lines.
    var sourceLines: [String] {
        var lines: [String] = []
        var current = ""
        for character in self {
            if character.isNewline {
                lines.append(current)
                current = ""
            } else {
                current.append(character)
            }
        }
        lines.append(current)
        return lines
    }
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
