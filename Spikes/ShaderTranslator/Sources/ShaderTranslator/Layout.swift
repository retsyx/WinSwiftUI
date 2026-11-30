// Metal's size and alignment rules, which are the rules Swift's
// `MemoryLayout` follows for the simd types an app fills its buffers with.

/// Where one member of a buffer struct lives.
public struct MemberLayout: Equatable, Sendable {
    public var name: String
    /// The member's Metal type, as Metal spells it.
    public var type: String
    public var offset: Int
    public var size: Int
    public var alignment: Int

    public init(name: String, type: String, offset: Int, size: Int, alignment: Int) {
        self.name = name
        self.type = type
        self.offset = offset
        self.size = size
        self.alignment = alignment
    }
}

/// The byte layout of a type as Metal reads it from a buffer.
public struct BufferLayout: Equatable, Sendable {
    public var typeName: String
    /// Size including tail padding: `MemoryLayout<T>.stride` on the Swift side.
    public var size: Int
    public var alignment: Int
    /// Direct members of a struct; empty for a scalar, vector or matrix.
    public var members: [MemberLayout]

    public init(typeName: String, size: Int, alignment: Int, members: [MemberLayout]) {
        self.typeName = typeName
        self.size = size
        self.alignment = alignment
        self.members = members
    }

    public func member(named name: String) -> MemberLayout? {
        members.first { $0.name == name }
    }
}

struct StructField {
    let name: String
    let type: MSLType
    let attributes: [Attribute]
    let location: SourceLocation

    func attribute(_ name: String) -> Attribute? { attributes.first { $0.name == name } }
}

final class StructInfo {
    let name: String
    let fields: [StructField]
    let location: SourceLocation

    init(name: String, fields: [StructField], location: SourceLocation) {
        self.name = name
        self.fields = fields
        self.location = location
    }

    func field(named name: String) -> StructField? { fields.first { $0.name == name } }
}

struct LayoutCalculator {
    let structs: [String: StructInfo]

    static func roundUp(_ value: Int, to alignment: Int) -> Int {
        (value + alignment - 1) / alignment * alignment
    }

    func sizeAndAlignment(of type: MSLType, at location: SourceLocation) throws -> (size: Int, alignment: Int) {
        switch type {
        case .scalar(let kind):
            let size = kind == .bool ? 1 : 4
            return (size, size)
        case .vector(let kind, let count, let packed):
            let element = kind == .bool ? 1 : 4
            if packed { return (element * count, element) }
            // A three-component vector is stored as four.
            let stored = count == 2 ? 2 : 4
            return (element * stored, element * stored)
        case .matrix(let columns, let rows):
            let column = try sizeAndAlignment(of: .vector(.float, rows), at: location)
            return (column.size * columns, column.alignment)
        case .array(let element, let count):
            let inner = try sizeAndAlignment(of: element, at: location)
            return (LayoutCalculator.roundUp(inner.size, to: inner.alignment) * count, inner.alignment)
        case .structure(let name):
            let layout = try self.layout(ofStruct: name, at: location)
            return (layout.size, layout.alignment)
        case .void, .texture2D, .sampler, .pointer:
            throw TranslationError("type '\(type)' cannot be stored in a buffer", at: location)
        }
    }

    func layout(ofStruct name: String, at location: SourceLocation) throws -> BufferLayout {
        guard let info = structs[name] else { throw TranslationError("unknown type '\(name)'", at: location) }
        var offset = 0
        var alignment = 1
        var members: [MemberLayout] = []
        for field in info.fields {
            let (size, fieldAlignment) = try sizeAndAlignment(of: field.type, at: field.location)
            offset = LayoutCalculator.roundUp(offset, to: fieldAlignment)
            members.append(MemberLayout(name: field.name, type: field.type.description, offset: offset, size: size,
                                        alignment: fieldAlignment))
            offset += size
            alignment = max(alignment, fieldAlignment)
        }
        return BufferLayout(typeName: name, size: LayoutCalculator.roundUp(offset, to: alignment), alignment: alignment,
                            members: members)
    }

    /// The layout of whatever a `constant T &` or `const device T *` parameter refers to.
    func layout(of type: MSLType, at location: SourceLocation) throws -> BufferLayout {
        if case .structure(let name) = type { return try layout(ofStruct: name, at: location) }
        let (size, alignment) = try sizeAndAlignment(of: type, at: location)
        return BufferLayout(typeName: type.description, size: size, alignment: alignment, members: [])
    }
}
