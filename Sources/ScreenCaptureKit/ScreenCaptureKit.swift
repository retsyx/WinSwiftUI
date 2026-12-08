// WSUScreenCaptureKit: stands in for Apple's ScreenCaptureKit.
//
// Images of the process's own windows, as a Mac captures an app's own
// content without asking for Screen Recording permission. What can be
// captured is `SCShareableContent.currentProcess`: the displays, and this
// process's windows that are shown. The platform makes the images
// (`PlatformScreenCapture`: on Windows each window draws itself, so what
// another app shows over it never appears; Sources/WSUBridgePlatform/
// ScreenCapture.swift). Content of every app (`SCShareableContent.current`)
// and streams are not offered.
//
// Coordinates are a Mac's: points, from the primary display's top-left
// corner, y downward. They are the platform's screen coordinates moved so
// that the primary display's corner is the origin.

@_exported import Foundation
@_exported import WSUCoreFoundation
@_exported import WSUCoreGraphics
import ShimSupport
import WSUPlatform

// MARK: Errors

/// The domain of ScreenCaptureKit's errors.
public let SCStreamErrorDomain = "com.apple.ScreenCaptureKit.SCStreamErrorDomain"

/// ScreenCaptureKit's errors.
public struct SCStreamError: Error, Sendable {
    public enum Code: Int, Sendable {
        case internalError = -3811
        case invalidParameter = -3812
    }

    public let code: Code
    public var errorCode: Int { code.rawValue }
    public init(_ code: Code) { self.code = code }
}

// MARK: Content

/// What can be captured: displays, applications and their windows.
open class SCShareableContent: NSObject, @unchecked Sendable {
    private let content: (displays: [SCDisplay], applications: [SCRunningApplication], windows: [SCWindow])

    init(displays: [SCDisplay], applications: [SCRunningApplication], windows: [SCWindow]) {
        content = (displays, applications, windows)
    }

    /// The displays, the primary first.
    open var displays: [SCDisplay] { content.displays }
    /// The applications whose windows are here.
    open var applications: [SCRunningApplication] { content.applications }
    /// The windows that are shown, front to back.
    open var windows: [SCWindow] { content.windows }

    /// What this process can capture of its own: the displays, and its windows.
    open class var currentProcess: SCShareableContent {
        get async throws { await MainActor.run { Capture.currentProcess() } }
    }

    /// `currentProcess`, given to a completion handler.
    open class func getCurrentProcessShareableContent(
        completionHandler: @escaping @Sendable (SCShareableContent?, (any Error)?) -> Void
    ) {
        Task { @MainActor in completionHandler(Capture.currentProcess(), nil) }
    }

    /// The content of every application. Not offered: it would capture what
    /// other apps show, which a Mac allows only with the user's permission.
    open class var current: SCShareableContent {
        get async throws { unimplemented() }
    }
}

/// A running application whose content can be captured.
open class SCRunningApplication: NSObject, @unchecked Sendable {
    public let processID: Int32
    public let bundleIdentifier: String
    public let applicationName: String

    init(processID: Int32, bundleIdentifier: String, applicationName: String) {
        self.processID = processID
        self.bundleIdentifier = bundleIdentifier
        self.applicationName = applicationName
    }
}

/// A display whose content can be captured.
open class SCDisplay: NSObject, @unchecked Sendable {
    public let displayID: CGDirectDisplayID
    /// In points, from the primary display's top-left corner.
    public let frame: CGRect
    /// The width, in points.
    public var width: Int { Int(frame.width) }
    /// The height, in points.
    public var height: Int { Int(frame.height) }

    /// Pixels to a point.
    let scale: Double
    /// The display in the platform's screen coordinates.
    let platformFrame: CGRect

    init(displayID: CGDirectDisplayID, frame: CGRect, scale: Double, platformFrame: CGRect) {
        self.displayID = displayID
        self.frame = frame
        self.scale = scale
        self.platformFrame = platformFrame
    }
}

/// A window whose content can be captured.
open class SCWindow: NSObject, @unchecked Sendable {
    public let windowID: CGWindowID
    /// In points, from the primary display's top-left corner.
    public let frame: CGRect
    public let title: String?
    public let owningApplication: SCRunningApplication?
    /// Always 0: the windows listed are an application's ordinary ones.
    public let windowLayer: Int
    public let isOnScreen: Bool

    /// The platform's identifier of the window.
    let platformID: UInt
    /// The window in the platform's screen coordinates.
    let platformFrame: CGRect
    /// Pixels to a point on the display the window is on.
    let scale: Double

    init(platformID: UInt, frame: CGRect, platformFrame: CGRect, scale: Double, title: String?,
         owningApplication: SCRunningApplication?) {
        self.platformID = platformID
        windowID = CGWindowID(truncatingIfNeeded: platformID)
        self.frame = frame
        self.platformFrame = platformFrame
        self.scale = scale
        self.title = title
        self.owningApplication = owningApplication
        windowLayer = 0
        isOnScreen = true
    }
}

// MARK: Filters and configuration

/// Which content a capture takes.
open class SCContentFilter: NSObject, @unchecked Sendable {
    private enum Windows {
        /// The applications' windows that are shown when the capture is made, less some.
        case ofApplications(Set<Int32>, excepting: Set<UInt>)
        /// These windows, as they are when the capture is made.
        case these([UInt])
    }

    /// The display captured, or nil for a window wherever it is.
    let display: SCDisplay?
    private let window: SCWindow?
    private let windows: Windows

    /// The display's content of the given applications, less some windows.
    public init(display: SCDisplay, including applications: [SCRunningApplication], exceptingWindows: [SCWindow]) {
        self.display = display
        window = nil
        windows = .ofApplications(Set(applications.map(\.processID)), excepting: Set(exceptingWindows.map(\.platformID)))
    }

    /// The display's content of the given windows.
    public init(display: SCDisplay, including windows: [SCWindow]) {
        self.display = display
        window = nil
        self.windows = .these(windows.map(\.platformID))
    }

    /// One window, wherever it is.
    public init(desktopIndependentWindow window: SCWindow) {
        display = nil
        self.window = window
        windows = .these([window.platformID])
    }

    /// Pixels to a point where the content is.
    open var pointPixelScale: Float { Float(display?.scale ?? window?.scale ?? 1) }

    /// The content's rectangle, in points: the display's, or the window's.
    open var contentRect: CGRect {
        CGRect(origin: .zero, size: display?.frame.size ?? window?.frame.size ?? .zero)
    }

    /// Where the content's top-left corner is, in the platform's screen coordinates.
    var platformOrigin: CGPoint { display?.platformFrame.origin ?? window?.platformFrame.origin ?? .zero }

    /// The platform's identifiers of the windows to draw, now.
    @MainActor
    func platformWindows(_ capture: any PlatformScreenCapture) -> [UInt] {
        switch windows {
        case .these(let ids):
            return ids
        case .ofApplications(let processes, let excepted):
            guard processes.contains(Capture.processID) else { return [] }
            return capture.capturableWindows().map(\.id).filter { !excepted.contains($0) }
        }
    }
}

/// How a capture is made.
open class SCStreamConfiguration: NSObject, @unchecked Sendable {
    override public init() {}

    /// The output's width in pixels; 0 for the captured region's own.
    open var width: Int = 0
    /// The output's height in pixels; 0 for the captured region's own.
    open var height: Int = 0
    /// The part of the content captured, in points from its top-left
    /// corner; null for all of it.
    open var sourceRect: CGRect = .null
    /// Whether the pointer is drawn where it is over the region.
    open var showsCursor: Bool = true
    /// The output's colour space.
    open var colorSpaceName: CFString = CGColorSpace.sRGB as NSString
}

// MARK: Screenshots

/// Captures single images.
open class SCScreenshotManager: NSObject, @unchecked Sendable {
    /// An image of the filter's content, made as the configuration says.
    open class func captureImage(contentFilter: SCContentFilter, configuration: SCStreamConfiguration) async throws -> CGImage {
        try await MainActor.run { try Capture.image(contentFilter, configuration) }
    }

    /// `captureImage(contentFilter:configuration:)`, given to a completion handler.
    open class func captureImage(
        contentFilter: SCContentFilter, configuration: SCStreamConfiguration,
        completionHandler: (@Sendable (CGImage?, (any Error)?) -> Void)?
    ) {
        Task { @MainActor in
            do {
                completionHandler?(try Capture.image(contentFilter, configuration), nil)
            } catch {
                completionHandler?(nil, error)
            }
        }
    }
}

// MARK: The work, on the platform

@MainActor
enum Capture {
    static let processID = ProcessInfo.processInfo.processIdentifier

    /// The platform, which makes the images.
    static var platform: any PlatformScreenCapture {
        guard let capture = Platform.current as? any PlatformScreenCapture else {
            unimplemented("capturing windows on a platform that cannot")
        }
        return capture
    }

    static func currentProcess() -> SCShareableContent {
        let application = SCRunningApplication(
            processID: processID, bundleIdentifier: Bundle.main.bundleIdentifier ?? "",
            applicationName: (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? ProcessInfo.processInfo.processName)
        let screens = Platform.current.screens
        let primary = (screens.first(where: \.isPrimary) ?? screens.first)?.frame.origin ?? .zero
        func local(_ rect: CGRect) -> CGRect { rect.offsetBy(dx: -primary.x, dy: -primary.y) }
        let ordered = screens.filter(\.isPrimary) + screens.filter { !$0.isPrimary }
        let displays = ordered.enumerated().map { index, screen in
            SCDisplay(displayID: CGDirectDisplayID(index + 1), frame: local(screen.frame), scale: screen.scale,
                      platformFrame: screen.frame)
        }
        let windows = platform.capturableWindows().map { window in
            let center = CGPoint(x: window.frame.midX, y: window.frame.midY)
            let scale = (screens.first { $0.frame.contains(center) } ?? screens.first(where: \.isPrimary))?.scale ?? 1
            return SCWindow(platformID: window.id, frame: local(window.frame), platformFrame: window.frame, scale: scale,
                            title: window.title, owningApplication: application)
        }
        return SCShareableContent(displays: displays, applications: [application], windows: windows)
    }

    static func image(_ filter: SCContentFilter, _ configuration: SCStreamConfiguration) throws -> CGImage {
        let source = configuration.sourceRect.isNull ? filter.contentRect : configuration.sourceRect
        guard source.width > 0, source.height > 0, configuration.width >= 0, configuration.height >= 0 else {
            throw SCStreamError(.invalidParameter)
        }
        let scale = Double(filter.pointPixelScale)
        let region = source.offsetBy(dx: filter.platformOrigin.x, dy: filter.platformOrigin.y)
        let capture = platform
        guard let bitmap = capture.capture(region, scale: scale, windows: filter.platformWindows(capture),
                                           cursor: configuration.showsCursor)
        else { throw SCStreamError(.internalError) }

        let space = CGColorSpace(name: configuration.colorSpaceName) ?? CGColorSpace(name: CGColorSpace.sRGB)!
        let info = CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
        guard let captured = CGImage(width: bitmap.width, height: bitmap.height, bitsPerComponent: 8, bitsPerPixel: 32,
                                     bytesPerRow: bitmap.bytesPerRow, space: space, bitmapInfo: info,
                                     provider: CGDataProvider(bytes: bitmap.data), decode: nil, shouldInterpolate: true,
                                     intent: .defaultIntent)
        else { throw SCStreamError(.internalError) }
        let outputWidth = configuration.width > 0 ? configuration.width : bitmap.width
        let outputHeight = configuration.height > 0 ? configuration.height : bitmap.height
        guard outputWidth != bitmap.width || outputHeight != bitmap.height else { return captured }
        // A different size: the region drawn to fill it.
        guard let context = CGContext(data: nil, width: outputWidth, height: outputHeight, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: info.rawValue)
        else { throw SCStreamError(.internalError) }
        context.interpolationQuality = .high
        context.draw(captured, in: CGRect(x: 0, y: 0, width: outputWidth, height: outputHeight))
        guard let scaled = context.makeImage() else { throw SCStreamError(.internalError) }
        return scaled
    }
}
