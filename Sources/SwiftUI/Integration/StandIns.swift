// Declarations that belong to other shim modules, kept here only until those
// modules declare them. Each one is named and shaped as Apple's, so deleting
// it once its owner exists changes nothing for this module's callers.
//
// DELETE AT INTEGRATION (work package 1.6):
//   CGLineCap, CGLineJoin  ->  WSUCoreGraphics (package 1.5B)

/// The shape of the ends of a stroked line.
public enum CGLineCap: Int32, Sendable {
    case butt = 0
    case round = 1
    case square = 2
}

/// The shape of the corners of a stroked line.
public enum CGLineJoin: Int32, Sendable {
    case miter = 0
    case round = 1
    case bevel = 2
}
