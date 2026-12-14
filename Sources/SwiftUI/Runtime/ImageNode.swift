import Foundation
import ShimSupport
import WSUAppKit
import WSUCoreGraphics
import WSUPlatform

// The Image leaf, the platform services it needs, and the ways an image's
// source becomes a platform image.

extension _Platform {
    /// A symbol as high as a line of text in the font, and as wide: the
    /// estimate for a platform that cannot draw symbols, such as the tests'
    /// arithmetic ones. A host with a real platform asks it instead (see
    /// `_PlatformAdapter` below). Small and large are three quarters and
    /// five quarters of medium; SF Symbols' own ratios are not documented.
    func symbolSize(_ name: String, font: Font?, scale: Image.Scale) -> CGSize {
        let line = measureText("M", font: font, lineLimit: 1, width: nil).height
        let factor = _symbolScaleFactor(scale)
        return CGSize(width: line * factor, height: line * factor)
    }

    /// No images for a platform that cannot decode them.
    func imageSize(named name: String, bundle: Bundle?) -> CGSize? { nil }
}

/// How much larger or smaller than medium a symbol is drawn at an image
/// scale. Apple does not document SF Symbols' ratios; these are a quarter
/// either way.
internal func _symbolScaleFactor(_ scale: Image.Scale) -> CGFloat {
    switch scale {
    case .small: return 0.75
    case .medium: return 1
    case .large: return 1.25
    }
}

extension _PlatformAdapter {
    /// The size of the glyph image the platform draws for the symbol.
    func symbolSize(_ name: String, font: Font?, scale: Image.Scale) -> CGSize {
        let description = (font ?? .body)._description
        let request = _SymbolRequest(name: name, description: description, weight: description.weight, scale: scale)
        return request.makeImage(with: services)?.size ?? .zero
    }

    /// The size of the bundle's image of that name, as the platform decodes it.
    func imageSize(named name: String, bundle: Bundle?) -> CGSize? {
        _BundleImages.makeImage(named: name, in: bundle, services: services)?.image.size
    }
}

// MARK: - Symbols

/// A symbol image as the platform is asked for it: the glyph, its point
/// size and its weight.
internal struct _SymbolRequest: Equatable {
    var glyph: String
    var pointSize: Double
    var weight: Int

    /// A symbol is drawn at the point size of the font around it, scaled by
    /// the image scale, and in the font's weight: SwiftUI sizes symbols to
    /// match the text beside them.
    @MainActor
    init(name: String, description: FontDescription, weight: Int, scale: Image.Scale) {
        glyph = _SymbolNames.glyph(for: name).name
        pointSize = description.size * Double(_symbolScaleFactor(scale))
        self.weight = weight
    }

    @MainActor
    func makeImage(with services: any PlatformServices) -> (any PlatformImage)? {
        services.makeSymbolImage(named: glyph, pointSize: pointSize, weight: weight)
    }
}

// MARK: - The node

/// The node of an `Image`.
///
/// An image has a natural size: a bitmap's size in points, a named image's
/// size from the platform, a symbol's from its font. A plain image takes
/// its natural size whatever it is offered. A resizable image takes what it
/// is offered, with its natural size standing in for a missing dimension.
/// `scaledToFit()` and `scaledToFill()` are aspect-ratio modifiers around
/// the image: with no ratio given they keep the image's natural ratio.
///
/// The node shows an image element, given the node's frame: the platform
/// stretches the image to it. The platform image is made once per source and
/// kept on the node while the source stays the same object (or name, or
/// symbol at the same size and weight). A host without a platform, as most
/// layout tests use, only lays out; it measures through `_Platform`.
///
/// Cap insets and the tiling resizing mode do not reach the platform, whose
/// image element only stretches: a resizable image is stretched whole.
@MainActor
internal final class _ImageNode: _ViewNode, _AccessibleLeaf {
    private(set) var image: Image?
    /// The size the image takes when it is not resizable.
    private(set) var naturalSize: CGSize = .zero

    var isResizable: Bool { image?._resizing != nil }
    var capInsets: EdgeInsets? { image?._resizing?.capInsets }
    var resizingMode: Image.ResizingMode? { image?._resizing?.mode }
    /// Each of these is nil when the image does not set it, for the platform's default.
    var renderingMode: Image.TemplateRenderingMode? { image?._renderingMode }
    var interpolation: Image.Interpolation? { image?._interpolation }
    var isAntialiased: Bool? { image?._isAntialiased }
    /// The symbol rendering mode: the image's own, or else the environment's.
    var symbolRenderingMode: SymbolRenderingMode? { image?._symbolRenderingMode ?? environment.symbolRenderingMode }

    /// What the image is drawn as, resolved from the view and the environment.
    private(set) var isTemplate = false
    private(set) var tint: PlatformColor?
    private(set) var platformInterpolation: ImageInterpolation = .default

    /// The platform image and what it was made from.
    private var made: (key: _ImageKey, image: (any PlatformImage)?, isTemplate: Bool)?

    private struct Pushed: Equatable {
        var image: ObjectIdentifier?
        var isTemplate: Bool
        var interpolation: ImageInterpolation
        var tint: PlatformColor?
    }

    private var pushed: Pushed?

    /// The services of the host's platform, when it has one.
    private var services: (any PlatformServices)? {
        (host?.platform as? _PlatformAdapter)?.services
    }

    override func update(_ view: any View) {
        guard let image = view as? Image else { return }
        let previous = (size: naturalSize, isResizable: isResizable)
        self.image = image
        if let services {
            let platformImage = self.platformImage(services)
            naturalSize = naturalSize(of: image, platformImage: platformImage)
        } else {
            naturalSize = Self.estimatedSize(of: image, platform: host?.platform, environment: environment)
        }
        resolveDrawing(of: image)
        // What it measures with.
        keepsLayout = naturalSize == previous.size && isResizable == previous.isResizable
    }

    /// The natural size when the platform has made the image.
    private func naturalSize(of image: Image, platformImage: (any PlatformImage)?) -> CGSize {
        switch image._source {
        case .platform(let box):
            return box.object.size
        case .cgImage:
            return Self.estimatedSize(of: image, platform: nil, environment: environment)
        case .named, .system:
            return platformImage?.size ?? .zero
        }
    }

    /// The natural size without a platform to make the image.
    private static func estimatedSize(of image: Image, platform: (any _Platform)?, environment: EnvironmentValues) -> CGSize {
        switch image._source {
        case .named(let name, let bundle):
            return platform?.imageSize(named: name, bundle: bundle?.object) ?? .zero
        case .system(let name, _):
            return platform?.symbolSize(name, font: environment.font, scale: environment.imageScale) ?? .zero
        case .platform(let box):
            return box.object.size
        case .cgImage(let box, let scale, let orientation):
            let scale = scale > 0 ? scale : 1
            let width = CGFloat(box.object.width) / scale, height = CGFloat(box.object.height) / scale
            return orientation._turnsQuarter ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
        }
    }

    /// Works out whether the image is a template, its tint and its
    /// interpolation.
    private func resolveDrawing(of image: Image) {
        let sourceIsTemplate: Bool
        switch image._source {
        case .system: sourceIsTemplate = true
        case .platform(let box): sourceIsTemplate = box.object.isTemplate
        case .named: sourceIsTemplate = made?.isTemplate ?? false
        case .cgImage: sourceIsTemplate = false
        }
        // An explicit rendering mode wins; `.original` draws even a symbol
        // in its own colour, which for a glyph is the platform's choice.
        isTemplate = image._renderingMode.map { $0 == .template } ?? sourceIsTemplate
        // A template is filled with the foreground style. Every symbol
        // rendering mode comes to the one tint the platform takes: the
        // primary level for hierarchical, the first style for palette, and
        // the foreground for multicolour, whose colours the glyphs lack.
        tint = isTemplate ? _foregroundColor(in: environment, level: 0) : nil
        switch image._interpolation {
        case .none?: platformInterpolation = .none
        case .low?, .medium?: platformInterpolation = .default
        case .high?: platformInterpolation = .high
        // Without an interpolation, an image that is not antialiased is
        // scaled without smoothing, which keeps its edges hard.
        case nil: platformInterpolation = image._isAntialiased == false ? .none : .default
        }
    }

    /// The platform image for the current source, made the first time and
    /// kept while the source is the same.
    fileprivate func platformImage(_ services: any PlatformServices) -> (any PlatformImage)? {
        guard let image else { return nil }
        let key = _ImageKey(image._source, renderingMode: image._renderingMode, environment: environment)
        if let made, made.key == key { return made.image }
        var isTemplate = false
        let platformImage: (any PlatformImage)?
        switch image._source {
        case .system(let name, _):
            // A variable value has no counterpart in a glyph: the symbol is
            // drawn whole.
            platformImage = _SymbolRequest(name: name, environment: environment).makeImage(with: services)
        case .platform(let box):
            let asTemplate = image._renderingMode.map { $0 == .template } ?? box.object.isTemplate
            platformImage = _platformImage(of: box.object, asTemplate: asTemplate, services: services)
        case .cgImage(let box, let scale, let orientation):
            platformImage = _platformImage(of: box.object, scale: scale, orientation: orientation, services: services)
        case .named(let name, let bundle):
            let found = _BundleImages.makeImage(named: name, in: bundle?.object, services: services)
            platformImage = found?.image
            isTemplate = found?.isTemplate ?? false
        }
        made = (key, platformImage, isTemplate)
        return platformImage
    }

    override func measure(_ proposal: ProposedViewSize) -> CGSize {
        isResizable ? proposal.replacingUnspecifiedDimensions(by: naturalSize) : naturalSize
    }

    func makeElement(_ platform: any PlatformServices) -> any PlatformElement {
        platform.makeImageElement()
    }

    func updateElement(_ element: any PlatformElement, size: CGSize) {
        updateAccessibility(of: element)
        guard let element = element as? any PlatformImageElement, let host else { return }
        let platformImage = self.platformImage(host.elementPlatform)
        // The image belongs to this node, so making it a template or not
        // changes no other view's image.
        if let platformImage, platformImage.isTemplate != isTemplate { platformImage.isTemplate = isTemplate }
        let next = Pushed(image: platformImage.map { ObjectIdentifier($0) }, isTemplate: isTemplate,
                          interpolation: platformInterpolation, tint: tint)
        guard next != pushed else { return }
        element.setImage(platformImage, interpolation: next.interpolation, tint: next.tint)
        pushed = next
    }

    /// An image is an image to assistive technology, labelled with the label
    /// it was given, or else its name: a named image's resource name, a
    /// symbol's name read as words ("xmark circle fill"; Apple's own labels
    /// for symbols are not documented), or an `NSImage`'s accessibility
    /// description. A decorative image is hidden.
    var defaultAccessibility: PlatformAccessibility {
        guard let image else { return PlatformAccessibility(isHidden: true) }
        if image._isDecorative { return PlatformAccessibility(role: .image, isHidden: true) }
        if let label = image._label { return PlatformAccessibility(role: .image, label: label._plainString) }
        switch image._source {
        case .named(let name, _):
            return PlatformAccessibility(role: .image, label: name)
        case .system(let name, _):
            return PlatformAccessibility(role: .image, label: name.replacingOccurrences(of: ".", with: " "))
        case .platform(let box):
            return PlatformAccessibility(role: .image, label: box.object.accessibilityDescription)
        case .cgImage:
            return PlatformAccessibility(role: .image)
        }
    }

    override var debugName: String {
        switch image?._source {
        case .named(let name, _)?: return "Image(\(name))"
        case .system(let name, _)?: return "Image(systemName: \(name))"
        default: return "Image"
        }
    }
}

extension Image {
    @MainActor func _makeNode() -> _ViewNode { _ImageNode() }
}

extension Image.Orientation {
    /// Whether the pixels are turned a quarter, so that width and height swap.
    internal var _turnsQuarter: Bool {
        switch self {
        case .left, .leftMirrored, .right, .rightMirrored: return true
        default: return false
        }
    }
}

extension _SymbolRequest {
    /// The symbol `name` as drawn in an environment: the font's size and
    /// weight, and the image scale.
    @MainActor
    init(name: String, environment: EnvironmentValues) {
        let description = (environment.font ?? .body)._description
        var weight = description.weight
        if let explicit = environment._fontWeight { weight = explicit._platformWeight }
        if environment._bold { weight = max(weight, 700) }
        self.init(name: name, description: description, weight: weight, scale: environment.imageScale)
    }
}

/// What a platform image was made from, so that a new view value with the
/// same source keeps the image.
internal enum _ImageKey: Equatable {
    /// A `CGImage`, by identity.
    case object(ObjectIdentifier, scale: CGFloat, orientation: Image.Orientation)
    /// An `NSImage`, by identity, and whether it is drawn as a template,
    /// which decides whether an image the platform made is shown as it is.
    case nsImage(ObjectIdentifier, asTemplate: Bool)
    case named(String, bundle: ObjectIdentifier?)
    case symbol(_SymbolRequest)

    @MainActor
    init(_ source: Image.Source, renderingMode: Image.TemplateRenderingMode?, environment: EnvironmentValues) {
        switch source {
        case .platform(let box):
            self = .nsImage(ObjectIdentifier(box.object),
                            asTemplate: renderingMode.map { $0 == .template } ?? box.object.isTemplate)
        case .cgImage(let box, let scale, let orientation):
            self = .object(ObjectIdentifier(box.object), scale: scale, orientation: orientation)
        case .named(let name, let bundle): self = .named(name, bundle: bundle.map { ObjectIdentifier($0.object) })
        case .system(let name, _): self = .symbol(_SymbolRequest(name: name, environment: environment))
        }
    }
}

// MARK: - From AppKit and Core Graphics images

/// The platform image of an `NSImage`.
///
/// An image the platform made (a file's icon, an image the platform decoded)
/// is shown as it is, as AppKit's controls show it, when it is drawn as it
/// was made, a template or not: the platform image is the `NSImage`'s, and
/// the node does not change it. Otherwise WSUAppKit's `NSImage` gives a
/// `CGImage` of its picture: its bitmap representations (an image made from
/// a `CGImage`, or decoded), its drawing handler drawn, or the pixels of an
/// image the platform made. Either way the image is shown at its size in
/// points (an image element stretches its image to its frame), and an empty
/// image shows nothing.
@MainActor
internal func _platformImage(of nsImage: NSImage, asTemplate: Bool, services: any PlatformServices) -> (any PlatformImage)? {
    guard nsImage.isValid else { return nil }
    if let picture = nsImage._platformPicture, picture.isTemplate == asTemplate { return picture }
    guard let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
        unimplemented("Image(nsImage:) of an NSImage that gives no CGImage")
    }
    let width = nsImage.size.width
    let scale = width > 0 ? CGFloat(cgImage.width) / width : 1
    return _platformImage(of: cgImage, scale: scale, orientation: .up, services: services)
}

/// The platform image of a `CGImage` with `scale` pixels per point, turned
/// upright as `orientation` says.
@MainActor
internal func _platformImage(of cgImage: CGImage, scale: CGFloat, orientation: Image.Orientation,
                             services: any PlatformServices) -> (any PlatformImage)? {
    guard let pixels = _premultipliedRGBA(of: cgImage, orientation: orientation) else { return nil }
    return services.makeImage(pixels: pixels.data, width: pixels.width, height: pixels.height,
                              bytesPerRow: pixels.width * 4, format: .rgba8Premultiplied,
                              scale: Double(scale > 0 ? scale : 1))
}

/// The pixels of a `CGImage` as 8-bit RGBA with premultiplied alpha, upright.
///
/// The layouts read are those `CGImage` describes with integer components:
/// 8 or 16 bits each, grey, RGB or CMYK, with alpha first, last or none,
/// premultiplied or not, in either byte order. The colour space is taken to
/// be sRGB, as the rest of the shim takes Core Graphics colours to be. A
/// decode array is not applied. A layout outside these stops, naming it.
internal func _premultipliedRGBA(of image: CGImage, orientation: Image.Orientation)
    -> (data: Data, width: Int, height: Int)? {
    guard let bytes = image.dataProvider?.data else { return nil }
    let source = Data(bytes: bytes.bytes, count: bytes.length)
    let bits = image.bitsPerComponent
    guard bits == 8 || bits == 16, !image.bitmapInfo.contains(.floatComponents) else {
        unimplemented("Image of a CGImage with floating-point or other than 8- or 16-bit components")
    }
    let alpha = image.alphaInfo
    let colours = alpha == .alphaOnly ? 0 : (image.colorSpace?.numberOfComponents ?? 3)
    let hasExtra = alpha != .none && alpha != .alphaOnly
    let samples = colours + (hasExtra || alpha == .alphaOnly ? 1 : 0)
    let bytesPerSample = bits / 8
    let bytesPerPixel = image.bitsPerPixel / 8
    guard samples * bytesPerSample <= bytesPerPixel, [0, 1, 3, 4].contains(colours) else {
        unimplemented("Image of a CGImage whose pixel layout has no RGB reading")
    }
    let alphaFirst = alpha == .premultipliedFirst || alpha == .first || alpha == .noneSkipFirst
    let alphaIsReal = alpha == .premultipliedFirst || alpha == .premultipliedLast || alpha == .first
        || alpha == .last || alpha == .alphaOnly
    let isPremultiplied = alpha == .premultipliedFirst || alpha == .premultipliedLast
    let order = image.byteOrderInfo
    // A 32-bit little-endian pixel of 8-bit samples is stored backwards.
    let reversesPixel = bits == 8 && order == .order32Little && bytesPerPixel == 4
    let littleSamples = bits == 16 && (order == .order16Little || order == .order32Little)

    let sourceWidth = image.width, sourceHeight = image.height
    let turned = orientation._turnsQuarter
    let width = turned ? sourceHeight : sourceWidth
    let height = turned ? sourceWidth : sourceHeight
    guard source.count >= image.bytesPerRow * (sourceHeight - 1) + bytesPerPixel * sourceWidth else { return nil }
    var output = Data(count: width * height * 4)

    source.withUnsafeBytes { (input: UnsafeRawBufferPointer) in
        output.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) in
            var values = [Int](repeating: 0, count: max(samples, 1))
            for y in 0..<height {
                for x in 0..<width {
                    // The source pixel shown at (x, y): EXIF's orientations.
                    let sx: Int, sy: Int
                    switch orientation {
                    case .up: (sx, sy) = (x, y)
                    case .upMirrored: (sx, sy) = (sourceWidth - 1 - x, y)
                    case .down: (sx, sy) = (sourceWidth - 1 - x, sourceHeight - 1 - y)
                    case .downMirrored: (sx, sy) = (x, sourceHeight - 1 - y)
                    case .leftMirrored: (sx, sy) = (y, x)
                    case .right: (sx, sy) = (y, sourceHeight - 1 - x)
                    case .rightMirrored: (sx, sy) = (sourceWidth - 1 - y, sourceHeight - 1 - x)
                    case .left: (sx, sy) = (sourceWidth - 1 - y, x)
                    }
                    let base = sy * image.bytesPerRow + sx * bytesPerPixel
                    for index in 0..<samples {
                        if bits == 8 {
                            let at = reversesPixel ? base + bytesPerPixel - 1 - index : base + index
                            values[index] = Int(input[at])
                        } else {
                            let at = base + index * 2
                            values[index] = littleSamples ? Int(input[at + 1]) : Int(input[at])
                        }
                    }
                    let first = alphaFirst ? 1 : 0
                    var a = 255
                    if alpha == .alphaOnly {
                        a = values[0]
                    } else if alphaIsReal {
                        a = alphaFirst ? values[0] : values[colours]
                    }
                    var r = 0, g = 0, b = 0
                    switch colours {
                    case 1: (r, g, b) = (values[first], values[first], values[first])
                    case 3: (r, g, b) = (values[first], values[first + 1], values[first + 2])
                    case 4:
                        let k = values[first + 3]
                        func ink(_ c: Int) -> Int { (255 - c) * (255 - k) / 255 }
                        (r, g, b) = (ink(values[first]), ink(values[first + 1]), ink(values[first + 2]))
                    default: break
                    }
                    if colours > 0 && !isPremultiplied && a < 255 {
                        r = r * a / 255
                        g = g * a / 255
                        b = b * a / 255
                    }
                    let at = (y * width + x) * 4
                    out[at] = UInt8(min(r, a)); out[at + 1] = UInt8(min(g, a)); out[at + 2] = UInt8(min(b, a))
                    out[at + 3] = UInt8(a)
                }
            }
        }
    }
    return (output, width, height)
}

// MARK: - Images in the bundle

/// Images an app ships as resources, found by name for `Image(_:bundle:)`.
///
/// Windows has no asset catalogues: Xcode compiles `.xcassets` folders into
/// a `.car` file that nothing on Windows reads, and SwiftPM on Windows copies
/// them as plain folders. So a name is looked up, in the bundle's resources:
///
/// 1. as a file, `name@2x.png` before `name.png`, for each of the formats the
///    platform decodes (PNG, JPEG, GIF, TIFF, BMP, ICO, HEIC); a name that
///    already has one of those extensions is tried as it is;
/// 2. as an image set `name.imageset` inside any `.xcassets` folder, reading
///    its `Contents.json` for the file at the highest scale up to 2x and for
///    the template rendering intent.
///
/// The higher resolution is preferred because the image is drawn at its size
/// in points, and a 2x file stays sharp on the high-density screens Windows
/// laptops have. PDF and SVG image sets are not drawn: the platform does not
/// decode them. A name found nowhere shows nothing and prints one line, once.
@MainActor
internal enum _BundleImages {
    struct Found {
        var image: any PlatformImage
        var isTemplate: Bool
    }

    struct File: Equatable {
        var url: URL
        var scale: Double
        var isTemplate: Bool
    }

    static let extensions = ["png", "jpg", "jpeg", "gif", "tiff", "tif", "bmp", "ico", "heic"]

    private static var files: [String: File?] = [:]
    private static var reported: Set<String> = []

    static func makeImage(named name: String, in bundle: Bundle?, services: any PlatformServices) -> Found? {
        guard let file = file(named: name, in: bundle ?? .main),
              let data = try? Data(contentsOf: file.url),
              let image = services.makeImage(encoded: data, scale: file.scale) else {
            if !reported.contains(name) {
                reported.insert(name)
                print("WinSwiftUI: no image named \"\(name)\" in the bundle's resources; nothing is shown")
            }
            return nil
        }
        return Found(image: image, isTemplate: file.isTemplate)
    }

    /// The file for a name, found once per bundle and name.
    static func file(named name: String, in bundle: Bundle) -> File? {
        let cacheKey = bundle.bundleURL.path + "\u{0}" + name
        if let known = files[cacheKey] { return known }
        let found = file(named: name, inDirectory: bundle.resourceURL ?? bundle.bundleURL)
        files[cacheKey] = .some(found)
        return found
    }

    /// The file for a name in a folder of resources, looked for afresh.
    static func file(named name: String, inDirectory root: URL) -> File? {
        let manager = FileManager.default
        func exists(_ url: URL) -> Bool {
            var isDirectory: ObjCBool = false
            return manager.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue
        }
        if extensions.contains((name as NSString).pathExtension.lowercased()) {
            let url = root.appendingPathComponent(name)
            if exists(url) { return File(url: url, scale: 1, isTemplate: false) }
        }
        for type in extensions {
            let double = root.appendingPathComponent("\(name)@2x.\(type)")
            if exists(double) { return File(url: double, scale: 2, isTemplate: false) }
            let single = root.appendingPathComponent("\(name).\(type)")
            if exists(single) { return File(url: single, scale: 1, isTemplate: false) }
        }
        guard let entries = try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return nil }
        for catalogue in entries where catalogue.pathExtension == "xcassets" {
            guard let walker = manager.enumerator(at: catalogue, includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in walker where url.lastPathComponent == "\(name).imageset" {
                if let file = imageSet(at: url) { return file }
            }
        }
        return nil
    }

    /// The file an image set's `Contents.json` names for the highest scale
    /// up to 2x, among the universal and Mac images the platform decodes.
    static func imageSet(at folder: URL) -> File? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("Contents.json")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let images = json["images"] as? [[String: Any]] else { return nil }
        let properties = json["properties"] as? [String: Any]
        let isTemplate = properties?["template-rendering-intent"] as? String == "template"
        var best: File?
        for entry in images {
            guard let filename = entry["filename"] as? String,
                  extensions.contains((filename as NSString).pathExtension.lowercased()) else { continue }
            let idiom = entry["idiom"] as? String ?? "universal"
            guard idiom == "universal" || idiom == "mac" else { continue }
            let scaleText = (entry["scale"] as? String ?? "1x").replacingOccurrences(of: "x", with: "")
            let scale = Double(scaleText) ?? 1
            let file = File(url: folder.appendingPathComponent(filename), scale: scale, isTemplate: isTemplate)
            guard let current = best else {
                best = file
                continue
            }
            // Prefer 2x, then the larger scale below it, then the smaller above.
            func rank(_ s: Double) -> Double { s <= 2 ? s : 2 - s / 10 }
            if rank(scale) > rank(current.scale) { best = file }
        }
        return best
    }
}

// A menu item shows the image of its label: the menu builder asks the label's
// image node for it.
extension _ImageNode: _MenuImageSource {
    func menuImage(on platform: any PlatformServices) -> (any PlatformImage)? {
        platformImage(platform)
    }
}
