// WSUQuartz: stands in for Apple's Quartz umbrella framework. Of its parts,
// only Quick Look's preview view is declared.
// Owner: work package 1.5B (declarations) and 5.1 (the preview view).
//
// What `QLPreviewView` previews here
// ----------------------------------
//
// - **Images.** A file the project's ImageIO decodes (PNG, JPEG, TIFF, GIF,
//   BMP, ICO, and HEIF or WebP when the machine has the codec) shows its
//   first image, turned upright as its EXIF orientation says, scaled to fit
//   the view with its aspect ratio kept, never enlarged past its natural size
//   in points (pixels × 72 / its resolution, 72 dpi when it states none), and
//   centred. It is drawn again at the new fit whenever the view is resized.
// - **Everything else** (a file that is not an image, one that cannot be
//   decoded, one that does not exist, a URL that is not a file's): a neutral
//   placeholder drawn by the view, a page outline with the item's title or
//   file name under it and the file's kind, when `UTType` knows the
//   extension, under that.
//
// Not previewed: PDF documents, text and source files, rich text, movies and
// sound, archives, folders, and the second and later images of a file. Each
// shows the placeholder. A new kind of preview is a new case of
// `_QLPreviewResult`, made off the main thread in `_QLPreviewLoader.preview`
// (where the kinds are told apart, by the extension's type before any byte is
// read), and a new case of `_QLPreviewContent`, drawn in
// `QLPreviewView.draw(_:)`.
//
// Loading. Setting an item starts loading at once, on a background queue:
// the file is read and decoded there and the result is handed to the view on
// the main thread. Until it arrives the view draws nothing (the placeholder
// would flash before every image). A result that arrives after the item
// changed, after `refreshPreviewItem()` started a newer load, or after
// `close()`, is dropped.
//
// Decoding size. An image is decoded as an ImageIO thumbnail no larger than
// the view needs: the rectangle it is drawn in, in pixels at the window's
// backing scale. A view with no area yet (an app may set the item before
// the view is laid out) decodes at most 2048 pixels on the longest side.
// When the view is drawn so large that it needs a quarter more pixels than
// were decoded (or than a decode under way will give), the image is decoded
// again at the size now needed; the smaller one is shown, scaled, until the
// sharper one arrives. An image is never decoded larger than it is.
//
// The view reaches the platform only through AppKit: it draws with
// `NSImage` and string drawing in `draw(_:)`, and AppKit shows that.

@_exported import WSUAppKit
import Dispatch
import ShimSupport
import WSUCoreGraphics
import WSUImageIO
import WSUUniformTypeIdentifiers

/// Something Quick Look can preview: a file, named by its URL.
///
/// `previewItemTitle` and `previewItemDisplayState` are optional requirements
/// in Apple's protocol. Here they are ordinary requirements with default
/// implementations that return nil, which is what Quick Look assumes of an
/// item that does not implement them.
public protocol QLPreviewItem: NSObjectProtocol {
    /// The file to preview.
    var previewItemURL: URL! { get }
    /// The title to show for the item, or nil to use the file's name.
    var previewItemTitle: String! { get }
    /// State a preview can restore, such as a page number.
    var previewItemDisplayState: Any! { get }
}

extension QLPreviewItem {
    public var previewItemTitle: String! { nil }
    public var previewItemDisplayState: Any! { nil }
}

/// A file URL previews the file it names.
extension NSURL: QLPreviewItem {
    public var previewItemURL: URL! { self as URL }
}

/// How much chrome a preview view shows.
public enum QLPreviewViewStyle: UInt, Sendable {
    case normal = 0
    case compact = 1
}

/// A view that shows a Quick Look preview of an item.
///
/// The previews this layer makes, and how they are loaded, are described at
/// the top of this file. Neither kind of preview has controls, so the two
/// styles look the same.
open class QLPreviewView: NSView {
    /// The style the view was made with. Only previews with controls (movies,
    /// documents with pages) differ by style, and none is made yet.
    private let _style: QLPreviewViewStyle
    private var _item: (any QLPreviewItem)?
    private var _shouldCloseWithWindow = true
    private var _autostarts = false
    private var _displayState: Any?
    private var _isClosed = false
    /// Counts loads. A result is taken only if it belongs to the newest.
    private var _generation = 0
    private var _content: _QLPreviewContent = .nothing
    /// The longest side, in pixels, of a sharper decode under way.
    private var _pendingSharperPixels: Int?
    private let _windowObserver = _QLWindowCloseObserver()

    /// For tests: called on the main thread whenever a load's result
    /// arrives, with the file it is for and whether the view took it.
    var _resultDidArrive: ((_ url: URL?, _ accepted: Bool) -> Void)?

    /// A preview view with a frame and a style.
    public init!(frame: NSRect, style: QLPreviewViewStyle) {
        _style = style
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    /// Views are not decoded from archives in this AppKit (`NSView` traps
    /// here too).
    public required init?(coder: NSCoder) {
        unimplemented()
    }

    // MARK: The item

    /// The item being previewed. Assigning one loads its preview, off the
    /// main thread; reading gives back the object assigned. A closed view
    /// takes no more items and has none.
    open var previewItem: (any QLPreviewItem)! {
        get { _item }
        set {
            guard !_isClosed else { return }
            let sameFile = newValue != nil && _item != nil && newValue.previewItemURL == _item?.previewItemURL
            _item = newValue
            _displayState = newValue?.previewItemDisplayState
            // The same file again keeps what is shown until the new load
            // arrives, as a refresh does; another file shows nothing until then.
            _startLoading(keepingContent: sameFile)
        }
    }

    /// Whether the view closes its preview when its window closes. When this
    /// is false, the owner calls `close()` once it is done with the view.
    open var shouldCloseWithWindow: Bool {
        get { _shouldCloseWithWindow }
        set { _shouldCloseWithWindow = newValue }
    }

    /// Whether the preview starts playing or animating by itself. Kept for
    /// the previews that play; neither an image nor the placeholder does.
    open var autostarts: Bool {
        get { _autostarts }
        set { _autostarts = newValue }
    }

    /// State of the current preview that can be restored later. Assigning an
    /// item sets it to the item's `previewItemDisplayState`. Neither an image
    /// fitted to the view nor the placeholder has pages or zoom to restore,
    /// so the state is kept as given and given back, not interpreted.
    open var displayState: Any! {
        get { _displayState }
        set { if !_isClosed { _displayState = newValue } }
    }

    /// Reloads the preview of the current item, for when its file changed.
    /// The current preview stays until the new one arrives.
    open func refreshPreviewItem() {
        guard !_isClosed, _item != nil else { return }
        _startLoading(keepingContent: true)
    }

    /// Releases the preview. The view shows nothing afterwards, takes no
    /// more items, and drops any load still under way. Calling it again, or
    /// using the view afterwards, does nothing.
    open func close() {
        guard !_isClosed else { return }
        _isClosed = true
        _generation &+= 1
        _pendingSharperPixels = nil
        _item = nil
        _displayState = nil
        _content = .nothing
        _windowObserver.stop()
        setAccessibilityLabel(nil)
        needsDisplay = true
    }

    /// The item's title, or its file's name.
    private static func _label(for item: any QLPreviewItem) -> String? {
        let title: String? = item.previewItemTitle
        if let title { return title }
        let url: URL? = item.previewItemURL
        return url.map(_QLPreviewLoader.displayName(of:))
    }

    // MARK: Loading

    /// Starts a load of the current item; the newest load wins.
    private func _startLoading(keepingContent: Bool) {
        _generation &+= 1
        _pendingSharperPixels = nil
        // The label follows the item, whose title may have changed.
        setAccessibilityLabel(_item.flatMap(Self._label(for:)))
        guard let item = _item else {
            _content = .nothing
            needsDisplay = true
            return
        }
        if !keepingContent {
            _content = .nothing
            needsDisplay = true
        }
        let size = bounds.size
        let limit: _QLDecodeLimit = size.width > 0 && size.height > 0
            ? .fit(viewSize: size, scale: _backingScale)
            : .longestSide(_QLPreviewLoader.unsizedDecodeLimit)
        let url: URL? = item.previewItemURL
        let title: String? = item.previewItemTitle
        _QLPreviewLoader.load(_QLPreviewRequest(url: url, title: title, generation: _generation, limit: limit,
                                                isSharper: false), for: self)
    }

    /// Takes or drops a load's result. Called on the main thread.
    func _receive(_ result: _QLPreviewResult, for request: _QLPreviewRequest) {
        let accepted = _accept(result, for: request)
        _resultDidArrive?(request.url, accepted)
    }

    private func _accept(_ result: _QLPreviewResult, for request: _QLPreviewRequest) -> Bool {
        if request.isSharper, case .longestSide(let pixels) = request.limit, _pendingSharperPixels == pixels {
            _pendingSharperPixels = nil
        }
        guard !_isClosed, request.generation == _generation else { return false }
        switch result {
        case .image(let decoded):
            if request.isSharper {
                // Only an improvement on the image shown is taken.
                guard case .image(let shown) = _content, decoded.decodedLongestSide > shown.decoded.decodedLongestSide
                else { return false }
            }
            _content = .image(_QLShownImage(decoded))
        case .placeholder(let placeholder):
            // A sharper decode that failed leaves the image shown.
            guard !request.isSharper else { return false }
            _content = .placeholder(placeholder)
        }
        needsDisplay = true
        return true
    }

    /// Decodes the shown image again when it is drawn in `rect` with too few
    /// pixels for it.
    private func _requestSharperImageIfNeeded(_ shown: _QLShownImage, drawnIn rect: NSRect) {
        guard let item = _item else { return }
        let decoded = shown.decoded
        let needed = _QLPreviewLoader.pixelsNeeded(drawnSize: rect.size, scale: _backingScale,
                                                   uprightPixels: decoded.uprightPixelSize)
        let have = max(decoded.decodedLongestSide, _pendingSharperPixels ?? 0)
        guard Double(needed) > Double(have) * 1.25 else { return }
        _pendingSharperPixels = needed
        let url: URL? = item.previewItemURL
        let title: String? = item.previewItemTitle
        _QLPreviewLoader.load(_QLPreviewRequest(url: url, title: title, generation: _generation,
                                                limit: .longestSide(needed), isSharper: true), for: self)
    }

    // MARK: Window

    open override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        _windowObserver.stop()
    }

    open override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard !_isClosed, let window else { return }
        _windowObserver.observe(window) { [weak self] in
            guard let self, self._shouldCloseWithWindow else { return }
            self.close()
        }
    }

    // MARK: Drawing

    private var _backingScale: CGFloat { window?.backingScaleFactor ?? 1 }

    open override func draw(_ dirtyRect: NSRect) {
        switch _content {
        case .nothing:
            break
        case .image(let shown):
            let rect = _imageRect(forNaturalSize: shown.image.size)
            guard rect.width > 0, rect.height > 0 else { return }
            shown.image.draw(in: rect)
            _requestSharperImageIfNeeded(shown, drawnIn: rect)
        case .placeholder(let placeholder):
            _drawPlaceholder(placeholder)
        }
    }

    /// Where an image of a natural size goes: scaled down to fit, never up,
    /// and centred, with its corner on a whole pixel.
    func _imageRect(forNaturalSize natural: NSSize) -> NSRect {
        let area = bounds
        guard natural.width > 0, natural.height > 0, area.width > 0, area.height > 0 else { return .zero }
        let scale = min(1, area.width / natural.width, area.height / natural.height)
        let size = NSSize(width: natural.width * scale, height: natural.height * scale)
        let pixel = _backingScale
        let x = ((area.midX - size.width / 2) * pixel).rounded() / pixel
        let y = ((area.midY - size.height / 2) * pixel).rounded() / pixel
        return NSRect(x: x, y: y, width: size.width, height: size.height)
    }

    /// A page outline over the item's name and its kind, centred.
    private func _drawPlaceholder(_ placeholder: _QLPlaceholder) {
        let area = bounds.insetBy(dx: 12, dy: 12)
        guard area.width > 0, area.height > 0 else { return }

        func line(_ text: String, size: CGFloat, weight: NSFont.Weight, color: NSColor,
                  breaking: NSLineBreakMode) -> NSAttributedString {
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            paragraph.lineBreakMode = breaking
            return NSAttributedString(string: text, attributes: [
                .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color,
                .paragraphStyle: paragraph,
            ])
        }
        var lines: [NSAttributedString] = []
        if !placeholder.name.isEmpty {
            lines.append(line(placeholder.name, size: 13, weight: .medium, color: .labelColor,
                              breaking: .byTruncatingMiddle))
        }
        if let kind = placeholder.kind {
            lines.append(line(kind, size: 11, weight: .regular, color: .secondaryLabelColor, breaking: .byTruncatingTail))
        }
        let heights = lines.map { ceil($0.size().height) }
        let lineGap: CGFloat = 2
        let textHeight = heights.reduce(0, +) + lineGap * CGFloat(max(0, lines.count - 1))
        let page = NSSize(width: 40, height: 50)
        let pageGap: CGFloat = 12
        let showsPage = area.height >= textHeight + pageGap + page.height && area.width >= page.width
        let total = textHeight + (showsPage ? pageGap + page.height : 0)
        // The view is not flipped: the top is the larger y.
        var top = (area.midY + total / 2).rounded()
        if showsPage {
            let rect = NSRect(x: (area.midX - page.width / 2).rounded(), y: top - page.height,
                              width: page.width, height: page.height)
            _drawPageOutline(in: rect)
            top = rect.minY - pageGap
        }
        for (text, height) in zip(lines, heights) {
            text.draw(in: NSRect(x: area.minX, y: top - height, width: area.width, height: height))
            top -= height + lineGap
        }
    }

    /// A sheet of paper with its top right corner folded over.
    private func _drawPageOutline(in rect: NSRect) {
        let inset = rect.insetBy(dx: 0.75, dy: 0.75)
        let fold: CGFloat = 11
        let outline = NSBezierPath()
        outline.move(to: NSPoint(x: inset.minX, y: inset.minY))
        outline.line(to: NSPoint(x: inset.minX, y: inset.maxY))
        outline.line(to: NSPoint(x: inset.maxX - fold, y: inset.maxY))
        outline.line(to: NSPoint(x: inset.maxX, y: inset.maxY - fold))
        outline.line(to: NSPoint(x: inset.maxX, y: inset.minY))
        outline.close()
        let corner = NSBezierPath()
        corner.move(to: NSPoint(x: inset.maxX - fold, y: inset.maxY))
        corner.line(to: NSPoint(x: inset.maxX - fold, y: inset.maxY - fold))
        corner.line(to: NSPoint(x: inset.maxX, y: inset.maxY - fold))
        NSColor.tertiaryLabelColor.setStroke()
        outline.lineWidth = 1.5
        corner.lineWidth = 1.5
        outline.stroke()
        corner.stroke()
    }

    // MARK: For tests

    /// The image shown, if the preview is one.
    var _shownImage: NSImage? {
        if case .image(let shown) = _content { return shown.image }
        return nil
    }

    /// The placeholder shown, if the preview is one.
    var _shownPlaceholder: _QLPlaceholder? {
        if case .placeholder(let placeholder) = _content { return placeholder }
        return nil
    }
}

// MARK: - What a view shows

/// What a preview view draws.
enum _QLPreviewContent {
    /// No item, a load not yet arrived, or a closed view.
    case nothing
    case image(_QLShownImage)
    case placeholder(_QLPlaceholder)
}

/// A decoded image, as the view keeps it.
struct _QLShownImage {
    var decoded: _QLDecodedImage
    /// The image at its natural size in points.
    var image: NSImage

    @MainActor
    init(_ decoded: _QLDecodedImage) {
        self.decoded = decoded
        image = NSImage(cgImage: decoded.image, size: decoded.naturalSize)
    }
}

/// What the placeholder says.
struct _QLPlaceholder: Equatable, Sendable {
    /// The item's title, or its file's name.
    var name: String
    /// The kind of file, from its extension's type, when that is known.
    var kind: String?
}

// MARK: - Loading

/// How large to decode an image.
enum _QLDecodeLimit: Equatable, Sendable {
    /// As large as the image is drawn in a view of this size, in points, at
    /// this many pixels per point.
    case fit(viewSize: CGSize, scale: CGFloat)
    /// No more than this many pixels on the longest side.
    case longestSide(Int)
}

/// One load of one item.
struct _QLPreviewRequest: Sendable {
    var url: URL?
    var title: String?
    var generation: Int
    var limit: _QLDecodeLimit
    /// Whether this decodes the image shown again, larger.
    var isSharper: Bool
}

/// An image decoded for a preview.
struct _QLDecodedImage: Sendable {
    /// Upright, in a layout `NSImage` draws.
    var image: CGImage
    /// The size in points the image has at its own resolution, upright.
    var naturalSize: CGSize
    /// The image's full size in pixels, upright.
    var uprightPixelSize: CGSize
    /// The longest side of `image`, in pixels.
    var decodedLongestSide: Int
}

/// What a load made.
enum _QLPreviewResult: Sendable {
    case image(_QLDecodedImage)
    case placeholder(_QLPlaceholder)
}

/// Makes previews off the main thread.
enum _QLPreviewLoader {
    /// The most pixels an image is decoded with while its view has no area.
    static let unsizedDecodeLimit = 2048

    /// Loads run here, several at a time, below the main thread's priority.
    static let queue = DispatchQueue(label: "WSUQuartz.QLPreviewView.loading", qos: .userInitiated,
                                     attributes: .concurrent)

    /// For tests: called on the loading queue before a load reads anything.
    nonisolated(unsafe) static var _willLoad: (@Sendable (URL?) -> Void)?

    /// Makes the preview on the loading queue and hands it to `view` on the
    /// main thread, if the view still exists.
    @MainActor
    static func load(_ request: _QLPreviewRequest, for view: QLPreviewView) {
        let target = _QLWeakView(view)
        queue.async {
            _willLoad?(request.url)
            let result = preview(for: request)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { target.view?._receive(result, for: request) }
            }
        }
    }

    /// The preview of a request's item. Kinds of file are told apart here.
    static func preview(for request: _QLPreviewRequest) -> _QLPreviewResult {
        guard let url = request.url else {
            return .placeholder(_QLPlaceholder(name: request.title ?? "", kind: nil))
        }
        let type = UTType(filenameExtension: url.pathExtension.lowercased())
        let kind = type.flatMap { $0.isDynamic ? nil : $0.localizedDescription }
        let placeholder = _QLPreviewResult.placeholder(_QLPlaceholder(name: request.title ?? displayName(of: url),
                                                                      kind: kind))
        guard url.isFileURL else { return placeholder }
        // A file whose extension names a type that is not an image is not
        // read at all; an image, or a file whose type is unknown, is tried.
        if let type, !type.isDynamic, !type.conforms(to: .image) { return placeholder }
        guard let image = decodeImage(at: url, limit: request.limit) else { return placeholder }
        return .image(image)
    }

    /// The file's name, as the placeholder and accessibility show it.
    static func displayName(of url: URL) -> String {
        let name = url.lastPathComponent
        return name.isEmpty ? url.absoluteString : name
    }

    /// The first image of a file, upright, decoded no larger than `limit`
    /// allows. Nil when the file cannot be read or is no image ImageIO knows.
    static func decodeImage(at url: URL, limit: _QLDecodeLimit) -> _QLDecodedImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetStatus(source) == .statusComplete, CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) else { return nil }
        func number(_ key: CFString) -> Double? { (properties[key] as? NSNumber)?.doubleValue }
        guard let width = number(kCGImagePropertyPixelWidth), let height = number(kCGImagePropertyPixelHeight),
              width > 0, height > 0 else { return nil }
        func resolution(_ key: CFString) -> Double {
            guard let dpi = number(key), dpi.isFinite, dpi > 0 else { return 72 }
            return dpi
        }
        let (dpiX, dpiY) = (resolution(kCGImagePropertyDPIWidth), resolution(kCGImagePropertyDPIHeight))
        // Orientations 5 to 8 turn the image a quarter: its sides swap.
        let turned = (5...8).contains(Int(number(kCGImagePropertyOrientation) ?? 1))
        let pixels = turned ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
        let (uprightDPIX, uprightDPIY) = turned ? (dpiY, dpiX) : (dpiX, dpiY)
        let natural = CGSize(width: pixels.width * 72 / uprightDPIX, height: pixels.height * 72 / uprightDPIY)
        let longest = Int(max(width, height))
        let maxPixels: Int
        switch limit {
        case .longestSide(let limit):
            maxPixels = min(longest, max(1, limit))
        case .fit(let viewSize, let scale):
            let fit = min(1, viewSize.width / natural.width, viewSize.height / natural.height)
            let drawn = CGSize(width: natural.width * fit, height: natural.height * fit)
            maxPixels = pixelsNeeded(drawnSize: drawn, scale: scale, uprightPixels: pixels)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return _QLDecodedImage(image: drawable(thumbnail), naturalSize: natural, uprightPixelSize: pixels,
                               decodedLongestSide: max(thumbnail.width, thumbnail.height))
    }

    /// The longest side, in pixels, of an image of `uprightPixels` that is
    /// drawn `drawnSize` points large at `scale` pixels a point. Never more
    /// than the image has.
    static func pixelsNeeded(drawnSize: CGSize, scale: CGFloat, uprightPixels: CGSize) -> Int {
        guard uprightPixels.width > 0, uprightPixels.height > 0 else { return 1 }
        let fraction = max(drawnSize.width * scale / uprightPixels.width,
                           drawnSize.height * scale / uprightPixels.height)
        let longest = max(uprightPixels.width, uprightPixels.height)
        // The tolerance keeps a product that should be whole from rounding up.
        let needed = (fraction * longest - 1e-6).rounded(.up)
        return Int(min(longest, max(1, needed)))
    }

    /// The image in a layout `NSImage` can draw.
    ///
    /// WORKAROUND (AppKit): `NSImage` draws a `CGImage` only when its pixels
    /// are 32-bit premultiplied RGBA or BGRA, and traps on any other. ImageIO's
    /// thumbnails of gray images are 8-bit gray, so those are converted here.
    /// Remove this once `NSImage._platformImage()` converts other layouts.
    static func drawable(_ image: CGImage) -> CGImage {
        if image.bitsPerComponent == 8, image.bitsPerPixel == 32 {
            switch (image.alphaInfo, image.byteOrderInfo) {
            case (.premultipliedFirst, .order32Little), (.noneSkipFirst, .order32Little),
                 (.premultipliedLast, .orderDefault), (.premultipliedLast, .order32Big),
                 (.noneSkipLast, .orderDefault), (.noneSkipLast, .order32Big):
                return image
            default:
                break
            }
        }
        return CGImage.decoded(width: image.width, height: image.height, bytes: image.pixels(in: .pbgra),
                               stride: image.width * 4, layout: .pbgra)
    }
}

/// A preview view, held weakly by a load that may outlive it. Read only on
/// the main thread.
private final class _QLWeakView: @unchecked Sendable {
    weak var view: QLPreviewView?

    @MainActor
    init(_ view: QLPreviewView) { self.view = view }
}

/// Watches one window for closing.
private final class _QLWindowCloseObserver {
    private var token: (any NSObjectProtocol)?

    @MainActor
    func observe(_ window: NSWindow, _ handler: @escaping @MainActor () -> Void) {
        stop()
        token = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window,
                                                       queue: nil) { _ in
            MainActor.assumeIsolated { handler() }
        }
    }

    func stop() {
        guard let token else { return }
        NotificationCenter.default.removeObserver(token)
        self.token = nil
    }

    deinit { stop() }
}
