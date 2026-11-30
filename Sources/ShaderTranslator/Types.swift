/// Element kinds. `half`, `short` and `char` families are outside the subset.
public enum ScalarKind: String, Hashable, Sendable {
    case bool, int, uint, float

    /// Order of the usual arithmetic conversions.
    var rank: Int {
        switch self {
        case .bool: return 0
        case .int: return 1
        case .uint: return 2
        case .float: return 3
        }
    }

    var isInteger: Bool { self == .int || self == .uint }
}

public enum TextureAccess: String, Hashable, Sendable {
    case sample, read
}

/// The type of a Metal expression or declaration.
public indirect enum MSLType: Hashable, Sendable, CustomStringConvertible {
    case void
    case scalar(ScalarKind)
    /// `packed` vectors have the alignment of their element (`packed_float3`).
    case vector(ScalarKind, Int, packed: Bool)
    /// A float matrix, named the Metal way: `float4x3` has 4 columns of 3 rows.
    case matrix(columns: Int, rows: Int)
    case array(MSLType, Int)
    case structure(String)
    case texture2D(ScalarKind, TextureAccess)
    case sampler
    /// `const device T *`, a buffer read by index.
    case pointer(MSLType)

    static let bool = MSLType.scalar(.bool)
    static let int = MSLType.scalar(.int)
    static let uint = MSLType.scalar(.uint)
    static let float = MSLType.scalar(.float)

    static func vector(_ kind: ScalarKind, _ count: Int) -> MSLType { .vector(kind, count, packed: false) }

    /// The Metal spelling.
    public var description: String {
        switch self {
        case .void: return "void"
        case .scalar(let kind): return kind.rawValue
        case .vector(let kind, let count, let packed): return (packed ? "packed_" : "") + "\(kind.rawValue)\(count)"
        case .matrix(let columns, let rows): return "float\(columns)x\(rows)"
        case .array(let element, let count): return "\(element)[\(count)]"
        case .structure(let name): return name
        case .texture2D(let kind, let access): return "texture2d<\(kind.rawValue), access::\(access.rawValue)>"
        case .sampler: return "sampler"
        case .pointer(let pointee): return "const device \(pointee) *"
        }
    }

    var scalarKind: ScalarKind? {
        switch self {
        case .scalar(let kind), .vector(let kind, _, _): return kind
        case .matrix: return .float
        default: return nil
        }
    }

    var isScalar: Bool { if case .scalar = self { return true } else { return false } }
    var isVector: Bool { if case .vector = self { return true } else { return false } }
    var isMatrix: Bool { if case .matrix = self { return true } else { return false } }
    var isNumeric: Bool { isScalar || isVector || isMatrix }

    /// Number of components of a scalar or vector; nil for anything else.
    var componentCount: Int? {
        switch self {
        case .scalar: return 1
        case .vector(_, let count, _): return count
        default: return nil
        }
    }

    /// The same type with packed vectors made ordinary. Two types that agree
    /// after this are the same type as far as expressions go.
    var unpacked: MSLType {
        switch self {
        case .vector(let kind, let count, _): return .vector(kind, count, packed: false)
        case .array(let element, let count): return .array(element.unpacked, count)
        default: return self
        }
    }

    var isResource: Bool {
        switch self {
        case .texture2D, .sampler, .pointer: return true
        default: return false
        }
    }

    /// Parses a built-in numeric type name such as `float4`, `packed_float3`,
    /// `uint2` or `float4x4`.
    static func builtin(named name: String) -> MSLType? {
        switch name {
        case "void": return .void
        case "bool": return .bool
        case "int": return .int
        case "uint": return .uint
        case "float": return .float
        case "sampler": return .sampler
        default: break
        }
        var rest = Substring(name)
        var packed = false
        if rest.hasPrefix("packed_") {
            packed = true
            rest = rest.dropFirst("packed_".count)
        }
        for kind in [ScalarKind.bool, .int, .uint, .float] where rest.hasPrefix(kind.rawValue) {
            let suffix = rest.dropFirst(kind.rawValue.count)
            if suffix.count == 1, let count = Int(suffix), (2...4).contains(count) {
                if packed && kind == .bool { return nil }
                return .vector(kind, count, packed: packed)
            }
            if kind == .float, !packed, suffix.count == 3 {
                let parts = suffix.split(separator: "x", omittingEmptySubsequences: false)
                if parts.count == 2, let columns = Int(parts[0]), let rows = Int(parts[1]),
                   (2...4).contains(columns), (2...4).contains(rows) {
                    return .matrix(columns: columns, rows: rows)
                }
            }
        }
        return nil
    }

    /// Type names the subset does not cover but that are Metal's, so that the
    /// parser can tell an unsupported type from a misspelt identifier.
    static let knownUnsupportedNames: Set<String> = [
        "half", "short", "ushort", "char", "uchar", "long", "ulong", "double", "size_t", "ptrdiff_t",
        "texture1d", "texture3d", "texturecube", "texture2d_array", "texture2d_ms", "depth2d", "depthcube",
        "packed_half", "packed_short", "packed_ushort", "packed_char", "packed_uchar", "array",
    ]
}
