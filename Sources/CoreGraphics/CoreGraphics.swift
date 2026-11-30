// WSUCoreGraphics: stands in for Apple's CoreGraphics.
//
// CGFloat, CGPoint, CGSize and CGRect already live in Windows Foundation and
// are re-exported from there.
// Owner: work package 1.5B. This file is the cross-module spine; expand freely.

@_exported import Foundation

public struct CGVector: Hashable, Sendable {
    public var dx: CGFloat
    public var dy: CGFloat
    public init(dx: CGFloat, dy: CGFloat) { self.dx = dx; self.dy = dy }
    public init() { self.dx = 0; self.dy = 0 }
}

public struct CGAffineTransform: Hashable, Sendable {
    public var a: CGFloat, b: CGFloat, c: CGFloat, d: CGFloat, tx: CGFloat, ty: CGFloat
    public init(a: CGFloat, b: CGFloat, c: CGFloat, d: CGFloat, tx: CGFloat, ty: CGFloat) {
        self.a = a; self.b = b; self.c = c; self.d = d; self.tx = tx; self.ty = ty
    }
    public static let identity = CGAffineTransform(a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0)
}

public final class CGColorSpace {}
public final class CGColor {}
public final class CGImage {}
public final class CGContext {}
public final class CGDataProvider {}
public class CGPath {}
public final class CGMutablePath: CGPath {}
