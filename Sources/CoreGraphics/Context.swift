// CGContext: a two-dimensional drawing destination.
//
// Nothing here draws yet. Every member traps with its name until the drawing
// backend exists.

import ShimSupport

/// A drawing destination with a graphics state: a transform, a clip, colours
/// and line settings, and a current path.
public final class CGContext {
    /// A context that draws into a bitmap. With nil `data` the context
    /// allocates the pixels itself.
    public init?(data: UnsafeMutableRawPointer?, width: Int, height: Int, bitsPerComponent: Int, bytesPerRow: Int,
                 space: CGColorSpace, bitmapInfo: UInt32) {
        unimplemented()
    }

    // MARK: Graphics state

    public func saveGState() { unimplemented() }
    public func restoreGState() { unimplemented() }

    public func scaleBy(x sx: CGFloat, y sy: CGFloat) { unimplemented() }
    public func translateBy(x tx: CGFloat, y ty: CGFloat) { unimplemented() }
    public func rotate(by angle: CGFloat) { unimplemented() }
    public func concatenate(_ transform: CGAffineTransform) { unimplemented() }

    /// The current transformation matrix.
    public var ctm: CGAffineTransform { unimplemented() }

    /// The transform from user space to device pixels.
    public var userSpaceToDeviceSpaceTransform: CGAffineTransform { unimplemented() }

    public func convertToDeviceSpace(_ point: CGPoint) -> CGPoint { unimplemented() }
    public func convertToUserSpace(_ point: CGPoint) -> CGPoint { unimplemented() }
    public func convertToDeviceSpace(_ rect: CGRect) -> CGRect { unimplemented() }
    public func convertToUserSpace(_ rect: CGRect) -> CGRect { unimplemented() }

    public func setLineWidth(_ width: CGFloat) { unimplemented() }
    public func setLineCap(_ cap: CGLineCap) { unimplemented() }
    public func setLineJoin(_ join: CGLineJoin) { unimplemented() }
    public func setMiterLimit(_ limit: CGFloat) { unimplemented() }
    public func setLineDash(phase: CGFloat, lengths: [CGFloat]) { unimplemented() }
    public func setFlatness(_ flatness: CGFloat) { unimplemented() }
    public func setAlpha(_ alpha: CGFloat) { unimplemented() }
    public func setBlendMode(_ mode: CGBlendMode) { unimplemented() }
    public func setShouldAntialias(_ shouldAntialias: Bool) { unimplemented() }
    public func setAllowsAntialiasing(_ allowsAntialiasing: Bool) { unimplemented() }
    public func setRenderingIntent(_ intent: CGColorRenderingIntent) { unimplemented() }

    /// The quality of image resampling.
    public var interpolationQuality: CGInterpolationQuality {
        get { unimplemented() }
        set { unimplemented() }
    }

    public func setShadow(offset: CGSize, blur: CGFloat, color: CGColor?) { unimplemented() }
    public func setShadow(offset: CGSize, blur: CGFloat) { unimplemented() }

    // MARK: Colours

    public func setFillColor(_ color: CGColor) { unimplemented() }
    public func setStrokeColor(_ color: CGColor) { unimplemented() }
    public func setFillColorSpace(_ space: CGColorSpace) { unimplemented() }
    public func setStrokeColorSpace(_ space: CGColorSpace) { unimplemented() }
    public func setFillColor(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) { unimplemented() }
    public func setStrokeColor(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) { unimplemented() }
    public func setFillColor(gray: CGFloat, alpha: CGFloat) { unimplemented() }
    public func setStrokeColor(gray: CGFloat, alpha: CGFloat) { unimplemented() }

    // MARK: The current path

    public func beginPath() { unimplemented() }
    public func move(to point: CGPoint) { unimplemented() }
    public func addLine(to point: CGPoint) { unimplemented() }
    public func addCurve(to end: CGPoint, control1: CGPoint, control2: CGPoint) { unimplemented() }
    public func addQuadCurve(to end: CGPoint, control: CGPoint) { unimplemented() }
    public func closePath() { unimplemented() }
    public func addRect(_ rect: CGRect) { unimplemented() }
    public func addRects(_ rects: [CGRect]) { unimplemented() }
    public func addLines(between points: [CGPoint]) { unimplemented() }
    public func addEllipse(in rect: CGRect) { unimplemented() }
    public func addArc(center: CGPoint, radius: CGFloat, startAngle: CGFloat, endAngle: CGFloat, clockwise: Bool) {
        unimplemented()
    }
    public func addArc(tangent1End: CGPoint, tangent2End: CGPoint, radius: CGFloat) { unimplemented() }
    public func addPath(_ path: CGPath) { unimplemented() }
    public func replacePathWithStrokedPath() { unimplemented() }

    public var isPathEmpty: Bool { unimplemented() }
    public var currentPointOfPath: CGPoint { unimplemented() }
    public var boundingBoxOfPath: CGRect { unimplemented() }

    /// A copy of the current path.
    public var path: CGPath? { unimplemented() }

    public func pathContains(_ point: CGPoint, mode: CGPathDrawingMode) -> Bool { unimplemented() }

    // MARK: Painting

    public func drawPath(using mode: CGPathDrawingMode) { unimplemented() }
    public func fillPath(using rule: CGPathFillRule = .winding) { unimplemented() }
    public func strokePath() { unimplemented() }
    public func fill(_ rect: CGRect) { unimplemented() }
    public func fill(_ rects: [CGRect]) { unimplemented() }
    public func stroke(_ rect: CGRect) { unimplemented() }
    public func stroke(_ rect: CGRect, width: CGFloat) { unimplemented() }
    public func clear(_ rect: CGRect) { unimplemented() }
    public func fillEllipse(in rect: CGRect) { unimplemented() }
    public func strokeEllipse(in rect: CGRect) { unimplemented() }
    public func strokeLineSegments(between points: [CGPoint]) { unimplemented() }

    /// Draws an image into a rectangle, scaling it to fit, or tiling it.
    public func draw(_ image: CGImage, in rect: CGRect, byTiling: Bool = false) { unimplemented() }

    // MARK: Clipping

    public func clip(using rule: CGPathFillRule = .winding) { unimplemented() }
    public func clip(to rect: CGRect) { unimplemented() }
    public func clip(to rects: [CGRect]) { unimplemented() }
    public func clip(to rect: CGRect, mask: CGImage) { unimplemented() }
    public func resetClip() { unimplemented() }
    public var boundingBoxOfClipPath: CGRect { unimplemented() }

    // MARK: Transparency layers and output

    /// Apple's `auxiliaryInfo` is a CFDictionary.
    public func beginTransparencyLayer(auxiliaryInfo: NSDictionary?) { unimplemented() }
    public func endTransparencyLayer() { unimplemented() }
    public func flush() { unimplemented() }
    public func synchronize() { unimplemented() }

    // MARK: Bitmap contexts

    /// An image of the bitmap's current contents.
    public func makeImage() -> CGImage? { unimplemented() }

    public var data: UnsafeMutableRawPointer? { unimplemented() }
    public var width: Int { unimplemented() }
    public var height: Int { unimplemented() }
    public var bitsPerComponent: Int { unimplemented() }
    public var bitsPerPixel: Int { unimplemented() }
    public var bytesPerRow: Int { unimplemented() }
    public var colorSpace: CGColorSpace? { unimplemented() }
    public var alphaInfo: CGImageAlphaInfo { unimplemented() }
    public var bitmapInfo: CGBitmapInfo { unimplemented() }
}
