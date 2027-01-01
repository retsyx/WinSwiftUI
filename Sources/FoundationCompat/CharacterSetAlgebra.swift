// `CharacterSet`'s operations between two sets, for characters outside the
// basic plane.
//
// A `CharacterSet` holds Unicode scalars of every plane, and `union`,
// `intersection`, `subtracting`, `symmetricDifference` and `isSubset(of:)`
// are `SetAlgebra`'s operations on them. Windows Foundation's are wrong when
// an operand has a member beyond the basic plane. Measured, on 18 sets (made
// of strings and of ranges in planes 0, 1, 14 and 16, predefined, inverted,
// empty) taken two at a time, 324 pairs, every scalar of the result against
// the operands' members: `union` wrong for 101 pairs, `intersection` for 43,
// `subtracting` for 139, `symmetricDifference` for 126, `isSubset(of:)` and
// `isDisjoint(with:)` for 24 each, `isSuperset(of:)` and
// `isStrictSubset(of:)` for 18 each; `==` for none. Two of them: the musical
// format characters U+1D173 to U+1D17A less the tag characters U+E0020 to
// U+E007F is the empty set, and "abc" with U+1D173 to U+1D17A holds none of
// the eight. No pair of sets within the basic plane was wrong. Mac code that
// builds the characters a name may not hold as
// `controlCharacters.union(.newlines).subtracting(...)` let the format
// characters of plane 1 through (LAD's names).
//
// What was right for every one of those sets: `bitmapRepresentation`, the
// set made from one, `inverted`, `hasMember(inPlane:)`, and `contains` (but
// a predefined set's in plane 14, see CharacterCategories.swift). So the
// operations here are done on the bitmaps, plane by plane, when either set
// has a member beyond the basic plane, and are Foundation's own otherwise:
// none of the 324 pairs wrong, in any operation.
//
// A bitmap costs Windows Foundation 0.8 ms for each plane that has a member
// (measured; it asks every character of the plane), and Mac code forms such
// unions where it uses them, `CharacterSet.alphanumerics.union(...)` in a
// function called for every name. The last results are therefore remembered,
// by operation and operands, and so are the bitmaps of the last operands.
// Measured for `alphanumerics` with a set made of a string on the spot: the
// two bitmaps the first time, about 6 ms, then 12 to 96 microseconds, most of
// it Foundation's hashing of the new set, against 21 for Foundation's own
// union.
//
// The standard overlay pins the operations to these in app modules. Code
// that reaches them through `SetAlgebra` as a generic constraint still gets
// Foundation's, and so do `NSCharacterSet` and `NSMutableCharacterSet`.
//
// Not covered, measured wrong on the same sets, and Foundation's still:
// `insert` and `remove` of characters beyond the basic plane in a set made
// of a string or in an inverted one; of a range that crosses planes (U+FFF0
// to U+1000F) in nearly any set; and any change to a set made of such a
// range. The union here with `CharacterSet(charactersIn:)` of the same
// characters is right in each of those cases. And a set made of a string
// that has characters of the basic plane and of another: the others lose
// their plane ("a" with U+1D173 holds U+0061 and U+D173). A string of
// either kind alone is right, and so is the union here of the two.

import Foundation

/// A character set's bitmap as `bitmapRepresentation` lays it out: 8192
/// bytes for the basic plane, then, for each other plane that has a member,
/// one byte with the plane's number and 8192 bytes.
private struct CharacterBitmap {
    static let planeSize = 8192
    static let planeCount = 17

    let bytes: Data
    /// Where each plane's 8192 bytes start, nil for a plane without any.
    var starts = [Int?](repeating: nil, count: CharacterBitmap.planeCount)

    init(_ set: CharacterSet) {
        bytes = set.bitmapRepresentation
        let size = CharacterBitmap.planeSize
        guard bytes.count >= size else { return }
        starts[0] = 0
        var index = size
        while index + size < bytes.count {
            let plane = Int(bytes[bytes.startIndex + index])
            if plane > 0, plane < CharacterBitmap.planeCount { starts[plane] = index + 1 }
            index += 1 + size
        }
    }

    /// The set of the members `rule` leaves, given 64 characters of each
    /// operand at a time.
    func combined(with other: CharacterBitmap, _ rule: (UInt64, UInt64) -> UInt64) -> CharacterSet {
        let size = CharacterBitmap.planeSize
        var result = Data(capacity: max(bytes.count, other.bytes.count))
        var plane = [UInt64](repeating: 0, count: size / 8)
        bytes.withUnsafeBytes { mine in
            other.bytes.withUnsafeBytes { theirs in
                for number in 0..<CharacterBitmap.planeCount {
                    let first = starts[number], second = other.starts[number]
                    guard first != nil || second != nil || number == 0 else { continue }
                    var any: UInt64 = 0
                    for word in 0..<(size / 8) {
                        let a = first.map { mine.loadUnaligned(fromByteOffset: $0 + word * 8, as: UInt64.self) } ?? 0
                        let b = second.map { theirs.loadUnaligned(fromByteOffset: $0 + word * 8, as: UInt64.self) } ?? 0
                        let value = rule(a, b)
                        plane[word] = value
                        any |= value
                    }
                    guard number == 0 || any != 0 else { continue }
                    if number > 0 { result.append(UInt8(number)) }
                    plane.withUnsafeBytes { result.append(contentsOf: $0) }
                }
            }
        }
        return CharacterSet(bitmapRepresentation: result)
    }

    /// Whether `rule` leaves no member of any plane.
    func leavesNothing(with other: CharacterBitmap, _ rule: (UInt64, UInt64) -> UInt64) -> Bool {
        let size = CharacterBitmap.planeSize
        return bytes.withUnsafeBytes { mine in
            other.bytes.withUnsafeBytes { theirs in
                for number in 0..<CharacterBitmap.planeCount {
                    let first = starts[number], second = other.starts[number]
                    guard first != nil || second != nil else { continue }
                    for word in 0..<(size / 8) {
                        let a = first.map { mine.loadUnaligned(fromByteOffset: $0 + word * 8, as: UInt64.self) } ?? 0
                        let b = second.map { theirs.loadUnaligned(fromByteOffset: $0 + word * 8, as: UInt64.self) } ?? 0
                        if rule(a, b) != 0 { return false }
                    }
                }
                return true
            }
        }
    }
}

/// An operation that makes a set of two.
private enum CharacterOperation: Hashable {
    case union, intersection, subtracting, symmetricDifference

    func members(_ a: UInt64, _ b: UInt64) -> UInt64 {
        switch self {
        case .union: return a | b
        case .intersection: return a & b
        case .subtracting: return a & ~b
        case .symmetricDifference: return a ^ b
        }
    }
}

/// The last results and the bitmaps of the last operands.
private final class CharacterSetMemory: @unchecked Sendable {
    struct Question: Hashable {
        var operation: CharacterOperation
        var first: CharacterSet
        var second: CharacterSet
    }

    static let shared = CharacterSetMemory()
    /// A result holds up to 139 280 bytes, as a bitmap does.
    private static let resultLimit = 64, bitmapLimit = 16

    private let lock = NSLock()
    private var results: [Question: CharacterSet] = [:]
    private var bitmaps: [CharacterSet: CharacterBitmap] = [:]

    func bitmap(of set: CharacterSet) -> CharacterBitmap {
        lock.lock()
        let known = bitmaps[set]
        lock.unlock()
        if let known { return known }
        let made = CharacterBitmap(set)
        lock.lock()
        if bitmaps.count >= CharacterSetMemory.bitmapLimit { bitmaps.removeAll() }
        bitmaps[set] = made
        lock.unlock()
        return made
    }

    func result(_ operation: CharacterOperation, _ first: CharacterSet, _ second: CharacterSet) -> CharacterSet {
        let question = Question(operation: operation, first: first, second: second)
        lock.lock()
        let known = results[question]
        lock.unlock()
        if let known { return known }
        let made = bitmap(of: first).combined(with: bitmap(of: second), operation.members)
        lock.lock()
        if results.count >= CharacterSetMemory.resultLimit { results.removeAll() }
        results[question] = made
        lock.unlock()
        return made
    }
}

extension CharacterSet {
    /// Whether every member is in the basic plane, where Foundation's
    /// operations are right.
    private var isWithinBasicPlane: Bool {
        for plane: UInt8 in 1...16 where hasMember(inPlane: plane) { return false }
        return true
    }

    /// `union(_:)`: the characters of either set, of every plane.
    ///
    /// Not Apple API, like the rest of these. The standard overlay pins the
    /// member of Apple's name, and its mutating form, to each.
    public func _wsuUnion(_ other: CharacterSet) -> CharacterSet {
        if isWithinBasicPlane, other.isWithinBasicPlane { return union(other) }
        return CharacterSetMemory.shared.result(.union, self, other)
    }

    /// `intersection(_:)`: the characters of both sets.
    public func _wsuIntersection(_ other: CharacterSet) -> CharacterSet {
        if isWithinBasicPlane, other.isWithinBasicPlane { return intersection(other) }
        return CharacterSetMemory.shared.result(.intersection, self, other)
    }

    /// `subtracting(_:)`: the characters of this set that the other lacks.
    public func _wsuSubtracting(_ other: CharacterSet) -> CharacterSet {
        if isWithinBasicPlane, other.isWithinBasicPlane { return subtracting(other) }
        return CharacterSetMemory.shared.result(.subtracting, self, other)
    }

    /// `symmetricDifference(_:)`: the characters of one set and not both.
    public func _wsuSymmetricDifference(_ other: CharacterSet) -> CharacterSet {
        if isWithinBasicPlane, other.isWithinBasicPlane { return symmetricDifference(other) }
        return CharacterSetMemory.shared.result(.symmetricDifference, self, other)
    }

    /// `isSubset(of:)`: whether the other set holds every character of this
    /// one. `isSuperset(of:)` is this with the sets exchanged.
    public func _wsuIsSubset(of other: CharacterSet) -> Bool {
        if isWithinBasicPlane, other.isWithinBasicPlane { return isSubset(of: other) }
        let memory = CharacterSetMemory.shared
        return memory.bitmap(of: self).leavesNothing(with: memory.bitmap(of: other)) { $0 & ~$1 }
    }

    /// `isDisjoint(with:)`: whether the sets share no character.
    public func _wsuIsDisjoint(with other: CharacterSet) -> Bool {
        if isWithinBasicPlane, other.isWithinBasicPlane { return isDisjoint(with: other) }
        let memory = CharacterSetMemory.shared
        return memory.bitmap(of: self).leavesNothing(with: memory.bitmap(of: other)) { $0 & $1 }
    }

    /// `isStrictSubset(of:)`: a subset of the other that is not all of it.
    /// `isStrictSuperset(of:)` is this with the sets exchanged.
    public func _wsuIsStrictSubset(of other: CharacterSet) -> Bool {
        _wsuIsSubset(of: other) && !other._wsuIsSubset(of: self)
    }
}
