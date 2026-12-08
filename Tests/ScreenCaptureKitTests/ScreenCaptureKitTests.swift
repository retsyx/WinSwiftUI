import WSUPlatform
import WSUScreenCaptureKit
import XCTest

/// Images of the process's own windows: Sources/ScreenCaptureKit, on the
/// headless platform, whose windows' content is drawn in software. The Win32
/// capture the bridge platform makes is tested in WSUBridgePlatformTests.
@MainActor
final class ScreenCaptureKitTests: XCTestCase {
    private var platform: HeadlessPlatform!

    override func setUp() async throws {
        platform = HeadlessPlatform()
        // The primary display, and one to its right at twice the pixels.
        platform.screens = [
            ScreenInfo(frame: CGRect(x: 0, y: 0, width: 1000, height: 800), workArea: CGRect(x: 0, y: 0, width: 1000, height: 760),
                       scale: 1, isPrimary: true),
            ScreenInfo(frame: CGRect(x: 1000, y: 0, width: 800, height: 600), workArea: CGRect(x: 1000, y: 0, width: 800, height: 600),
                       scale: 2, isPrimary: false),
        ]
        Platform.install(platform)
    }

    override func tearDown() async throws {
        Platform.install(nil)
    }

    private let red = PlatformColor(red: 1, green: 0, blue: 0)
    private let green = PlatformColor(red: 0, green: 1, blue: 0)
    private let blue = PlatformColor(red: 0, green: 0, blue: 1)

    /// A borderless window with its content in one colour, shown.
    @discardableResult
    private func window(_ frame: CGRect, _ color: PlatformColor, owner: (any PlatformWindow)? = nil) -> any PlatformWindow {
        let window = platform.makeWindow(style: [.borderless])
        window.frame = frame
        let fill = platform.makeContainer()
        fill.frame = CGRect(origin: .zero, size: frame.size)
        fill.background = color
        window.root.insertChild(fill, at: nil)
        window.owner = owner
        window.show(activating: false)
        return window
    }

    /// A pixel of an image, as (red, green, blue, alpha), from its top-left corner.
    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> [Int] {
        let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self) + (y * image.width + x) * 4
        return [Int(bytes[2]), Int(bytes[1]), Int(bytes[0]), Int(bytes[3])]
    }

    func testTheContentIsThisProcesssWindowsAndTheDisplays() async throws {
        window(CGRect(x: 100, y: 120, width: 200, height: 100), red)
        let content = try await SCShareableContent.currentProcess
        XCTAssertEqual(content.applications.map(\.processID), [ProcessInfo.processInfo.processIdentifier])
        XCTAssertEqual(content.displays.map(\.frame), [CGRect(x: 0, y: 0, width: 1000, height: 800),
                                                       CGRect(x: 1000, y: 0, width: 800, height: 600)])
        XCTAssertEqual(content.displays.map(\.width), [1000, 800])
        XCTAssertEqual(content.windows.map(\.frame), [CGRect(x: 100, y: 120, width: 200, height: 100)])
        XCTAssertEqual(content.windows.first?.owningApplication?.processID, ProcessInfo.processInfo.processIdentifier)
        let filter = SCContentFilter(display: content.displays[1], including: content.applications, exceptingWindows: [])
        XCTAssertEqual(filter.pointPixelScale, 2)
        XCTAssertEqual(filter.contentRect, CGRect(x: 0, y: 0, width: 800, height: 600))
    }

    /// The region shows the windows, the front one over the other, and is
    /// transparent where no window of the process is.
    func testACaptureShowsTheWindowsBackToFrontAndNothingElse() async throws {
        window(CGRect(x: 100, y: 100, width: 200, height: 160), red)
        window(CGRect(x: 200, y: 180, width: 160, height: 120), green)
        let content = try await SCShareableContent.currentProcess
        XCTAssertEqual(content.windows.count, 2)
        let filter = SCContentFilter(display: content.displays[0], including: content.applications, exceptingWindows: [])
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = CGRect(x: 80, y: 80, width: 320, height: 260)
        configuration.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        XCTAssertEqual(image.width, 320)
        XCTAssertEqual(image.height, 260)
        XCTAssertEqual(pixel(image, 150 - 80, 130 - 80), [255, 0, 0, 255])
        XCTAssertEqual(pixel(image, 250 - 80, 220 - 80), [0, 255, 0, 255], "the window shown last is in front")
        XCTAssertEqual(pixel(image, 90 - 80, 320 - 80)[3], 0, "where no window is, the image is transparent")

        // Less the front window, the other shows where it was.
        let front = try XCTUnwrap(content.windows.first)
        let without = SCContentFilter(display: content.displays[0], including: content.applications, exceptingWindows: [front])
        let behind = try await SCScreenshotManager.captureImage(contentFilter: without, configuration: configuration)
        XCTAssertEqual(pixel(behind, 250 - 80, 220 - 80), [255, 0, 0, 255])
        XCTAssertEqual(pixel(behind, 330 - 80, 280 - 80)[3], 0)
        // A filter of one window.
        let only = SCContentFilter(display: content.displays[0], including: [front])
        let alone = try await SCScreenshotManager.captureImage(contentFilter: only, configuration: configuration)
        XCTAssertEqual(pixel(alone, 150 - 80, 130 - 80)[3], 0)
        XCTAssertEqual(pixel(alone, 250 - 80, 220 - 80), [0, 255, 0, 255])
    }

    /// An owned window is in front of its owner even when the owner was shown after it.
    func testAnOwnedWindowIsInFrontOfItsOwner() async throws {
        let owner = window(CGRect(x: 100, y: 100, width: 200, height: 200), red)
        window(CGRect(x: 150, y: 150, width: 50, height: 50), blue, owner: owner)
        owner.show(activating: false)
        let content = try await SCShareableContent.currentProcess
        let filter = SCContentFilter(display: content.displays[0], including: content.applications, exceptingWindows: [])
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = CGRect(x: 100, y: 100, width: 200, height: 200)
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        XCTAssertEqual(pixel(image, 75, 75), [0, 0, 255, 255])
    }

    /// On a display at twice the pixels, the image has twice the pixels of
    /// the region; a configured size scales it.
    func testTheDisplaysScaleAndAConfiguredSize() async throws {
        window(CGRect(x: 1100, y: 100, width: 100, height: 100), blue)
        let content = try await SCShareableContent.currentProcess
        let filter = SCContentFilter(display: content.displays[1], including: content.applications, exceptingWindows: [])
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = CGRect(x: 50, y: 50, width: 200, height: 100)
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        XCTAssertEqual(image.width, 400)
        XCTAssertEqual(image.height, 200)
        XCTAssertEqual(pixel(image, (1150 - 1050) * 2, (120 - 50) * 2), [0, 0, 255, 255])
        XCTAssertEqual(pixel(image, 10, 10)[3], 0)

        configuration.width = 100
        configuration.height = 50
        let small = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        XCTAssertEqual(small.width, 100)
        XCTAssertEqual(small.height, 50)
        XCTAssertEqual(pixel(small, 40, 25)[2], 255)
    }

    func testAnEmptyRegionIsRefused() async throws {
        let content = try await SCShareableContent.currentProcess
        let filter = SCContentFilter(display: content.displays[0], including: [], exceptingWindows: [])
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = CGRect(x: 0, y: 0, width: 0, height: 10)
        do {
            _ = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
            XCTFail("an empty region was captured")
        } catch let error as SCStreamError {
            XCTAssertEqual(error.code, .invalidParameter)
        }
    }
}
