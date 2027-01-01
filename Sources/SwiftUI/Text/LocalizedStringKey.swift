import Foundation

/// A key for looking up a localized string, written as a string literal.
/// Interpolated values become format arguments, so that the key is the same
/// whatever the values are.
public struct LocalizedStringKey: Equatable, ExpressibleByStringInterpolation, Sendable {
    /// One interpolated value.
    internal enum Argument: Equatable, Sendable {
        case string(String)
        /// A number, formatted with the specifier written into the key.
        case number(_FormatArgument)
        case text(Text)
        case attributed(AttributedString)
        case image(Image)
        case date(Date, Text.DateStyle)
        /// A value already formatted by its format style or formatter.
        case formatted(String)
    }

    /// The key: the literal text with a format specifier for each interpolation.
    internal var _key: String
    internal var _arguments: [Argument]

    public init(_ value: String) {
        _key = value
        _arguments = []
    }

    public init(stringLiteral value: String) {
        self.init(value)
    }

    public init(stringInterpolation: StringInterpolation) {
        _key = stringInterpolation._key
        _arguments = stringInterpolation._arguments
    }

    /// Collects the literal segments and interpolated values of a key.
    public struct StringInterpolation: StringInterpolationProtocol {
        internal var _key = ""
        internal var _arguments: [Argument] = []

        public init(literalCapacity: Int, interpolationCount: Int) {
            _key.reserveCapacity(literalCapacity + interpolationCount * 2)
            _arguments.reserveCapacity(interpolationCount)
        }

        public mutating func appendLiteral(_ literal: String) {
            // A literal percent sign must survive formatting.
            _key += literal.replacingOccurrences(of: "%", with: "%%")
        }

        public mutating func appendInterpolation(_ string: String) {
            _key += "%@"
            _arguments.append(.string(string))
        }

        public mutating func appendInterpolation<T: _FormatSpecifiable>(_ value: T) {
            _key += value._specifier
            _arguments.append(.number(_FormatArgument(value._arg)))
        }

        public mutating func appendInterpolation<T: _FormatSpecifiable>(_ value: T, specifier: String) {
            _key += specifier
            _arguments.append(.number(_FormatArgument(value._arg)))
        }

        public mutating func appendInterpolation<Subject: ReferenceConvertible>(_ subject: Subject, formatter: Formatter? = nil) {
            _key += "%@"
            _arguments.append(.formatted(formatter?.string(for: subject) ?? String(describing: subject)))
        }

        public mutating func appendInterpolation<Subject: NSObject>(_ subject: Subject, formatter: Formatter? = nil) {
            _key += "%@"
            _arguments.append(.formatted(formatter?.string(for: subject) ?? subject.description))
        }

        public mutating func appendInterpolation<F: FormatStyle>(_ input: F.FormatInput, format: F)
        where F.FormatInput: Equatable, F.FormatOutput == String {
            _key += "%@"
            _arguments.append(.formatted(format.format(input)))
        }

        public mutating func appendInterpolation(_ text: Text) {
            _key += "%@"
            _arguments.append(.text(text))
        }

        public mutating func appendInterpolation(_ attributedString: AttributedString) {
            _key += "%@"
            _arguments.append(.attributed(attributedString))
        }

        public mutating func appendInterpolation(_ image: Image) {
            _key += "%@"
            _arguments.append(.image(image))
        }

        public mutating func appendInterpolation(_ date: Date, style: Text.DateStyle) {
            _key += "%@"
            _arguments.append(.date(date, style))
        }
    }

    /// A stretch of what the key shows. An interpolated text or attributed
    /// string keeps its own attributes.
    internal enum Piece {
        case string(String)
        case text(Text)
        case attributed(AttributedString)
    }

    /// The characters the key shows. Text contributes its plain content;
    /// images and dates, nothing.
    internal var _unlocalizedString: String {
        _pieces.map { piece in
            switch piece {
            case .string(let string): return string
            case .text(let text): return text._plainString
            case .attributed(let attributed): return String(attributed.characters)
            }
        }.joined()
    }

    /// The key with its arguments substituted, without a localization lookup.
    internal var _pieces: [Piece] {
        // A key with no interpolation is plain text, not a format string.
        guard !_arguments.isEmpty else { return [.string(_key)] }
        var pieces: [Piece] = []
        var result = ""
        var arguments = _arguments[...]
        var index = _key.startIndex
        while index < _key.endIndex {
            let character = _key[index]
            guard character == "%" else {
                result.append(character)
                index = _key.index(after: index)
                continue
            }
            // Find the conversion character that ends the specifier.
            var end = _key.index(after: index)
            while end < _key.endIndex, !"@dDuUxXoOfFeEgGcCsSaAp%".contains(_key[end]) {
                end = _key.index(after: end)
            }
            guard end < _key.endIndex else {
                result.append(contentsOf: _key[index...])
                break
            }
            if _key[end] == "%" {
                result.append("%")
            } else if let argument = arguments.popFirst() {
                func add(_ piece: Piece) {
                    if !result.isEmpty { pieces.append(.string(result)) }
                    result = ""
                    pieces.append(piece)
                }
                switch argument {
                case .string(let string), .formatted(let string): result += string
                case .number(let number): result += String(format: String(_key[index...end]), number.value)
                case .text(let text): add(.text(text))
                case .attributed(let attributed): add(.attributed(attributed))
                case .image, .date: break
                }
            }
            index = _key.index(after: end)
        }
        if !result.isEmpty || pieces.isEmpty { pieces.append(.string(result)) }
        return pieces
    }
}

/// A number held as a format argument. Two are equal when they have the same
/// type and print the same.
internal struct _FormatArgument: Equatable, @unchecked Sendable {
    let value: any CVarArg

    init(_ value: any CVarArg) { self.value = value }

    static func == (lhs: _FormatArgument, rhs: _FormatArgument) -> Bool {
        type(of: lhs.value) == type(of: rhs.value) && String(describing: lhs.value) == String(describing: rhs.value)
    }
}

/// A value that can be interpolated into a `LocalizedStringKey` with a format
/// specifier: the integer and floating-point types.
public protocol _FormatSpecifiable: Equatable {
    associatedtype _Arg: CVarArg

    /// The value as a format argument.
    var _arg: _Arg { get }

    /// The format specifier used when none is given.
    var _specifier: String { get }
}

extension Int: _FormatSpecifiable {
    public var _arg: Int64 { Int64(self) }
    public var _specifier: String { "%lld" }
}

extension Int8: _FormatSpecifiable {
    public var _arg: Int32 { Int32(self) }
    public var _specifier: String { "%d" }
}

extension Int16: _FormatSpecifiable {
    public var _arg: Int32 { Int32(self) }
    public var _specifier: String { "%d" }
}

extension Int32: _FormatSpecifiable {
    public var _arg: Int32 { self }
    public var _specifier: String { "%d" }
}

extension Int64: _FormatSpecifiable {
    public var _arg: Int64 { self }
    public var _specifier: String { "%lld" }
}

extension UInt: _FormatSpecifiable {
    public var _arg: UInt64 { UInt64(self) }
    public var _specifier: String { "%llu" }
}

extension UInt8: _FormatSpecifiable {
    public var _arg: UInt32 { UInt32(self) }
    public var _specifier: String { "%u" }
}

extension UInt16: _FormatSpecifiable {
    public var _arg: UInt32 { UInt32(self) }
    public var _specifier: String { "%u" }
}

extension UInt32: _FormatSpecifiable {
    public var _arg: UInt32 { self }
    public var _specifier: String { "%u" }
}

extension UInt64: _FormatSpecifiable {
    public var _arg: UInt64 { self }
    public var _specifier: String { "%llu" }
}

extension Float: _FormatSpecifiable {
    public var _arg: Float { self }
    public var _specifier: String { "%f" }
}

extension Double: _FormatSpecifiable {
    public var _arg: Double { self }
    public var _specifier: String { "%lf" }
}

extension CGFloat: _FormatSpecifiable {
    public var _arg: Double { Double(self) }
    public var _specifier: String { "%lf" }
}
