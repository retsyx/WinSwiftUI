// This file is written the way a Mac app's source is: Apple's module names,
// and the calls, in the shapes, with which LAD draws an attached SVG file off
// screen with WebKit and measures the picture with Accelerate. The target is
// compiled with the module aliases an app adapter passes (see Package.swift).
// The two imports below are what the lowering tool puts at the top of every
// app file.
import ObjectiveC
import FoundationCompat

import Accelerate
import AppKit
import os
import WebKit
import XCTest

// What follows the app's own imports is the test's: where the bridge is, and
// a listener on the loopback address.
import WinSDK
import WSUPlatform

/// Draws an SVG file as a page shows an image, on a canvas, in a page that
/// may load only itself and whose own scripts are not allowed, and gives the
/// picture on white, or on black where it stands out only there.
@MainActor
final class Drawing: NSObject, WKURLSchemeHandler, WKNavigationDelegate {
    private typealias Reply<Value> = (Result<Value, any Error>) -> Void

    struct Failure: Error, Equatable {
        var reason: String
    }

    nonisolated private static let longestSide = 2_000.0

    /// Call from a background thread: it waits for the main thread and WebKit.
    nonisolated static func draw(_ svg: Data, timeLimit: TimeInterval = 30) throws -> CGImage {
        dispatchPrecondition(condition: .notOnQueue(.main))
        let drawing = DispatchQueue.main.sync { Drawing(svg) }
        defer { DispatchQueue.main.async { drawing.webView = nil } }
        let deadline = DispatchTime.now() + timeLimit
        try answer(before: deadline) { drawing.open(reply: $0) }
        let size = try answer(before: deadline) { drawing.measure(reply: $0) }
        try answer(before: deadline) { drawing.paint(size, reply: $0) }
        let onWhite = try answer(before: deadline) { drawing.snapshot(on: "white", reply: $0) }
        if 1.05 / (try luminances(of: onWhite).lowerBound + 0.05) >= 3 { return onWhite }
        return try answer(before: deadline) { drawing.snapshot(on: "black", reply: $0) }
    }

    /// Waits for a step taken on the main thread.
    nonisolated private static func answer<Value>(before deadline: DispatchTime,
                                                  _ step: @escaping @MainActor (@escaping Reply<Value>) -> Void) throws -> Value {
        let answered = DispatchSemaphore(value: 0)
        let answer = OSAllocatedUnfairLock<Result<Value, any Error>?>(uncheckedState: nil)
        DispatchQueue.main.async {
            step { result in
                answer.withLockUnchecked { $0 = result }
                answered.signal()
            }
        }
        guard answered.wait(timeout: deadline) == .success, let result = answer.withLockUnchecked({ $0 }) else {
            throw Failure(reason: "too slow")
        }
        return try result.get()
    }

    /// The darkest and the lightest luminance in the image.
    nonisolated static func luminances(of image: CGImage) throws -> ClosedRange<Double> {
        guard let space = CGColorSpace(name: CGColorSpace.linearGray),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
            throw Failure(reason: "no gray context")
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        var pixels = vImage_Buffer(data: context.data, height: vImagePixelCount(image.height), width: vImagePixelCount(image.width),
                                   rowBytes: context.bytesPerRow)
        var counts = [vImagePixelCount](repeating: 0, count: 256)
        vImageHistogramCalculation_Planar8(&pixels, &counts, vImage_Flags(kvImageNoFlags))
        let present = counts.indices.filter { counts[$0] > 0 }
        return Double(present.first ?? 0) / 255 ... Double(present.last ?? 255) / 255
    }

    private var webView: WKWebView?
    private let svg: Data
    private var opened: Reply<Void>?

    private init(_ svg: Data) { self.svg = svg }

    private func open(reply: @escaping Reply<Void>) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.setURLSchemeHandler(self, forURLScheme: Self.page.scheme!)
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 100, height: 100), configuration: configuration)
        webView.appearance = NSAppearance(named: .aqua)
        webView.navigationDelegate = self
        self.webView = webView
        opened = reply
        webView.load(URLRequest(url: Self.page))
    }

    private func measure(reply: @escaping Reply<CGSize>) {
        run("""
            const image = new Image();
            image.src = URL.createObjectURL(await (await fetch("drawing")).blob());
            await image.decode();
            document.body.replaceChildren(image);
            return [image.naturalWidth, image.naturalHeight];
            """) { result in
            reply(result.flatMap { found in
                guard let sides = found as? [Double], sides.count == 2, sides.allSatisfy({ $0.isFinite && $0 > 0 }) else {
                    return .failure(Failure(reason: "no drawing"))
                }
                return .success(CGSize(width: sides[0], height: sides[1]))
            })
        }
    }

    private func paint(_ size: CGSize, reply: @escaping Reply<Void>) {
        // A snapshot has as many pixels to a point as the screen.
        let density = NSScreen.main?.backingScaleFactor ?? 1
        let scale = Self.longestSide / max(size.width, size.height) / density
        let points = CGSize(width: max(1, (size.width * scale).rounded()), height: max(1, (size.height * scale).rounded()))
        webView?.setFrameSize(points)
        run("""
            const [image] = document.images, canvas = document.createElement("canvas");
            canvas.width = width * density;
            canvas.height = height * density;
            canvas.style = `display: block; width: ${width}px; height: ${height}px`;
            canvas.getContext("2d").drawImage(image, 0, 0, canvas.width, canvas.height);
            document.body.replaceChildren(canvas);
            """, ["size": [size.width, size.height], "width": points.width, "height": points.height, "density": density]) { reply($0.map { _ in }) }
    }

    private func snapshot(on background: String, reply: @escaping Reply<CGImage>) {
        run("document.body.style.background = background", ["background": background]) { [weak self] result in
            if case .failure(let error) = result { return reply(.failure(error)) }
            self?.webView?.takeSnapshot(with: nil) { image, _ in
                guard let image = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                    return reply(.failure(Failure(reason: "no snapshot")))
                }
                reply(.success(image))
            }
        }
    }

    /// Runs a script of the app's own, which the page and the drawing can't see.
    private func run(_ script: String, _ arguments: [String: Any] = [:], reply: @escaping Reply<Any?>) {
        webView?.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .defaultClient) { result in
            switch result {
            case .success(let value): reply(.success(value))
            case .failure(let error as WKError) where error.code == .javaScriptExceptionOccurred: reply(.failure(Failure(reason: "script")))
            case .failure: reply(.failure(Failure(reason: "process")))
            }
        }
    }

    private static let page = URL(string: "app-drawing://svg/page")!
    private static let html = """
        <!DOCTYPE html>
        <meta http-equiv="Content-Security-Policy"
              content="default-src 'none'; connect-src app-drawing: blob:; img-src blob:; style-src 'unsafe-inline'">
        <style>html { overflow: hidden } body { margin: 0 } img { visibility: hidden }</style>
        <body></body>
        """

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url, let (body, type) = ["/page": (Data(Self.html.utf8), "text/html"),
                                                              "/drawing": (svg, "image/svg+xml")][url.path],
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": type]) else {
            return task.didFailWithError(URLError(.unsupportedURL))
        }
        task.didReceive(response)
        task.didReceive(body)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(action.request.url == Self.page && opened != nil ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let opened else { return }
        self.opened = nil
        opened(.success(()))
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        opened?(.failure(error))
        opened = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        opened?(.failure(error))
        opened = nil
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        opened?(.failure(Failure(reason: "process")))
        opened = nil
    }
}

final class DrawingAppShapedTests: XCTestCase {
    /// As an app's own tests are run: the headless platform by the
    /// environment, and the bridge found by its path.
    private static let prepared: Bool = {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let bridge = root.appendingPathComponent("Bridge/build/Release/WSUBridge.dll").path
        guard FileManager.default.fileExists(atPath: bridge) else { return false }
        for (name, value) in [("WSU_BRIDGE_PATH", bridge), ("WSU_PLATFORM", "headless")] {
            _ = name.withCString(encodedAs: UTF16.self) { name in value.withCString(encodedAs: UTF16.self) { SetEnvironmentVariableW(name, $0) } }
        }
        return true
    }()

    override func setUpWithError() throws {
        try XCTSkipUnless(Self.prepared, "the bridge is not built here; run Bridge\\build.ps1")
    }

    private func picture(of svg: String) async throws -> Pixels {
        let image = try await Task.detached { try Drawing.draw(Data(svg.utf8)) }.value
        return try Pixels(image)
    }

    func testADrawingIsDrawnLargeOnACanvasInAPageWhoseScriptsAreNotAllowed() async throws {
        let picture = try await picture(of: """
            <svg xmlns="http://www.w3.org/2000/svg" width="24" height="12" onload="document.documentElement.innerHTML = ''">
            <rect width="12" height="12" fill="red"/><rect x="12" width="12" height="12" fill="blue"/>
            <script>document.documentElement.innerHTML = ''</script></svg>
            """)
        XCTAssertEqual([picture.width, picture.height], [2000, 1000])
        XCTAssertEqual(picture.color(0.25, 0.5), [255, 0, 0, 255])
        XCTAssertEqual(picture.color(0.75, 0.5), [0, 0, 255, 255])
        XCTAssertEqual(picture.color(0, 0), [255, 0, 0, 255], "The drawing reaches the picture's corners.")
        XCTAssertEqual(picture.color(0.9999, 0.9999), [0, 0, 255, 255])
    }

    /// The picture's background is the one the drawing stands out from: its
    /// luminances are measured in a linear gray context, with vImage.
    func testADrawingStandsOutFromItsBackground() async throws {
        func lines(_ color: String) -> String {
            """
            <svg xmlns="http://www.w3.org/2000/svg" width="200" height="100"><style>path { stroke: \(color); stroke-width: 10 }
            @media (prefers-color-scheme: dark) { path { stroke: red } }</style><path d="M20 50H180"/></svg>
            """
        }
        for (color, background, line) in [("black", 255, [0, 0, 0]), ("#777", 255, [119, 119, 119]), ("white", 0, [255, 255, 255]),
                                          ("yellow", 0, [255, 255, 0])] {
            let picture = try await picture(of: lines(color))
            XCTAssertEqual(picture.color(0.05, 0.05), [background, background, background, 255], color)
            XCTAssertEqual(picture.color(0.5, 0.5), line + [255], color)
        }
    }

    func testLuminancesAreLinear() throws {
        var bytes: [UInt8] = [119, 119, 119, 255, 255, 0, 0, 255]
        let image = try bytes.withUnsafeMutableBytes { memory in
            try XCTUnwrap(CGContext(data: memory.baseAddress, width: 2, height: 1, bitsPerComponent: 8, bytesPerRow: 8,
                                    space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
        }
        let range = try Drawing.luminances(of: image)
        XCTAssertEqual(range.lowerBound, 47.0 / 255, "A mid gray's luminance is 0.18, not its component.")
        XCTAssertEqual(range.upperBound, 54.0 / 255)
    }

    /// The file names all it can on a listener of the test's own: none of it
    /// is asked for, and nothing of the file runs.
    func testAnUntrustedDrawingReachesNothing() async throws {
        let listener = try AppTestListener()
        let web = "http://127.0.0.1:\(listener.port)/"
        let picture = try await picture(of: """
            <?xml-stylesheet type="text/css" href="\(web)a.css"?>
            <svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="100" height="60"
                 onload="document.documentElement.innerHTML = ''">
            <style>@import url("\(web)b.css"); @font-face { font-family: F; src: url("\(web)f.woff") } text { font-family: F }
            .styled { fill: url("\(web)c.svg#p"); mask: url("\(web)d.svg#m"); filter: url("\(web)e.svg#f") }</style>
            <rect width="100" height="60" fill="green"/><text y="50" fill="green">text</text><rect class="styled" width="1" height="1"/>
            <image href="\(web)g.png" width="100" height="50"/><image xlink:href="\(web)h.svg" width="100" height="50"/>
            <use href="\(web)i.svg#r"/>
            <script>document.documentElement.innerHTML = '<rect width="100" height="60" fill="red"/>'; new Image().src = '\(web)j.png'</script>
            <script href="\(web)k.js"/>
            <foreignObject width="1" height="1"><div xmlns="http://www.w3.org/1999/xhtml"><link rel="stylesheet" href="\(web)l.css"/>
            <link rel="preconnect" href="\(web)"/><meta http-equiv="refresh" content="0;url=\(web)n"/><img src="\(web)o.png"/>
            <iframe src="\(web)p"/><object data="\(web)q"/><video src="\(web)r.mp4" poster="\(web)s.png"/></div></foreignObject>
            </svg>
            """)
        // Below the linked images: the engine marks the place of an image it did not load, where WebKit draws nothing.
        for x in [0.1, 0.5, 0.9] { XCTAssertEqual(picture.color(x, 0.92), [0, 128, 0, 255], "\(x)") }
        try await Task.sleep(for: .milliseconds(300))
        let own = listener.connect()
        var reached: [UInt16] = []
        let deadline = ContinuousClock.now + .seconds(5)
        while !reached.contains(own), ContinuousClock.now < deadline {
            reached += listener.connections()
            if !reached.contains(own) { try await Task.sleep(for: .milliseconds(10)) }
        }
        XCTAssertTrue(reached.contains(own), "The listener must count what reaches it.")
        XCTAssertEqual(reached.filter { $0 != own }, [], "The drawing must reach nothing.")
    }
}

/// The pixels of a picture, by parts of its width and height from the top left.
struct Pixels {
    let width: Int
    let height: Int
    private let bytes: [UInt8]

    init(_ image: CGImage) throws {
        (width, height) = (image.width, image.height)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        try bytes.withUnsafeMutableBytes { memory in
            try XCTUnwrap(CGContext(data: memory.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                    bytesPerRow: image.width * 4, space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                .draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        self.bytes = bytes
    }

    func color(_ x: Double, _ y: Double) -> [Int] {
        let start = (Int(y * Double(height)) * width + Int(x * Double(width))) * 4
        return bytes[start..<start + 4].map(Int.init)
    }
}

/// A port on the loopback address, of the test's own, that tells which
/// connections reached it: a thread accepts each and closes it at once.
final class AppTestListener: @unchecked Sendable {
    let port: UInt16
    private let socket: SOCKET
    private let lock = NSLock()
    private var reached: [UInt16] = []

    init() throws {
        var data = WSADATA()
        WSAStartup(0x0202, &data)
        socket = WinSDK.socket(WinSDK.AF_INET, WinSDK.SOCK_STREAM, 0)
        var address = WinSDK.sockaddr_in()
        address.sin_family = ADDRESS_FAMILY(WinSDK.AF_INET)
        address.sin_addr.S_un.S_addr = UInt32(0x7F00_0001).bigEndian
        var length = Int32(MemoryLayout<WinSDK.sockaddr_in>.size)
        let socket = socket
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: WinSDK.sockaddr.self, capacity: 1) {
                WinSDK.bind(socket, $0, length) == 0 && WinSDK.listen(socket, 64) == 0 && WinSDK.getsockname(socket, $0, &length) == 0
            }
        }
        try XCTSkipUnless(bound, "no port to listen on")
        port = UInt16(bigEndian: address.sin_port)
        Thread.detachNewThread { [self] in
            while true {
                var address = WinSDK.sockaddr_in()
                var length = Int32(MemoryLayout<WinSDK.sockaddr_in>.size)
                let connection = withUnsafeMutablePointer(to: &address) {
                    $0.withMemoryRebound(to: WinSDK.sockaddr.self, capacity: 1) { WinSDK.accept(socket, $0, &length) }
                }
                guard connection != INVALID_SOCKET else { return }
                closesocket(connection)
                lock.lock()
                reached.append(UInt16(bigEndian: address.sin_port))
                lock.unlock()
            }
        }
    }

    deinit {
        closesocket(socket)
    }

    func connections() -> [UInt16] {
        lock.lock()
        defer { lock.unlock() }
        let ports = reached
        reached = []
        return ports
    }

    /// Connects to it, and returns the port the connection came from.
    func connect() -> UInt16 {
        var address = WinSDK.sockaddr_in()
        address.sin_family = ADDRESS_FAMILY(WinSDK.AF_INET)
        address.sin_addr.S_un.S_addr = UInt32(0x7F00_0001).bigEndian
        address.sin_port = port.bigEndian
        let client = WinSDK.socket(WinSDK.AF_INET, WinSDK.SOCK_STREAM, 0)
        _ = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: WinSDK.sockaddr.self, capacity: 1) { WinSDK.connect(client, $0, Int32(MemoryLayout<WinSDK.sockaddr_in>.size)) }
        }
        var own = WinSDK.sockaddr_in()
        var length = Int32(MemoryLayout<WinSDK.sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &own) { $0.withMemoryRebound(to: WinSDK.sockaddr.self, capacity: 1) { WinSDK.getsockname(client, $0, &length) } }
        closesocket(client)
        return UInt16(bigEndian: own.sin_port)
    }
}
