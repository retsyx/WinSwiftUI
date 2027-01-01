// Direct2D, called through its vtables.
//
// `WinSDK.DirectX.Direct2D` carries d2d1.h, but in C that header declares
// each interface only as an opaque name: the method tables exist for C++
// alone. So the methods used here are called by vtable slot, with function
// types written from the order of the methods in d2d1.h. The slot of a method
// is 3 for IUnknown, plus 1 for ID2D1Resource where the interface is a
// resource, plus the methods of each base interface, plus its index in its
// own interface.
//
// The function types use only pointers and plain numbers, never the SDK's
// structures. Structures pass through raw pointers to the Swift mirrors
// below, whose layouts a test checks against the SDK's. (The SDK's colour and
// matrix structures hold unions, and a function type naming them makes this
// compiler fail.) The one structure passed by value, D2D1_POINT_2F, is two
// floats and is named directly.

import WinSDK
import WinSDK.DirectX.Direct2D

/// Placeholders naming the Direct2D interfaces in COMPointer.
package enum D2D {
    package enum Factory {}
    package enum RenderTarget {}
    package enum SolidColorBrush {}
    package enum StrokeStyle {}
    package enum PathGeometry {}
    package enum GeometrySink {}
    package enum Bitmap {}
    package enum Layer {}

    // MARK: Structures, mirrored

    package struct ColorF { var r: Float, g: Float, b: Float, a: Float }
    package struct RectF { var left: Float, top: Float, right: Float, bottom: Float }
    package struct Matrix { var m11: Float, m12: Float, m21: Float, m22: Float, dx: Float, dy: Float }
    package struct BezierSegment { var point1: D2D1_POINT_2F, point2: D2D1_POINT_2F, point3: D2D1_POINT_2F }
    package struct QuadraticBezierSegment { var point1: D2D1_POINT_2F, point2: D2D1_POINT_2F }
    package struct PixelFormat { var format: UInt32, alphaMode: UInt32 }
    package struct BitmapProperties { var pixelFormat: PixelFormat, dpiX: Float, dpiY: Float }
    package struct SizeU { var width: UInt32, height: UInt32 }
    package struct RenderTargetProperties {
        var type: UInt32, pixelFormat: PixelFormat, dpiX: Float, dpiY: Float, usage: UInt32, minLevel: UInt32
    }
    package struct StrokeStyleProperties {
        var startCap: UInt32, endCap: UInt32, dashCap: UInt32, lineJoin: UInt32, miterLimit: Float
        var dashStyle: UInt32, dashOffset: Float
    }
    package struct LayerParameters {
        var contentBounds: RectF
        var geometricMask: UnsafeMutableRawPointer?
        var maskAntialiasMode: UInt32
        var maskTransform: Matrix
        var opacity: Float
        var opacityBrush: UnsafeMutableRawPointer?
        var layerOptions: UInt32
    }

    /// Whether each mirror takes the room of the SDK structure it stands for.
    /// Strides, not sizes: Swift's size leaves out the padding at the end
    /// that C's counts.
    package static var mirrorsMatchTheSDK: Bool {
        MemoryLayout<ColorF>.stride == MemoryLayout<D2D1_COLOR_F>.stride
            && MemoryLayout<RectF>.stride == MemoryLayout<D2D1_RECT_F>.stride
            && MemoryLayout<Matrix>.stride == MemoryLayout<D2D1_MATRIX_3X2_F>.stride
            && MemoryLayout<BezierSegment>.stride == MemoryLayout<D2D1_BEZIER_SEGMENT>.stride
            && MemoryLayout<QuadraticBezierSegment>.stride == MemoryLayout<D2D1_QUADRATIC_BEZIER_SEGMENT>.stride
            && MemoryLayout<BitmapProperties>.stride == MemoryLayout<D2D1_BITMAP_PROPERTIES>.stride
            && MemoryLayout<SizeU>.stride == MemoryLayout<D2D1_SIZE_U>.stride
            && MemoryLayout<RenderTargetProperties>.stride == MemoryLayout<D2D1_RENDER_TARGET_PROPERTIES>.stride
            && MemoryLayout<StrokeStyleProperties>.stride == MemoryLayout<D2D1_STROKE_STYLE_PROPERTIES>.stride
            && MemoryLayout<LayerParameters>.stride == MemoryLayout<D2D1_LAYER_PARAMETERS>.stride
            && MemoryLayout<LayerParameters>.offset(of: \LayerParameters.maskTransform)
                == MemoryLayout<D2D1_LAYER_PARAMETERS>.offset(of: \D2D1_LAYER_PARAMETERS.maskTransform)
            && MemoryLayout<LayerParameters>.offset(of: \LayerParameters.opacityBrush)
                == MemoryLayout<D2D1_LAYER_PARAMETERS>.offset(of: \D2D1_LAYER_PARAMETERS.opacityBrush)
    }

    // MARK: Constants

    static let alphaModePremultiplied: UInt32 = 1   // D2D1_ALPHA_MODE_PREMULTIPLIED
    static let renderTargetSoftware: UInt32 = 1     // D2D1_RENDER_TARGET_TYPE_SOFTWARE
    static let antialiasPerPrimitive: UInt32 = 0    // D2D1_ANTIALIAS_MODE_PER_PRIMITIVE
    static let antialiasAliased: UInt32 = 1         // D2D1_ANTIALIAS_MODE_ALIASED
    static let fillModeAlternate: UInt32 = 0        // D2D1_FILL_MODE_ALTERNATE
    static let fillModeWinding: UInt32 = 1          // D2D1_FILL_MODE_WINDING
    static let figureBeginFilled: UInt32 = 0        // D2D1_FIGURE_BEGIN_FILLED
    static let figureEndOpen: UInt32 = 0            // D2D1_FIGURE_END_OPEN
    static let figureEndClosed: UInt32 = 1          // D2D1_FIGURE_END_CLOSED
    static let interpolationNearest: UInt32 = 0     // D2D1_BITMAP_INTERPOLATION_MODE_NEAREST_NEIGHBOR
    static let interpolationLinear: UInt32 = 1      // D2D1_BITMAP_INTERPOLATION_MODE_LINEAR
    static let dashStyleSolid: UInt32 = 0           // D2D1_DASH_STYLE_SOLID
    static let dashStyleCustom: UInt32 = 5          // D2D1_DASH_STYLE_CUSTOM
    static let capFlat: UInt32 = 0, capSquare: UInt32 = 1, capRound: UInt32 = 2
    static let joinBevel: UInt32 = 1, joinRound: UInt32 = 2, joinMiterOrBevel: UInt32 = 3

    static let infiniteRect = RectF(left: -.greatestFiniteMagnitude, top: -.greatestFiniteMagnitude,
                                    right: .greatestFiniteMagnitude, bottom: .greatestFiniteMagnitude)
    static let identity = Matrix(m11: 1, m12: 0, m21: 0, m22: 1, dx: 0, dy: 0)

    // MARK: The factory

    private static let sharedFactory: Result<COMPointer<Factory>, COMError> = {
        var iid = IID_ID2D1Factory
        do {
            // Multithreaded: render targets made from it may be used on any
            // thread, one at a time.
            return .success(try comCreateRaw("D2D1CreateFactory", as: Factory.self) {
                D2D1CreateFactory(D2D1_FACTORY_TYPE_MULTI_THREADED, &iid, nil, $0)
            })
        } catch let error as COMError {
            return .failure(error)
        } catch {
            return .failure(COMError(result: HResult.fail, call: "D2D1CreateFactory"))
        }
    }()

    /// The process's Direct2D factory.
    package static func factory() throws -> COMPointer<Factory> {
        try sharedFactory.get()
    }
}

// MARK: ID2D1Factory

extension COMPointer where Interface == D2D.Factory {
    /// ID2D1Factory::CreatePathGeometry, slot 10.
    package func makePathGeometry() throws -> COMPointer<D2D.PathGeometry> {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> HRESULT
        return try comCreateRaw("ID2D1Factory::CreatePathGeometry") { comMethod(raw, 10, Method.self)(raw, $0) }
    }

    /// ID2D1Factory::CreateStrokeStyle, slot 11.
    package func makeStrokeStyle(_ properties: D2D.StrokeStyleProperties, dashes: [Float]) throws
        -> COMPointer<D2D.StrokeStyle> {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UnsafeRawPointer, UnsafePointer<Float>?, UInt32,
                                           UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> HRESULT
        var properties = properties
        return try dashes.withUnsafeBufferPointer { dashes in
            try comCreateRaw("ID2D1Factory::CreateStrokeStyle") {
                comMethod(raw, 11, Method.self)(raw, &properties, dashes.isEmpty ? nil : dashes.baseAddress,
                                                UInt32(dashes.count), $0)
            }
        }
    }

    /// ID2D1Factory::CreateWicBitmapRenderTarget, slot 13: a software render
    /// target drawing into a premultiplied BGRA WIC bitmap, one unit a pixel.
    package func makeRenderTarget(drawingInto bitmap: COMPointer<IWICBitmap>) throws -> COMPointer<D2D.RenderTarget> {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, UnsafeRawPointer,
                                           UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> HRESULT
        var properties = D2D.RenderTargetProperties(
            type: D2D.renderTargetSoftware, pixelFormat: D2D.PixelFormat(format: 0, alphaMode: D2D.alphaModePremultiplied),
            dpiX: 96, dpiY: 96, usage: 0, minLevel: 0)
        return try comCreateRaw("ID2D1Factory::CreateWicBitmapRenderTarget") {
            comMethod(raw, 13, Method.self)(raw, bitmap.raw, &properties, $0)
        }
    }
}

// MARK: ID2D1RenderTarget

extension COMPointer where Interface == D2D.RenderTarget {
    /// ID2D1RenderTarget::CreateBitmap, slot 4: a bitmap of premultiplied BGRA pixels.
    package func makeBitmap(width: Int, height: Int, pixels: UnsafeRawPointer, stride: Int) throws
        -> COMPointer<D2D.Bitmap> {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, D2D1_SIZE_U, UnsafeRawPointer?, UInt32,
                                           UnsafeRawPointer, UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> HRESULT
        var properties = D2D.BitmapProperties(
            pixelFormat: D2D.PixelFormat(format: 87 /* DXGI_FORMAT_B8G8R8A8_UNORM */, alphaMode: D2D.alphaModePremultiplied),
            dpiX: 96, dpiY: 96)
        let size = D2D1_SIZE_U(width: UInt32(width), height: UInt32(height))
        return try comCreateRaw("ID2D1RenderTarget::CreateBitmap") {
            comMethod(raw, 4, Method.self)(raw, size, pixels, UInt32(stride), &properties, $0)
        }
    }

    /// ID2D1RenderTarget::CreateSolidColorBrush, slot 8.
    package func makeBrush(_ color: D2D.ColorF) throws -> COMPointer<D2D.SolidColorBrush> {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UnsafeRawPointer, UnsafeRawPointer?,
                                           UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> HRESULT
        var color = color
        return try comCreateRaw("ID2D1RenderTarget::CreateSolidColorBrush") {
            comMethod(raw, 8, Method.self)(raw, &color, nil, $0)
        }
    }

    /// ID2D1RenderTarget::CreateLayer, slot 13.
    package func makeLayer() throws -> COMPointer<D2D.Layer> {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UnsafeRawPointer?,
                                           UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> HRESULT
        return try comCreateRaw("ID2D1RenderTarget::CreateLayer") { comMethod(raw, 13, Method.self)(raw, nil, $0) }
    }

    /// ID2D1RenderTarget::FillRectangle, slot 17.
    package func fill(_ rect: D2D.RectF, brush: COMPointer<D2D.SolidColorBrush>) {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UnsafeRawPointer, UnsafeMutableRawPointer) -> Void
        var rect = rect
        comMethod(raw, 17, Method.self)(raw, &rect, brush.raw)
    }

    /// ID2D1RenderTarget::DrawGeometry, slot 22.
    package func draw(_ geometry: COMPointer<D2D.PathGeometry>, brush: COMPointer<D2D.SolidColorBrush>, width: Float,
                      style: COMPointer<D2D.StrokeStyle>?) {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, UnsafeMutableRawPointer,
                                           Float, UnsafeMutableRawPointer?) -> Void
        comMethod(raw, 22, Method.self)(raw, geometry.raw, brush.raw, width, style?.raw)
    }

    /// ID2D1RenderTarget::FillGeometry, slot 23.
    package func fill(_ geometry: COMPointer<D2D.PathGeometry>, brush: COMPointer<D2D.SolidColorBrush>) {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, UnsafeMutableRawPointer,
                                           UnsafeMutableRawPointer?) -> Void
        comMethod(raw, 23, Method.self)(raw, geometry.raw, brush.raw, nil)
    }

    /// ID2D1RenderTarget::DrawBitmap, slot 26.
    package func draw(_ bitmap: COMPointer<D2D.Bitmap>, in destination: D2D.RectF, opacity: Float,
                      interpolation: UInt32) {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, UnsafeRawPointer?, Float,
                                           UInt32, UnsafeRawPointer?) -> Void
        var destination = destination
        comMethod(raw, 26, Method.self)(raw, bitmap.raw, &destination, opacity, interpolation, nil)
    }

    /// ID2D1RenderTarget::SetTransform, slot 30.
    package func setTransform(_ matrix: D2D.Matrix) {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UnsafeRawPointer) -> Void
        var matrix = matrix
        comMethod(raw, 30, Method.self)(raw, &matrix)
    }

    /// ID2D1RenderTarget::SetAntialiasMode, slot 32.
    package func setAntialiasMode(_ mode: UInt32) {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UInt32) -> Void
        comMethod(raw, 32, Method.self)(raw, mode)
    }

    /// ID2D1RenderTarget::PushLayer, slot 40.
    package func pushLayer(_ parameters: D2D.LayerParameters, _ layer: COMPointer<D2D.Layer>) {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UnsafeRawPointer, UnsafeMutableRawPointer?) -> Void
        var parameters = parameters
        comMethod(raw, 40, Method.self)(raw, &parameters, layer.raw)
    }

    /// ID2D1RenderTarget::PopLayer, slot 41.
    package func popLayer() {
        typealias Method = @convention(c) (UnsafeMutableRawPointer) -> Void
        comMethod(raw, 41, Method.self)(raw)
    }

    /// ID2D1RenderTarget::PushAxisAlignedClip, slot 45.
    package func pushClip(_ rect: D2D.RectF, antialias: UInt32) {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UnsafeRawPointer, UInt32) -> Void
        var rect = rect
        comMethod(raw, 45, Method.self)(raw, &rect, antialias)
    }

    /// ID2D1RenderTarget::PopAxisAlignedClip, slot 46.
    package func popClip() {
        typealias Method = @convention(c) (UnsafeMutableRawPointer) -> Void
        comMethod(raw, 46, Method.self)(raw)
    }

    /// ID2D1RenderTarget::Clear, slot 47: sets every pixel inside the
    /// axis-aligned clip to `color`, replacing what was there.
    package func clear(_ color: D2D.ColorF) {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UnsafeRawPointer?) -> Void
        var color = color
        comMethod(raw, 47, Method.self)(raw, &color)
    }

    /// ID2D1RenderTarget::BeginDraw, slot 48.
    package func beginDraw() {
        typealias Method = @convention(c) (UnsafeMutableRawPointer) -> Void
        comMethod(raw, 48, Method.self)(raw)
    }

    /// ID2D1RenderTarget::EndDraw, slot 49.
    package func endDraw() throws {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<UInt64>?,
                                           UnsafeMutablePointer<UInt64>?) -> HRESULT
        try comCheck(comMethod(raw, 49, Method.self)(raw, nil, nil), "ID2D1RenderTarget::EndDraw")
    }
}

// MARK: Geometry

extension COMPointer where Interface == D2D.PathGeometry {
    /// ID2D1PathGeometry::Open, slot 17 (after ID2D1Geometry's thirteen methods).
    package func open() throws -> COMPointer<D2D.GeometrySink> {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> HRESULT
        return try comCreateRaw("ID2D1PathGeometry::Open") { comMethod(raw, 17, Method.self)(raw, $0) }
    }
}

extension COMPointer where Interface == D2D.GeometrySink {
    /// ID2D1SimplifiedGeometrySink::SetFillMode, slot 3.
    package func setFillMode(_ mode: UInt32) {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UInt32) -> Void
        comMethod(raw, 3, Method.self)(raw, mode)
    }

    /// ID2D1SimplifiedGeometrySink::BeginFigure, slot 5.
    package func beginFigure(at point: D2D1_POINT_2F) {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, D2D1_POINT_2F, UInt32) -> Void
        comMethod(raw, 5, Method.self)(raw, point, D2D.figureBeginFilled)
    }

    /// ID2D1SimplifiedGeometrySink::EndFigure, slot 8.
    package func endFigure(closed: Bool) {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UInt32) -> Void
        comMethod(raw, 8, Method.self)(raw, closed ? D2D.figureEndClosed : D2D.figureEndOpen)
    }

    /// ID2D1SimplifiedGeometrySink::Close, slot 9.
    package func close() throws {
        typealias Method = @convention(c) (UnsafeMutableRawPointer) -> HRESULT
        try comCheck(comMethod(raw, 9, Method.self)(raw), "ID2D1GeometrySink::Close")
    }

    /// ID2D1GeometrySink::AddLine, slot 10.
    package func addLine(to point: D2D1_POINT_2F) {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, D2D1_POINT_2F) -> Void
        comMethod(raw, 10, Method.self)(raw, point)
    }

    /// ID2D1GeometrySink::AddBezier, slot 11.
    package func addBezier(_ segment: D2D.BezierSegment) {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UnsafeRawPointer) -> Void
        var segment = segment
        comMethod(raw, 11, Method.self)(raw, &segment)
    }

    /// ID2D1GeometrySink::AddQuadraticBezier, slot 12.
    package func addQuadraticBezier(_ segment: D2D.QuadraticBezierSegment) {
        typealias Method = @convention(c) (UnsafeMutableRawPointer, UnsafeRawPointer) -> Void
        var segment = segment
        comMethod(raw, 12, Method.self)(raw, &segment)
    }
}
