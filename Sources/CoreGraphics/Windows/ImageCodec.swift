// Decoding and encoding image files with Windows Imaging Component.
//
// ImageIO's sources and destinations and CGImage's PNG and JPEG initialisers
// all come here. Nothing here keeps a WIC object after it returns: a decoder
// lives for one call over bytes the caller keeps, and what comes out is a
// CGImage holding its own pixels.

import WinSDK
import ShimSupport

/// Windows Imaging Component: the factory every WIC object comes from.
package enum WIC {
    /// A new imaging factory. Cheap once the codec library is loaded; made per
    /// call so that no WIC object crosses threads.
    package static func factory() throws -> COMPointer<IWICImagingFactory> {
        COMRuntime.prepare()
        var clsid = CLSID_WICImagingFactory2
        var iid = IID_IWICImagingFactory
        return try comCreate("CoCreateInstance(CLSID_WICImagingFactory2)") { result in
            result.withMemoryRebound(to: LPVOID?.self, capacity: 1) {
                CoCreateInstance(&clsid, nil, DWORD(CLSCTX_INPROC_SERVER.rawValue), &iid, $0)
            }
        }
    }
}

extension COMPointer where Interface == IWICImagingFactory {
    var methods: IWICImagingFactoryVtbl { pointer.pointee.lpVtbl.pointee }

    /// A WIC bitmap holding a copy of `bytes`.
    func bitmap(width: Int, height: Int, format: GUID, stride: Int,
                bytes: UnsafeRawBufferPointer) throws -> COMPointer<IWICBitmap> {
        var format = format
        let base = UnsafeMutablePointer(mutating: bytes.baseAddress!.assumingMemoryBound(to: UInt8.self))
        return try comCreate("IWICImagingFactory::CreateBitmapFromMemory") {
            methods.CreateBitmapFromMemory(pointer, UINT(width), UINT(height), &format, UINT(stride),
                                           UINT(bytes.count), base, $0)
        }
    }

    /// A converter from `source` to `format`.
    func converter(_ source: UnsafeMutablePointer<IWICBitmapSource>, to format: GUID,
                   palette: COMPointer<IWICPalette>? = nil) throws -> COMPointer<IWICFormatConverter> {
        let converter = try comCreate("IWICImagingFactory::CreateFormatConverter") {
            methods.CreateFormatConverter(pointer, $0)
        }
        var format = format
        let methods = converter.pointer.pointee.lpVtbl.pointee
        try comCheck(methods.Initialize(converter.pointer, source, &format, WICBitmapDitherTypeNone, palette?.pointer, 0,
                                        WICBitmapPaletteTypeCustom), "IWICFormatConverter::Initialize")
        return converter
    }

    /// A scaler of `source` to a new size.
    func scaler(_ source: UnsafeMutablePointer<IWICBitmapSource>, width: Int, height: Int) throws
        -> COMPointer<IWICBitmapScaler> {
        let scaler = try comCreate("IWICImagingFactory::CreateBitmapScaler") {
            methods.CreateBitmapScaler(pointer, $0)
        }
        try comCheck(scaler.pointer.pointee.lpVtbl.pointee.Initialize(scaler.pointer, source, UINT(width), UINT(height),
                                                                      WICBitmapInterpolationModeFant),
                     "IWICBitmapScaler::Initialize")
        return scaler
    }
}

/// Any COM pointer to an interface deriving from IWICBitmapSource, seen as one.
func bitmapSource<T>(_ object: COMPointer<T>) -> UnsafeMutablePointer<IWICBitmapSource> {
    object.raw.assumingMemoryBound(to: IWICBitmapSource.self)
}

/// Copies every pixel of `source` into a new buffer, rows `stride` bytes apart.
func copyPixels(_ source: UnsafeMutablePointer<IWICBitmapSource>, width: Int, height: Int,
                bytesPerPixel: Int) throws -> (bytes: [UInt8], stride: Int) {
    let stride = width * bytesPerPixel
    var bytes = [UInt8](repeating: 0, count: stride * height)
    try bytes.withUnsafeMutableBufferPointer { buffer in
        try comCheck(source.pointee.lpVtbl.pointee.CopyPixels(source, nil, UINT(stride), UINT(buffer.count),
                                                              buffer.baseAddress),
                     "IWICBitmapSource::CopyPixels")
    }
    return (bytes, stride)
}

/// The size of a bitmap source.
func sourceSize(_ source: UnsafeMutablePointer<IWICBitmapSource>) throws -> (width: Int, height: Int) {
    var width: UINT = 0, height: UINT = 0
    try comCheck(source.pointee.lpVtbl.pointee.GetSize(source, &width, &height), "IWICBitmapSource::GetSize")
    return (Int(width), Int(height))
}

/// The image file formats, by uniform type identifier and WIC container.
package struct ImageFormat: Sendable {
    package let identifier: String
    /// Other identifiers that name the same format when writing.
    package let aliases: [String]
    package let container: GUID
    /// Whether the format stores an alpha channel.
    package let storesAlpha: Bool
    /// Whether the encoder takes a compression quality.
    package let lossy: Bool
    /// Whether the format can carry an orientation in its metadata.
    package let storesOrientation: Bool

    package static let png = ImageFormat(identifier: "public.png", aliases: [], container: GUID_ContainerFormatPng,
                                         storesAlpha: true, lossy: false, storesOrientation: true)
    package static let jpeg = ImageFormat(identifier: "public.jpeg", aliases: ["public.jpg"],
                                          container: GUID_ContainerFormatJpeg,
                                          storesAlpha: false, lossy: true, storesOrientation: true)
    package static let tiff = ImageFormat(identifier: "public.tiff", aliases: [], container: GUID_ContainerFormatTiff,
                                          storesAlpha: true, lossy: false, storesOrientation: true)
    package static let gif = ImageFormat(identifier: "com.compuserve.gif", aliases: [], container: GUID_ContainerFormatGif,
                                         storesAlpha: true, lossy: false, storesOrientation: false)
    package static let bmp = ImageFormat(identifier: "com.microsoft.bmp", aliases: [], container: GUID_ContainerFormatBmp,
                                         storesAlpha: true, lossy: false, storesOrientation: false)
    package static let heic = ImageFormat(identifier: "public.heic", aliases: ["public.heif"],
                                          container: GUID_ContainerFormatHeif,
                                          storesAlpha: false, lossy: true, storesOrientation: true)
    package static let webp = ImageFormat(identifier: "org.webmproject.webp", aliases: [],
                                          container: GUID_ContainerFormatWebp,
                                          storesAlpha: true, lossy: true, storesOrientation: false)
    package static let ico = ImageFormat(identifier: "com.microsoft.ico", aliases: [], container: GUID_ContainerFormatIco,
                                         storesAlpha: true, lossy: false, storesOrientation: false)

    package static let dds = ImageFormat(identifier: "com.microsoft.dds", aliases: [], container: GUID_ContainerFormatDds,
                                         storesAlpha: true, lossy: false, storesOrientation: false)

    package static let all: [ImageFormat] = [.png, .jpeg, .tiff, .gif, .bmp, .heic, .webp, .ico, .dds]

    /// The format with a container GUID.
    package static func containing(_ container: GUID) -> ImageFormat? {
        all.first { sameGUID($0.container, container) }
    }

    /// The format a uniform type identifier names.
    package static func named(_ identifier: String) -> ImageFormat? {
        all.first { $0.identifier == identifier || $0.aliases.contains(identifier) }
    }

    /// The identifiers of the formats this machine can decode.
    package static func decodable() -> [String] {
        guard let factory = try? WIC.factory() else { return [] }
        return all.filter { format in
            var container = format.container
            var decoder: UnsafeMutablePointer<IWICBitmapDecoder>?
            guard factory.methods.CreateDecoder(factory.pointer, &container, nil, &decoder) >= 0, let decoder else {
                return false
            }
            _ = decoder.pointee.lpVtbl.pointee.Release(decoder)
            return true
        }.map(\.identifier)
    }

    /// The identifiers of the formats this machine can encode.
    package static func encodable() -> [String] {
        all.filter(\.canEncode).map(\.identifier)
    }

    /// Whether this machine has an encoder for the format.
    package var canEncode: Bool {
        guard let factory = try? WIC.factory() else { return false }
        var container = container
        var encoder: UnsafeMutablePointer<IWICBitmapEncoder>?
        guard factory.methods.CreateEncoder(factory.pointer, &container, nil, &encoder) >= 0, let encoder else {
            return false
        }
        _ = encoder.pointee.lpVtbl.pointee.Release(encoder)
        return true
    }
}

/// What the properties of an image in a file say.
package struct ImageFrameInfo: Sendable {
    package var width: Int
    package var height: Int
    package var dpiX: Double
    package var dpiY: Double
    /// The EXIF orientation, 1 to 8, when the file states one.
    package var orientation: Int?
    /// Bits in each colour component.
    package var depth: Int
    package var model: CGColorSpaceModel
    package var hasAlpha: Bool
}

/// How a thumbnail is made.
package struct ThumbnailRequest: Sendable {
    /// The largest width or height; nil for no limit.
    package var maxPixelSize: Int?
    /// Make it from the full image even when the file has a thumbnail.
    package var fromImageAlways: Bool
    /// Make it from the full image when the file has no thumbnail.
    package var fromImageIfAbsent: Bool
    /// Turn it upright as the image's orientation says.
    package var withTransform: Bool

    package init(maxPixelSize: Int?, fromImageAlways: Bool, fromImageIfAbsent: Bool, withTransform: Bool) {
        self.maxPixelSize = maxPixelSize
        self.fromImageAlways = fromImageAlways
        self.fromImageIfAbsent = fromImageIfAbsent
        self.withTransform = withTransform
    }
}

/// A WIC decoder over bytes, for the length of one call to `ImageDecoder.open`.
package final class ImageDecoder {
    let factory: COMPointer<IWICImagingFactory>
    let decoder: COMPointer<IWICBitmapDecoder>
    /// For PNG data, whether it has a pHYs chunk (see `statesResolution`).
    private let pngHasResolution: Bool

    private init(factory: COMPointer<IWICImagingFactory>, decoder: COMPointer<IWICBitmapDecoder>, pngHasResolution: Bool) {
        self.factory = factory
        self.decoder = decoder
        self.pngHasResolution = pngHasResolution
    }

    /// Whether PNG bytes have a pHYs chunk before their image data.
    private static func pngHasPhysicalSize(_ bytes: UnsafeRawBufferPointer) -> Bool {
        guard bytes.count > 8, bytes[0] == 0x89, bytes[1] == 0x50 else { return false }
        var offset = 8
        while offset + 8 <= bytes.count {
            let length = Int(bytes[offset]) << 24 | Int(bytes[offset + 1]) << 16 | Int(bytes[offset + 2]) << 8
                | Int(bytes[offset + 3])
            let type = String(decoding: bytes[(offset + 4)..<(offset + 8)], as: UTF8.self)
            if type == "pHYs" { return true }
            if type == "IDAT" || type == "IEND" || length < 0 { return false }
            offset += 12 + length
        }
        return false
    }

    /// Calls `body` with a decoder for `data`. Throws a COMError whose result
    /// is `HResult.componentNotFound` when no codec recognises the data.
    package static func open<T>(_ data: Data, _ body: (ImageDecoder) throws -> T) throws -> T {
        try data.withUnsafeBytes { buffer -> T in
            guard let base = buffer.baseAddress, buffer.count > 0 else {
                throw COMError(result: HResult.componentNotFound, call: "decoding empty data")
            }
            let factory = try WIC.factory()
            let stream = try comCreate("IWICImagingFactory::CreateStream") {
                factory.methods.CreateStream(factory.pointer, $0)
            }
            // The stream reads `buffer` in place; it and the decoder are gone
            // before `withUnsafeBytes` returns.
            try comCheck(stream.pointer.pointee.lpVtbl.pointee.InitializeFromMemory(
                stream.pointer, UnsafeMutablePointer(mutating: base.assumingMemoryBound(to: UInt8.self)),
                DWORD(buffer.count)), "IWICStream::InitializeFromMemory")
            let decoder = try comCreate("IWICImagingFactory::CreateDecoderFromStream") {
                factory.methods.CreateDecoderFromStream(factory.pointer, stream.raw.assumingMemoryBound(to: IStream.self),
                                                        nil, WICDecodeMetadataCacheOnDemand, $0)
            }
            return try body(ImageDecoder(factory: factory, decoder: decoder,
                                         pngHasResolution: pngHasPhysicalSize(UnsafeRawBufferPointer(buffer))))
        }
    }

    private var methods: IWICBitmapDecoderVtbl { decoder.pointer.pointee.lpVtbl.pointee }

    /// The uniform type identifier of the container, or nil for a format
    /// without one here.
    package var typeIdentifier: String? {
        var container = GUID()
        guard methods.GetContainerFormat(decoder.pointer, &container) >= 0 else { return nil }
        return ImageFormat.containing(container)?.identifier
    }

    /// The number of images.
    package var frameCount: Int {
        var count: UINT = 0
        guard methods.GetFrameCount(decoder.pointer, &count) >= 0 else { return 0 }
        return Int(count)
    }

    private func frame(_ index: Int) throws -> COMPointer<IWICBitmapFrameDecode> {
        try comCreate("IWICBitmapDecoder::GetFrame") { methods.GetFrame(decoder.pointer, UINT(index), $0) }
    }

    /// The properties of the image at `index`.
    package func info(at index: Int) throws -> ImageFrameInfo {
        try info(of: frame(index))
    }

    private func info(of frame: COMPointer<IWICBitmapFrameDecode>) throws -> ImageFrameInfo {
        let methods = frame.pointer.pointee.lpVtbl.pointee
        let (width, height) = try sourceSize(bitmapSource(frame))
        var dpiX: Double = 72, dpiY: Double = 72
        if statesResolution(frame) { _ = methods.GetResolution(frame.pointer, &dpiX, &dpiY) }
        var format = GUID()
        try comCheck(methods.GetPixelFormat(frame.pointer, &format), "IWICBitmapFrameDecode::GetPixelFormat")
        let pixel = try pixelFormat(format, of: frame)
        return ImageFrameInfo(width: width, height: height, dpiX: Self.tidy(dpiX), dpiY: Self.tidy(dpiY),
                              orientation: orientation(of: frame), depth: pixel.depth, model: pixel.model,
                              hasAlpha: pixel.hasAlpha)
    }

    /// Resolutions stored as pixels per metre come back a hair off the
    /// whole number they were written as.
    private static func tidy(_ dpi: Double) -> Double {
        let whole = dpi.rounded()
        return abs(dpi - whole) < 0.05 ? whole : dpi
    }

    /// Whether the file states the frame's resolution. WIC reports 96 dots
    /// an inch for a PNG without a pHYs chunk and for any GIF, where Apple's
    /// ImageIO reports no resolution and AppKit takes 72. So those are 72
    /// here (added by work package 5.2, for AppKit's sizes in points). Other
    /// formats report what WIC reads.
    private func statesResolution(_ frame: COMPointer<IWICBitmapFrameDecode>) -> Bool {
        switch typeIdentifier {
        case "com.compuserve.gif":
            return false
        case "public.png":
            // WIC has no metadata block for pHYs: the chunk is looked for in the bytes.
            return pngHasResolution
        default:
            return true
        }
    }

    private func orientation(of frame: COMPointer<IWICBitmapFrameDecode>) -> Int? {
        var reader: UnsafeMutablePointer<IWICMetadataQueryReader>?
        guard frame.pointer.pointee.lpVtbl.pointee.GetMetadataQueryReader(frame.pointer, &reader) >= 0,
              let reader else { return nil }
        defer { _ = reader.pointee.lpVtbl.pointee.Release(reader) }
        var value = PROPVARIANT()
        let name = wideString("System.Photo.Orientation")
        guard reader.pointee.lpVtbl.pointee.GetMetadataByName(reader, name, &value) >= 0 else { return nil }
        defer { _ = PropVariantClear(&value) }
        guard value.vt == VARTYPE(VT_UI2.rawValue), (1...8).contains(Int(value.uiVal)) else { return nil }
        return Int(value.uiVal)
    }

    private static let grayFormats = [GUID_WICPixelFormatBlackWhite, GUID_WICPixelFormat2bppGray,
                                      GUID_WICPixelFormat4bppGray, GUID_WICPixelFormat8bppGray,
                                      GUID_WICPixelFormat16bppGray, GUID_WICPixelFormat16bppGrayFixedPoint,
                                      GUID_WICPixelFormat16bppGrayHalf, GUID_WICPixelFormat32bppGrayFloat,
                                      GUID_WICPixelFormat32bppGrayFixedPoint]
    private static let cmykFormats = [GUID_WICPixelFormat32bppCMYK, GUID_WICPixelFormat64bppCMYK,
                                      GUID_WICPixelFormat40bppCMYKAlpha, GUID_WICPixelFormat80bppCMYKAlpha]
    private static let indexedFormats = [GUID_WICPixelFormat1bppIndexed, GUID_WICPixelFormat2bppIndexed,
                                         GUID_WICPixelFormat4bppIndexed, GUID_WICPixelFormat8bppIndexed]

    /// Colour model, component depth and alpha of a WIC pixel format.
    private func pixelFormat(_ format: GUID, of frame: COMPointer<IWICBitmapFrameDecode>) throws
        -> (model: CGColorSpaceModel, depth: Int, hasAlpha: Bool) {
        var format = format
        let component = try comCreate("IWICImagingFactory::CreateComponentInfo") { (result: UnsafeMutablePointer<UnsafeMutablePointer<IWICComponentInfo>?>) in
            factory.methods.CreateComponentInfo(factory.pointer, &format, result)
        }
        guard let info = component.query(IID_IWICPixelFormatInfo2, as: IWICPixelFormatInfo2.self) else {
            throw COMError(result: HResult.fail, call: "IWICComponentInfo::QueryInterface(IWICPixelFormatInfo2)")
        }
        let methods = info.pointer.pointee.lpVtbl.pointee
        var bits: UINT = 0, channels: UINT = 0
        var transparency: WindowsBool = false
        try comCheck(methods.GetBitsPerPixel(info.pointer, &bits), "IWICPixelFormatInfo::GetBitsPerPixel")
        try comCheck(methods.GetChannelCount(info.pointer, &channels), "IWICPixelFormatInfo::GetChannelCount")
        _ = methods.SupportsTransparency(info.pointer, &transparency)
        let depth = Int(bits) / max(1, Int(channels))
        if Self.indexedFormats.contains(where: { sameGUID($0, format) }) {
            // The palette decides: its colours may be gray, and some may be transparent.
            let palette = try comCreate("IWICImagingFactory::CreatePalette") { factory.methods.CreatePalette(factory.pointer, $0) }
            let paletteMethods = palette.pointer.pointee.lpVtbl.pointee
            guard frame.pointer.pointee.lpVtbl.pointee.CopyPalette(frame.pointer, palette.pointer) >= 0 else {
                return (.rgb, depth, transparency.boolValue)
            }
            var hasAlpha: WindowsBool = false, isGray: WindowsBool = false
            _ = paletteMethods.HasAlpha(palette.pointer, &hasAlpha)
            _ = paletteMethods.IsGrayscale(palette.pointer, &isGray)
            return (isGray.boolValue ? .monochrome : .rgb, depth, hasAlpha.boolValue)
        }
        if Self.grayFormats.contains(where: { sameGUID($0, format) }) {
            return (.monochrome, depth, false)
        }
        if Self.cmykFormats.contains(where: { sameGUID($0, format) }) {
            return (.cmyk, depth, transparency.boolValue)
        }
        return (.rgb, depth, transparency.boolValue)
    }

    /// The image at `index`, decoded in full. Colour images come back as
    /// 8-bit RGBA with straight alpha, or RGB and an unused byte when they
    /// have no alpha; gray images without alpha as 8-bit gray. `subsample`,
    /// 2, 4 or 8, shrinks the image by that factor.
    package func image(at index: Int, subsample: Int = 1) throws -> CGImage {
        let frame = try frame(index)
        let info = try info(of: frame)
        var source = bitmapSource(frame)
        var keep: [AnyObject] = [frame]
        var width = info.width, height = info.height
        if subsample > 1 {
            width = max(1, (width + subsample - 1) / subsample)
            height = max(1, (height + subsample - 1) / subsample)
            let scaler = try factory.scaler(source, width: width, height: height)
            keep.append(scaler)
            source = bitmapSource(scaler)
        }
        defer { withExtendedLifetime(keep) {} }
        if info.model == .monochrome, !info.hasAlpha {
            let converter = try factory.converter(source, to: GUID_WICPixelFormat8bppGray)
            let (bytes, stride) = try copyPixels(bitmapSource(converter), width: width, height: height, bytesPerPixel: 1)
            return CGImage.decoded(width: width, height: height, bytes: bytes, stride: stride, layout: .gray)
        }
        let converter = try factory.converter(source, to: GUID_WICPixelFormat32bppBGRA)
        let (bgra, stride) = try copyPixels(bitmapSource(converter), width: width, height: height, bytesPerPixel: 4)
        let layout: PixelLayout = info.hasAlpha ? .rgba : .rgbx
        var bytes = [UInt8](repeating: 0, count: bgra.count)
        bgra.withUnsafeBytes { input in
            bytes.withUnsafeMutableBytes { output in
                PixelLayout.convert(width: width, height: height, from: input.baseAddress!, sourceStride: stride,
                                    sourceLayout: info.hasAlpha ? .bgra : .bgrx,
                                    to: output.baseAddress!, targetStride: stride, targetLayout: layout)
            }
        }
        return CGImage.decoded(width: width, height: height, bytes: bytes, stride: stride, layout: layout)
    }

    /// A thumbnail of the image at `index`, or nil when the request allows
    /// only an embedded thumbnail and the file has none. Colour thumbnails
    /// come back as premultiplied BGRA (or BGR and an unused byte), gray ones
    /// without alpha as 8-bit gray.
    package func thumbnail(at index: Int, _ request: ThumbnailRequest) throws -> CGImage? {
        let frame = try frame(index)
        let info = try info(of: frame)
        var keep: [AnyObject] = [frame]
        var source = bitmapSource(frame)
        if !request.fromImageAlways {
            var embedded: UnsafeMutablePointer<IWICBitmapSource>?
            if frame.pointer.pointee.lpVtbl.pointee.GetThumbnail(frame.pointer, &embedded) >= 0, let embedded {
                let owned = COMPointer<IWICBitmapSource>(owning: UnsafeMutableRawPointer(embedded))
                keep.append(owned)
                source = owned.pointer
            } else if !request.fromImageIfAbsent {
                return nil
            }
        }
        defer { withExtendedLifetime(keep) {} }
        let (fullWidth, fullHeight) = try sourceSize(source)
        var width = fullWidth, height = fullHeight
        if let limit = request.maxPixelSize, limit > 0, max(width, height) > limit {
            let scale = Double(limit) / Double(max(width, height))
            width = max(1, Int((Double(width) * scale).rounded()))
            height = max(1, Int((Double(height) * scale).rounded()))
        }
        let gray = info.model == .monochrome && !info.hasAlpha
        let converter = try factory.converter(source, to: gray ? GUID_WICPixelFormat8bppGray
                                                               : GUID_WICPixelFormat32bppPBGRA)
        keep.append(converter)
        var scaled = bitmapSource(converter)
        if width != fullWidth || height != fullHeight {
            let scaler = try factory.scaler(scaled, width: width, height: height)
            keep.append(scaler)
            scaled = bitmapSource(scaler)
        }
        let bytesPerPixel = gray ? 1 : 4
        var (bytes, stride) = try copyPixels(scaled, width: width, height: height, bytesPerPixel: bytesPerPixel)
        if request.withTransform, let orientation = info.orientation, orientation != 1 {
            (bytes, width, height) = Self.upright(bytes, width: width, height: height, bytesPerPixel: bytesPerPixel,
                                                  orientation: orientation)
            stride = width * bytesPerPixel
        }
        let layout: PixelLayout = gray ? .gray : info.hasAlpha ? .pbgra : .bgrx
        return CGImage.decoded(width: width, height: height, bytes: bytes, stride: stride, layout: layout)
    }

    /// Pixels turned as an EXIF orientation says, so that they show upright.
    package static func upright(_ bytes: [UInt8], width: Int, height: Int, bytesPerPixel: Int,
                                orientation: Int) -> (bytes: [UInt8], width: Int, height: Int) {
        let swaps = orientation >= 5
        let newWidth = swaps ? height : width, newHeight = swaps ? width : height
        var result = [UInt8](repeating: 0, count: bytes.count)
        bytes.withUnsafeBufferPointer { input in
            result.withUnsafeMutableBufferPointer { output in
                for y in 0..<newHeight {
                    for x in 0..<newWidth {
                        // Where the pixel shown at (x, y) is stored.
                        let sx: Int, sy: Int
                        switch orientation {
                        case 2: sx = width - 1 - x; sy = y
                        case 3: sx = width - 1 - x; sy = height - 1 - y
                        case 4: sx = x; sy = height - 1 - y
                        case 5: sx = y; sy = x
                        case 6: sx = y; sy = height - 1 - x
                        case 7: sx = width - 1 - y; sy = height - 1 - x
                        case 8: sx = width - 1 - y; sy = x
                        default: sx = x; sy = y
                        }
                        let from = (sy * width + sx) * bytesPerPixel, to = (y * newWidth + x) * bytesPerPixel
                        for byte in 0..<bytesPerPixel { output[to + byte] = input[from + byte] }
                    }
                }
            }
        }
        return (result, newWidth, newHeight)
    }
}

/// One image to encode and what to write with it.
package struct ImageEncodeItem {
    package var image: CGImage
    /// Lossy compression quality, 0 to 1.
    package var quality: Double?
    package var dpiX: Double?
    package var dpiY: Double?
    package var orientation: Int?
    /// What to composite a transparent image over when the format stores no alpha. White when nil.
    package var background: CGColor?

    package init(image: CGImage, quality: Double? = nil, dpiX: Double? = nil, dpiY: Double? = nil,
                 orientation: Int? = nil, background: CGColor? = nil) {
        self.image = image
        self.quality = quality
        self.dpiX = dpiX
        self.dpiY = dpiY
        self.orientation = orientation
        self.background = background
    }
}

package enum ImageEncoder {
    /// The encoded file.
    package static func encode(_ items: [ImageEncodeItem], as format: ImageFormat) throws -> Data {
        let factory = try WIC.factory()
        var stream: UnsafeMutablePointer<IStream>?
        try comCheck(CreateStreamOnHGlobal(nil, true, &stream), "CreateStreamOnHGlobal")
        guard let stream else { throw COMError(result: HResult.pointer, call: "CreateStreamOnHGlobal") }
        let ownedStream = COMPointer<IStream>(owning: UnsafeMutableRawPointer(stream))
        var container = format.container
        let encoder = try comCreate("IWICImagingFactory::CreateEncoder") {
            factory.methods.CreateEncoder(factory.pointer, &container, nil, $0)
        }
        let methods = encoder.pointer.pointee.lpVtbl.pointee
        try comCheck(methods.Initialize(encoder.pointer, stream, WICBitmapEncoderNoCache), "IWICBitmapEncoder::Initialize")
        for item in items {
            try write(item, to: encoder, as: format, factory: factory)
        }
        try comCheck(methods.Commit(encoder.pointer), "IWICBitmapEncoder::Commit")
        return try contents(of: ownedStream)
    }

    private static func write(_ item: ImageEncodeItem, to encoder: COMPointer<IWICBitmapEncoder>, as format: ImageFormat,
                              factory: COMPointer<IWICImagingFactory>) throws {
        var frameResult: UnsafeMutablePointer<IWICBitmapFrameEncode>?
        var bagResult: UnsafeMutablePointer<IPropertyBag2>?
        try comCheck(encoder.pointer.pointee.lpVtbl.pointee.CreateNewFrame(encoder.pointer, &frameResult, &bagResult),
                     "IWICBitmapEncoder::CreateNewFrame")
        guard let frameResult else { throw COMError(result: HResult.pointer, call: "IWICBitmapEncoder::CreateNewFrame") }
        let frame = COMPointer<IWICBitmapFrameEncode>(owning: UnsafeMutableRawPointer(frameResult))
        let bag = bagResult.map { COMPointer<IPropertyBag2>(owning: UnsafeMutableRawPointer($0)) }
        func set(_ option: String, _ change: (inout VARIANT) -> Void) throws {
            guard let bag else { return }
            var name = wideString(option)
            try name.withUnsafeMutableBufferPointer { name in
                var option = PROPBAG2()
                option.pstrName = name.baseAddress
                var value = VARIANT()
                change(&value)
                try comCheck(bag.pointer.pointee.lpVtbl.pointee.Write(bag.pointer, 1, &option, &value), "IPropertyBag2::Write")
            }
        }
        if format.lossy, let quality = item.quality {
            try set("ImageQuality") {
                $0.vt = VARTYPE(VT_R4.rawValue)
                $0.fltVal = Float(min(1, max(0, quality)))
            }
        }
        if sameGUID(format.container, GUID_ContainerFormatTiff) {
            // Uncompressed, as Image I/O writes TIFF unless told otherwise.
            try set("TiffCompressionMethod") {
                $0.vt = VARTYPE(VT_UI1.rawValue)
                $0.bVal = UInt8(WICTiffCompressionNone.rawValue)
            }
        }
        let methods = frame.pointer.pointee.lpVtbl.pointee
        try comCheck(methods.Initialize(frame.pointer, bag?.pointer), "IWICBitmapFrameEncode::Initialize")
        let image = item.image
        try comCheck(methods.SetSize(frame.pointer, UINT(image.width), UINT(image.height)), "IWICBitmapFrameEncode::SetSize")
        try comCheck(methods.SetResolution(frame.pointer, item.dpiX ?? item.dpiY ?? 72, item.dpiY ?? item.dpiX ?? 72),
                     "IWICBitmapFrameEncode::SetResolution")

        // The pixels in a format WIC takes, converted from the image's own.
        let imageLayout = image.readableLayout
        let alpha = imageLayout.hasAlpha || imageLayout.model == .alphaOnly
        let layout: PixelLayout, wicFormat: GUID
        if alpha, format.storesAlpha {
            (layout, wicFormat) = (.bgra, GUID_WICPixelFormat32bppBGRA)
        } else if imageLayout.model == .gray, !alpha, !sameGUID(format.container, GUID_ContainerFormatGif) {
            (layout, wicFormat) = (.gray, GUID_WICPixelFormat8bppGray)
        } else {
            (layout, wicFormat) = (.bgr, GUID_WICPixelFormat24bppBGR)
        }
        var stride = image.width * layout.bytesPerPixel
        var pixels: [UInt8]
        if alpha, layout == .bgr {
            pixels = composited(image, over: item.background)
        } else {
            pixels = image.pixels(in: layout)
        }
        if stride % 4 != 0 {
            // WIC's encoders want rows on 4-byte boundaries.
            let padded = (stride + 3) / 4 * 4
            var copy = [UInt8](repeating: 0, count: padded * image.height)
            for row in 0..<image.height {
                copy.replaceSubrange(row * padded..<(row * padded + stride), with: pixels[row * stride..<(row + 1) * stride])
            }
            pixels = copy
            stride = padded
        }
        let bitmap = try pixels.withUnsafeBytes {
            try factory.bitmap(width: image.width, height: image.height, format: wicFormat, stride: stride, bytes: $0)
        }
        var negotiated = wicFormat
        try comCheck(methods.SetPixelFormat(frame.pointer, &negotiated), "IWICBitmapFrameEncode::SetPixelFormat")

        if format.storesOrientation, let orientation = item.orientation, (1...8).contains(orientation) {
            var writer: UnsafeMutablePointer<IWICMetadataQueryWriter>?
            if methods.GetMetadataQueryWriter(frame.pointer, &writer) >= 0, let writer {
                defer { _ = writer.pointee.lpVtbl.pointee.Release(writer) }
                var value = PROPVARIANT()
                value.vt = VARTYPE(VT_UI2.rawValue)
                value.uiVal = USHORT(orientation)
                try comCheck(writer.pointee.lpVtbl.pointee.SetMetadataByName(writer, wideString("System.Photo.Orientation"),
                                                                             &value),
                             "IWICMetadataQueryWriter::SetMetadataByName(System.Photo.Orientation)")
            }
        }

        if sameGUID(negotiated, GUID_WICPixelFormat8bppIndexed) && !sameGUID(wicFormat, negotiated) {
            // GIF: the encoder wants palette indices. Make a palette from the
            // image and map the pixels to it.
            let palette = try comCreate("IWICImagingFactory::CreatePalette") {
                factory.methods.CreatePalette(factory.pointer, $0)
            }
            try comCheck(palette.pointer.pointee.lpVtbl.pointee.InitializeFromBitmap(
                palette.pointer, bitmapSource(bitmap), alpha ? 255 : 256, alpha ? true : false),
                         "IWICPalette::InitializeFromBitmap")
            try comCheck(methods.SetPalette(frame.pointer, palette.pointer), "IWICBitmapFrameEncode::SetPalette")
            let converter = try factory.converter(bitmapSource(bitmap), to: GUID_WICPixelFormat8bppIndexed, palette: palette)
            try comCheck(methods.WriteSource(frame.pointer, bitmapSource(converter), nil), "IWICBitmapFrameEncode::WriteSource")
        } else {
            try comCheck(methods.WriteSource(frame.pointer, bitmapSource(bitmap), nil), "IWICBitmapFrameEncode::WriteSource")
        }
        try comCheck(methods.Commit(frame.pointer), "IWICBitmapFrameEncode::Commit")
    }

    /// The image's colour over an opaque background, as 24-bit BGR.
    private static func composited(_ image: CGImage, over background: CGColor?) -> [UInt8] {
        let premultiplied = image.pixels(in: .pbgra)
        let backdrop = (background ?? CGColor(gray: 1, alpha: 1)).sRGBComponents
        let back = [backdrop.blue, backdrop.green, backdrop.red].map { Int(($0 * 255).rounded()) }
        let count = image.width * image.height
        var result = [UInt8](repeating: 0, count: count * 3)
        for pixel in 0..<count {
            let alpha = Int(premultiplied[pixel * 4 + 3])
            for channel in 0..<3 {
                let value = Int(premultiplied[pixel * 4 + channel]) + PixelLayout.multiply(back[channel], 255 - alpha)
                result[pixel * 3 + channel] = UInt8(min(255, value))
            }
        }
        return result
    }

    /// The bytes written to a stream on global memory.
    private static func contents(of stream: COMPointer<IStream>) throws -> Data {
        var global: HGLOBAL?
        try comCheck(GetHGlobalFromStream(stream.pointer, &global), "GetHGlobalFromStream")
        var statistics = STATSTG()
        try comCheck(stream.pointer.pointee.lpVtbl.pointee.Stat(stream.pointer, &statistics, DWORD(STATFLAG_NONAME.rawValue)),
                     "IStream::Stat")
        let size = Int(statistics.cbSize.QuadPart)
        guard size > 0 else { return Data() }
        guard let base = GlobalLock(global) else { throw COMError(result: HResult.fail, call: "GlobalLock") }
        defer { GlobalUnlock(global) }
        return Data(bytes: base, count: size)
    }
}
