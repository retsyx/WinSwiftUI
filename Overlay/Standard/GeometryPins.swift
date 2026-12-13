// Rectangles, compared as Core Graphics compares them.
//
// Windows Foundation's `CGRect.contains(_:)` asks whether the union of the
// two rectangles is the first. Rounding can make that union differ in the
// last digits from a rectangle that holds the other whole: far from the
// origin, a highlight inside a line of text is said to lie outside it. A
// Mac compares the edges.

import Foundation

extension CGRect {
    /// Whether the rectangle holds `rect2` whole: every edge of `rect2` on
    /// or inside its own. A null rectangle holds none and is held by none.
    func contains(_ rect2: CGRect) -> Bool {
        if isNull || rect2.isNull { return false }
        let outer = standardized, inner = rect2.standardized
        return outer.minX <= inner.minX && outer.minY <= inner.minY && inner.maxX <= outer.maxX && inner.maxY <= outer.maxY
    }
}
