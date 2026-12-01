@testable import WSUAppKit
@testable import WSUQuartz
import WSUImageIO
import WSUPlatform
import XCTest

// What the preview view's tests share: a headless platform of the test's
// own, a shown window, image files made with the project's ImageIO in a
// temporary folder of the test's own, and readers of what a view drew.

/// Installs a fresh headless platform and forgets every window of the last one.
@MainActor
@discardableResult
func installHeadlessPlatform() -> HeadlessPlatform {
    let application = NSApplication.shared
    application._resetRuntimeState()
    application.delegate = nil
    let platform = HeadlessPlatform()
    Platform.install(platform)
    return platform
}

/// Runs a test body on the main actor, where XCTest already is.
func onMainActor(_ body: @MainActor () throws -> Void) rethrows {
    try MainActor.assumeIsolated(body)
}

func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> NSRect {
    NSRect(x: x, y: y, width: width, height: height)
}

/// A titled window with 400 by 300 points of content, shown.
@MainActor
func makeShownWindow() -> NSWindow {
    let window = NSWindow(contentRect: rect(100, 200, 400, 300), styleMask: [.titled, .closable, .resizable],
                          backing: .buffered, defer: false)
    window.makeKeyAndOrderFront(nil)
    return window
}

/// An image the view drew, and where.
@MainActor
struct DrawnImage {
    var image: HeadlessImage
    var rect: CGRect
    var pixelWidth: Int { image.pixels?.width ?? 0 }
    var pixelHeight: Int { image.pixels?.height ?? 0 }

    /// The colour of one pixel, top-left origin, as straight RGBA bytes.
    func rgba(x: Int, y: Int) -> (r: Int, g: Int, b: Int, a: Int)? {
        guard let bitmap = image.pixels, x >= 0, y >= 0, x < bitmap.width, y < bitmap.height else { return nil }
        let offset = y * bitmap.bytesPerRow + x * 4
        let bytes = bitmap.data.withUnsafeBytes { Array($0[offset..<(offset + 4)]) }
        // The headless platform keeps pixels as BGRA.
        return (Int(bytes[2]), Int(bytes[1]), Int(bytes[0]), Int(bytes[3]))
    }
}

extension NSView {
    /// The view's canvas, if it drew anything.
    @MainActor
    var headlessCanvas: HeadlessCanvasElement? {
        (_platformElement as? HeadlessElement)?.children.compactMap { $0 as? HeadlessCanvasElement }.first
    }

    /// Every image the view's last drawing drew.
    @MainActor
    var drawnImages: [DrawnImage] {
        (headlessCanvas?.commands ?? []).compactMap { command in
            guard case .image(let image, let rect, _, _) = command, let headless = image as? HeadlessImage else {
                return nil
            }
            return DrawnImage(image: headless, rect: rect)
        }
    }

    /// The text of every string the view's last drawing drew.
    @MainActor
    var drawnTexts: [String] {
        (headlessCanvas?.commands ?? []).compactMap { command in
            guard case .text(let runs, _, _) = command else { return nil }
            return runs.map(\.text).joined()
        }
    }
}

extension XCTestCase {
    /// A folder of the test's own, removed when the test ends.
    func makeTemporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("WSUQuartzTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// An opaque RGB image whose pixels `color(x, y)` gives.
    func makeImage(width: Int, height: Int, color: (Int, Int) -> (UInt8, UInt8, UInt8) = { _, _ in (40, 120, 200) })
        -> CGImage {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let (r, g, b) = color(x, y)
                bytes += [r, g, b, 255]
            }
        }
        let provider = CGDataProvider(data: Data(bytes) as NSData)!
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider,
                       decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    /// An 8-bit gray image of one shade.
    func makeGrayImage(width: Int, height: Int, shade: UInt8) -> CGImage {
        let provider = CGDataProvider(data: Data(repeating: shade, count: width * height) as NSData)!
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                       space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider,
                       decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    /// Writes images to a file of a format, with properties for each.
    @discardableResult
    func writeImages(_ images: [CGImage], to url: URL, type: String, properties: [CFString: Any]? = nil) throws -> URL {
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, type as CFString, images.count, nil),
                                        "no destination for \(type)")
        for image in images {
            CGImageDestinationAddImage(destination, image, properties.map { $0 as CFDictionary })
        }
        XCTAssertTrue(CGImageDestinationFinalize(destination), "writing \(url.lastPathComponent)")
        return url
    }

    /// Waits until `view` reports a result for `url` that it took, or (with
    /// `accepted` false) dropped, then runs the display pass.
    @MainActor
    func waitForResult(for url: URL, in view: QLPreviewView, accepted: Bool = true, platform: HeadlessPlatform,
                       file: StaticString = #filePath, line: UInt = #line) {
        let arrived = expectation(description: "\(accepted ? "took" : "dropped") \(url.lastPathComponent)")
        arrived.assertForOverFulfill = false
        view._resultDidArrive = { arrivedURL, wasAccepted in
            if arrivedURL == url, wasAccepted == accepted { arrived.fulfill() }
        }
        wait(for: [arrived], timeout: 30)
        view._resultDidArrive = nil
        platform.runPostedWork()
    }
}

/// A count that any thread may add to.
final class LoadCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

/// An item with a title and display state of its own.
final class TitledItem: NSObject, QLPreviewItem {
    let url: URL
    let title: String
    let state: Int

    init(url: URL, title: String, state: Int) {
        self.url = url
        self.title = title
        self.state = state
    }

    var previewItemURL: URL! { url }
    var previewItemTitle: String! { title }
    var previewItemDisplayState: Any! { state }
}
