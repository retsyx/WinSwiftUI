// `CharacterSet`'s set operations for characters outside the basic plane.
//
// A `CharacterSet` holds Unicode scalars of every plane, and `union`,
// `intersection`, `subtracting`, `symmetricDifference`, `isSubset(of:)`,
// `insert` and `remove` are the operations of `SetAlgebra` on them. Windows
// Foundation's are right in the basic plane and wrong beyond it. Measured,
// every scalar of the result against the operands' members, on 16 sets
// (strings, ranges, predefined and inverted ones) taken two at a time:
// `union` wrong for 114 of 256 pairs, `intersection` for 42, `subtracting`
// for 120, `symmetricDifference` for 132, `isSubset(of:)` for 10. Examples:
// the musical format characters U+1D173 to U+1D17A less the tag characters
// U+E0020 to U+E007F is the empty set; "abc" with U+1D173 to U+1D17A added
// holds none of the eight. Inserting a character of another plane into a set
// made of a string, or into an inverted set, and any change to a set made of
// a range that crosses planes (U+FFF0 to U+1000F), leave other members than
// asked for. Mac code that builds the characters a name may not hold from
// `controlCharacters.union(.newlines).subtracting(...)` then let format
// characters of plane 1 through (LAD's names).
//
// What is right for every one of those sets: `bitmapRepresentation`, the
// set made from one, `inverted`, `==`, and `contains` (but a predefined
// set's in plane 14, see CharacterCategories.swift). The operations here are
// therefore done on the bitmaps, plane by plane: 0 of 1296 pairs and
// operations wrong on the same sets and two more.
//
// The standard overlay pins the operations to these in app modules. Code
// that reaches them through `SetAlgebra` as a generic constraint still gets
// Foundation's, and so do `NSCharacterSet` and `NSMutableCharacterSet`.

import Foundation

/// A character set's bitmap as `bitmapRepresentation` lays it out: 8192
/// bytes for the basic plane, then, for each other plane that has a member,
/// one byte with the plane's number and 8192 bytes.
private struct CharacterBitmap {
    static let planeSize = 8192
    static let planeCount = 17

    let bytes: Data
    /// Where each plane's 8192 bytes start, nil for a plane without one.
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

extension CharacterSet {
    /// `union(_:)`: the characters of either set, of every plane.
    ///
    /// Not Apple API, like the rest of these. The standard overlay pins the
    /// member of Apple's name, and its mutating form, to each.
    public func _wsuUnion(_ other: CharacterSet) -> CharacterSet {
        CharacterBitmap(self).combined(with: CharacterBitmap(other)) { $0 | $1 }
    }

    /// `intersection(_:)`: the characters of both sets.
    public func _wsuIntersection(_ other: CharacterSet) -> CharacterSet {
        CharacterBitmap(self).combined(with: CharacterBitmap(other)) { $0 & $1 }
    }

    /// `subtracting(_:)`: the characters of this set that are not in the other.
    public func _wsuSubtracting(_ other: CharacterSet) -> CharacterSet {
        CharacterBitmap(self).combined(with: CharacterBitmap(other)) { $0 & ~$1 }
    }

    /// `symmetricDifference(_:)`: the characters of one set and not both.
    public func _wsuSymmetricDifference(_ other: CharacterSet) -> CharacterSet {
        CharacterBitmap(self).combined(with: CharacterBitmap(other)) { $0 ^ $1 }
    }

    /// `isSubset(of:)`: whether the other set holds every character of this one.
    public func _wsuIsSubset(of other: CharacterSet) -> Bool {
        CharacterBitmap(self).leavesNothing(with: CharacterBitmap(other)) { $0 & ~$1 }
    }

    /// `isDisjoint(with:)`: whether the sets share no character.
    public func _wsuIsDisjoint(with other: CharacterSet) -> Bool {
        CharacterBitmap(self).leavesNothing(with: CharacterBitmap(other)) { $0 & $1 }
    }

    /// `isStrictSubset(of:)`: a subset that is not the whole of the other.
    public func _wsuIsStrictSubset(of other: CharacterSet) -> Bool {
        let mine = CharacterBitmap(self), theirs = CharacterBitmap(other)
        return mine.leavesNothing(with: theirs) { $0 & ~$1 } && !theirs.leavesNothing(with: mine) { $0 & ~$1 }
    }
}
