@testable import WSUAppKit
@testable import WSUWebKit
import WinSDK
import WSUBridgePlatform
import WSUPlatform
import XCTest

// What the web view's tests share: the engine of the native bridge, a site
// of the test's own behind a URL scheme, and readers of what a web view shows.
//
// The engine is the real one, Microsoft Edge WebView2, loaded from this
// checkout's build of the bridge. Its views are in no window: nothing comes
// on screen, and each test's browser processes are its own and end with the
// web view. The platform is the headless one, as an app's own tests have it.

enum WebKitTesting {
    /// The repository's root, from this file's place in it.
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// Points the bridge platform at this checkout's bridge and installs a
    /// fresh headless platform. Skips the test where the bridge is not built.
    @MainActor
    @discardableResult
    static func prepare() throws -> HeadlessPlatform {
        let dll = root.appendingPathComponent("Bridge/build/Release/WSUBridge.dll").path
        guard FileManager.default.fileExists(atPath: dll) else {
            throw XCTSkip("the bridge is not built here; run Bridge\\build.ps1")
        }
        setEnvironment(BridgeLibrary.pathVariable, dll)
        NSApplication.shared._resetRuntimeState()
        NSApplication.shared.delegate = nil
        let platform = HeadlessPlatform()
        Platform.install(platform)
        return platform
    }

    static func setEnvironment(_ name: String, _ value: String?) {
        name.withCString(encodedAs: UTF16.self) { name in
            if let value {
                _ = value.withCString(encodedAs: UTF16.self) { SetEnvironmentVariableW(name, $0) }
            } else {
                _ = SetEnvironmentVariableW(name, nil)
            }
        }
    }

    /// Waits on the main actor until `condition` holds, for at most `seconds`.
    @MainActor
    static func wait(_ seconds: Double = 20, until condition: @MainActor () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .milliseconds(Int(seconds * 1000))
        while !condition() {
            if ContinuousClock.now >= deadline { return false }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return true
    }
}

struct TestTimeout: Error, CustomStringConvertible {
    var what: String
    var description: String { "\(what) gave no answer in time" }
}

/// A site behind the scheme "wsu-test", served by the test, and the delegate
/// of the web views that show it.
@MainActor
final class TestSite: NSObject, WKURLSchemeHandler, WKNavigationDelegate {
    static let scheme = "wsu-test"
    static func url(_ path: String) -> URL { URL(string: "\(scheme)://site/\(path)")! }

    struct Resource {
        var type = "text/html"
        var body = Data()
        var status = 200
        var headers: [String: String] = [:]
    }

    /// What the site serves, by path.
    var resources: [String: Resource] = [:]
    /// What each navigation is answered with. The default allows it.
    var policy: (WKNavigationAction) -> WKNavigationActionPolicy = { _ in .allow }
    /// When set, a navigation's answer is the test's to give, at once or later.
    var decides: ((WKNavigationAction, @escaping (WKNavigationActionPolicy) -> Void) -> Void)?
    /// When set, a task is kept and answered by the test with `answer(_:)`.
    var holdsTasks = false
    private(set) var held: [any WKURLSchemeTask] = []
    /// What happened, in order: "policy <url>", "start <url>", "stop <url>",
    /// "finish", "fail <error>", "fail provisional <error>", "terminated".
    private(set) var events: [String] = []
    private(set) var actions: [WKNavigationAction] = []
    private(set) var requests: [URLRequest] = []
    /// How each navigation ended, in order.
    private(set) var outcomes: [(navigation: WKNavigation?, error: (any Error)?)] = []
    var finished: [WKNavigation] { outcomes.filter { $0.error == nil }.compactMap(\.navigation) }
    var failures: [any Error] { outcomes.compactMap(\.error) }
    private(set) var stopped: [any WKURLSchemeTask] = []

    func page(_ path: String, _ html: String) {
        resources[path] = Resource(body: Data(html.utf8))
    }

    func makeWebView(width: Double = 100, height: Double = 100, allowsPageScripts: Bool = true,
                     appearance: NSAppearance.Name? = .aqua) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = allowsPageScripts
        configuration.setURLSchemeHandler(self, forURLScheme: Self.scheme)
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: width, height: height), configuration: configuration)
        if let appearance { webView.appearance = NSAppearance(named: appearance) }
        webView.navigationDelegate = self
        return webView
    }

    /// Loads a page of the site and waits for the load to end.
    @discardableResult
    func load(_ webView: WKWebView, _ path: String, timeout: Double = 30) async throws -> WKNavigation? {
        try await load(webView, url: Self.url(path), timeout: timeout)
    }

    @discardableResult
    func load(_ webView: WKWebView, url: URL, timeout: Double = 30) async throws -> WKNavigation? {
        let before = outcomes.count
        let navigation = webView.load(URLRequest(url: url))
        guard await WebKitTesting.wait(timeout, until: { self.outcomes.count > before }) else {
            throw TestTimeout(what: "Loading \(url)")
        }
        if let error = outcomes[before].error { throw error }
        return navigation
    }

    func answer(_ task: any WKURLSchemeTask) {
        guard let url = task.request.url, let resource = resources[String(url.path.dropFirst())] else {
            return task.didFailWithError(URLError(.unsupportedURL))
        }
        var headers = resource.headers
        headers["Content-Type"] = resource.type
        task.didReceive(HTTPURLResponse(url: url, statusCode: resource.status, httpVersion: nil, headerFields: headers)!)
        task.didReceive(resource.body)
        task.didFinish()
    }

    // MARK: WKURLSchemeHandler

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        events.append("start \(urlSchemeTask.request.url?.absoluteString ?? "")")
        requests.append(urlSchemeTask.request)
        if holdsTasks { held.append(urlSchemeTask) } else { answer(urlSchemeTask) }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        events.append("stop \(urlSchemeTask.request.url?.absoluteString ?? "")")
        stopped.append(urlSchemeTask)
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        events.append("policy \(navigationAction.request.url?.absoluteString ?? "")")
        actions.append(navigationAction)
        if let decides { decides(navigationAction, decisionHandler) } else { decisionHandler(policy(navigationAction)) }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        events.append("finish")
        outcomes.append((navigation, nil))
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        events.append("fail \(error)")
        outcomes.append((navigation, error))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        events.append("fail provisional \(error)")
        outcomes.append((navigation, error))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        events.append("terminated")
    }
}

extension WKWebView {
    /// Calls a function in the app's own world of scripts and waits for its result.
    @MainActor
    func run(_ body: String, _ arguments: [String: Any] = [:], in world: WKContentWorld? = nil,
             timeout: Double = 30) async throws -> Any? {
        var answer: Result<Any, any Error>?
        callAsyncJavaScript(body, arguments: arguments, in: nil, in: world ?? .defaultClient) { answer = $0 }
        guard await WebKitTesting.wait(timeout, until: { answer != nil }), let answer else { throw TestTimeout(what: "The script") }
        let value = try answer.get()
        // Undefined comes as nil in an Any, as the Objective-C method's nil result does.
        if case Optional<Any>.none = value { return nil }
        return value
    }

    /// A snapshot of the whole view.
    @MainActor
    func picture(timeout: Double = 30) async throws -> SnapshotPicture {
        var answer: (NSImage?, (any Error)?)?
        takeSnapshot(with: nil) { image, error in answer = (image, error) }
        guard await WebKitTesting.wait(timeout, until: { answer != nil }), let answer else { throw TestTimeout(what: "The snapshot") }
        if let error = answer.1 { throw error }
        let image = try XCTUnwrap(answer.0)
        return try SnapshotPicture(image)
    }
}

/// The pixels of a snapshot.
struct SnapshotPicture {
    let image: NSImage
    let width: Int
    let height: Int
    private let pixels: [UInt8]

    init(_ image: NSImage) throws {
        self.image = image
        let picture = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        (width, height) = (picture.width, picture.height)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        try pixels.withUnsafeMutableBytes { bytes in
            try XCTUnwrap(CGContext(data: bytes.baseAddress, width: picture.width, height: picture.height, bitsPerComponent: 8,
                                    bytesPerRow: picture.width * 4, space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                .draw(picture, in: CGRect(x: 0, y: 0, width: picture.width, height: picture.height))
        }
        self.pixels = pixels
    }

    /// Red, green, blue and alpha of the pixel at (x, y) from the top left.
    func color(_ x: Int, _ y: Int) -> [Int] {
        let start = (y * width + x) * 4
        return pixels[start..<start + 4].map(Int.init)
    }
}

struct ListenerError: Error {}

/// A port on the loopback address that tells which connections reached it.
/// The test's own: it listens on a port the system picks, and a thread of
/// its own accepts what comes and closes it at once, so that a request made
/// to it fails and nothing waits for an answer. One made with a page
/// answers every request with that page first.
final class LoopbackListener: @unchecked Sendable {
    let port: UInt16
    private let socket: SOCKET
    private let lock = NSLock()
    private var reached: [UInt16] = []

    init(serving page: String? = nil) throws {
        var data = WSADATA()
        guard WSAStartup(0x0202, &data) == 0 else { throw ListenerError() }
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
        guard bound else { throw ListenerError() }
        port = UInt16(bigEndian: address.sin_port)
        Thread.detachNewThread { [self] in
            while true {
                var address = WinSDK.sockaddr_in()
                var length = Int32(MemoryLayout<WinSDK.sockaddr_in>.size)
                let connection = withUnsafeMutablePointer(to: &address) {
                    $0.withMemoryRebound(to: WinSDK.sockaddr.self, capacity: 1) { WinSDK.accept(socket, $0, &length) }
                }
                // The socket was closed: the listener is gone.
                guard connection != INVALID_SOCKET else { return }
                if let page {
                    // The request, to the end of its header, then the page.
                    var buffer = [CChar](repeating: 0, count: 4096)
                    var request = ""
                    while !request.contains("\r\n\r\n") {
                        let count = WinSDK.recv(connection, &buffer, Int32(buffer.count), 0)
                        guard count > 0 else { break }
                        request += String(decoding: buffer[0..<Int(count)].map { UInt8(bitPattern: $0) }, as: UTF8.self)
                    }
                    let body = Array(page.utf8)
                    let answer = Array("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8) + body
                    if request.contains("\r\n\r\n") {
                        answer.withUnsafeBufferPointer { bytes in
                            bytes.baseAddress!.withMemoryRebound(to: CChar.self, capacity: bytes.count) {
                                _ = WinSDK.send(connection, $0, Int32(bytes.count), 0)
                            }
                        }
                        _ = WinSDK.shutdown(connection, SD_SEND)
                    }
                }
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

    var address: String { "http://127.0.0.1:\(port)/" }

    /// The ports of those that reached it since it was last asked.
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

    /// Everything that reached it before a connection of the test's own,
    /// made now: the system queues connections in order, so the test's own
    /// shows that all before it are counted.
    func reachedSoFar() async throws -> [UInt16] {
        try await Task.sleep(for: .milliseconds(300))
        let own = connect()
        var reached: [UInt16] = []
        let deadline = ContinuousClock.now + .seconds(5)
        while !reached.contains(own), ContinuousClock.now < deadline {
            reached += connections()
            if !reached.contains(own) { try await Task.sleep(for: .milliseconds(10)) }
        }
        XCTAssertTrue(reached.contains(own), "The listener must count what reaches it.")
        return reached.filter { $0 != own }
    }
}
