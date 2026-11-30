// The byte layout of the structs the surface shader reads from buffers, by
// Metal's rules: the same rules the shader translator lays constant buffers
// out by, so that bytes written here are the bytes the shader reads.

/// Stops the process, naming what the renderer does not draw, in the words
/// `unimplemented()` uses, for a case whose name is built at run time.
func unimplemented(case name: String, file: StaticString = #fileID, line: UInt = #line) -> Never {
    fatalError("WinSwiftUI: \(name) is not implemented yet (\(file):\(line))")
}

/// A scalar, vector or matrix type of Metal Shading Language, with Metal's
/// size and alignment.
struct ShaderValueType: Hashable, CustomStringConvertible {
    enum Scalar: String { case float, int, uint, bool }

    var scalar: Scalar
    /// Components of a vector, or rows of a matrix; 1 for a scalar.
    var rows: Int
    /// 1 unless this is a matrix.
    var columns: Int
    var packed: Bool

    init(_ scalar: Scalar, rows: Int = 1, columns: Int = 1, packed: Bool = false) {
        self.scalar = scalar
        self.rows = rows
        self.columns = columns
        self.packed = packed
    }

    /// The type a declaration names, such as `float`, `float4`, `uint2`,
    /// `float4x4` or `packed_float3`; nil for anything else.
    init?(name: String) {
        var rest = Substring(name)
        let packed = rest.hasPrefix("packed_")
        if packed { rest = rest.dropFirst("packed_".count) }
        guard let scalar = [Scalar.float, .uint, .int, .bool].first(where: { rest.hasPrefix($0.rawValue) }) else { return nil }
        rest = rest.dropFirst(scalar.rawValue.count)
        if rest.isEmpty {
            guard !packed else { return nil }
            self.init(scalar)
            return
        }
        let parts = rest.split(separator: "x", omittingEmptySubsequences: false)
        guard let first = Int(parts[0]), (2...4).contains(first) else { return nil }
        if parts.count == 1 {
            self.init(scalar, rows: first, packed: packed)
        } else if parts.count == 2, let second = Int(parts[1]), (2...4).contains(second), scalar == .float, !packed {
            // Metal's floatCxR has C columns of R rows.
            self.init(.float, rows: second, columns: first)
        } else {
            return nil
        }
    }

    var isMatrix: Bool { columns > 1 }

    var description: String {
        if isMatrix { return "float\(columns)x\(rows)" }
        if rows == 1 { return scalar.rawValue }
        return (packed ? "packed_" : "") + scalar.rawValue + String(rows)
    }

    /// Bytes of one scalar component.
    var componentSize: Int { scalar == .bool ? 1 : 4 }

    /// Bytes of one column: a three-component vector occupies four unless packed.
    var columnSize: Int {
        if rows == 1 { return componentSize }
        if packed { return componentSize * rows }
        return componentSize * (rows == 2 ? 2 : 4)
    }

    var size: Int { columnSize * columns }

    var alignment: Int { packed ? componentSize : columnSize }
}

/// A struct of a shader buffer: its members at Metal's offsets.
struct ShaderStructLayout {
    struct Member {
        let name: String
        let type: ShaderValueType
        /// 1 unless the member is an array.
        let count: Int
        let offset: Int
        /// Bytes from one array element to the next.
        let stride: Int
    }

    let name: String
    let members: [Member]
    let size: Int
    let alignment: Int
    private let offsets: [String: Int]

    /// A struct of `(type, name, array count)` members. Traps on a type it
    /// does not know: the members are the shader's own or have been checked.
    init(name: String, members declared: [(type: String, name: String, count: Int)]) {
        var members: [Member] = []
        var offset = 0
        var alignment = 1
        for declaration in declared {
            guard let type = ShaderValueType(name: declaration.type) else {
                preconditionFailure("WSUSceneKit: no layout for the shader type '\(declaration.type)'")
            }
            let stride = (type.size + type.alignment - 1) / type.alignment * type.alignment
            offset = (offset + type.alignment - 1) / type.alignment * type.alignment
            members.append(Member(name: declaration.name, type: type, count: declaration.count, offset: offset, stride: stride))
            offset += declaration.count == 1 ? type.size : stride * declaration.count
            alignment = max(alignment, type.alignment)
        }
        self.name = name
        self.members = members
        self.alignment = alignment
        size = (offset + alignment - 1) / alignment * alignment
        offsets = Dictionary(uniqueKeysWithValues: members.map { ($0.name, $0.offset) })
    }

    /// The offset of a member, which must exist.
    func offset(of member: String) -> Int {
        guard let offset = offsets[member] else { preconditionFailure("WSUSceneKit: '\(name)' has no member '\(member)'") }
        return offset
    }

    /// The struct as Metal source.
    var declaration: String {
        var lines = ["struct \(name) {"]
        for member in members {
            lines.append("    \(member.type) \(member.name)\(member.count > 1 ? "[\(member.count)]" : "");")
        }
        lines.append("};")
        return lines.joined(separator: "\n")
    }
}

/// Writes values into memory laid out as a `ShaderStructLayout`.
struct ShaderValueWriter {
    let base: UnsafeMutableRawPointer

    func float(_ value: Float, at offset: Int) {
        base.storeBytes(of: value, toByteOffset: offset, as: Float.self)
    }

    func int(_ value: Int32, at offset: Int) {
        base.storeBytes(of: value, toByteOffset: offset, as: Int32.self)
    }

    func uint(_ value: UInt32, at offset: Int) {
        base.storeBytes(of: value, toByteOffset: offset, as: UInt32.self)
    }

    func float2(_ value: SIMD2<Float>, at offset: Int) {
        float(value.x, at: offset)
        float(value.y, at: offset + 4)
    }

    /// A three-component vector; the fourth word is left alone.
    func float3(_ value: SIMD3<Float>, at offset: Int) {
        float(value.x, at: offset)
        float(value.y, at: offset + 4)
        float(value.z, at: offset + 8)
    }

    func float4(_ value: SIMD4<Float>, at offset: Int) {
        float(value.x, at: offset)
        float(value.y, at: offset + 4)
        float(value.z, at: offset + 8)
        float(value.w, at: offset + 12)
    }

    /// A matrix as Metal stores it: column after column.
    func float4x4(_ value: simd_float4x4, at offset: Int) {
        float4(value.columns.0, at: offset)
        float4(value.columns.1, at: offset + 16)
        float4(value.columns.2, at: offset + 32)
        float4(value.columns.3, at: offset + 48)
    }
}
