import CWSUBridge
import Foundation
import WSUPlatform

// Web pages on the bridge's web views: Microsoft Edge WebView2, off screen
// (WSUBridge.h, "Web views").
//
// The bridge gives the view, its navigations, its requests for the app's own
// schemes, a picture of it and the Chrome DevTools protocol; what a page of
// the seam means beyond that is made here, with the protocol:
//
// * A world of scripts is one of the engine's isolated worlds
//   (`Page.createIsolatedWorld`): the page's document with globals of its
//   own, which the page's scripts cannot reach. A world lasts as long as its
//   document, so it is asked for again after every navigation.
// * A function is called with `Runtime.callFunctionOn`, which waits for the
//   promise. Its arguments go in, and its result comes out, as JSON text
//   written by a helper that runs around it in the same call: JSON has no
//   date, no undefined and no number that is not finite, so those are marked
//   (`WebValues`).
// * Where the page's own scripts are not allowed the engine runs no timer
//   for anyone. A world then gets `setTimeout` and `setInterval` of its own,
//   kept on the timeout of an abort signal, which the engine does deliver.
// * The colour scheme pages see is the protocol's emulated media feature.
//
// The bridge calls back on the view's thread; everything here happens on the
// main queue, in the order it came.

/// The bridge's web views as the seam's engine.
@MainActor
public final class BridgeWebEngine: PlatformWebEngine {
    public init() {}

    /// Makes the engine the default: the one `WebEngine.current` makes when
    /// nothing else is installed. Linking the module does it.
    public static func installAsDefault() {
        guard WebEngine.makeDefault == nil else { return }
        WebEngine.makeDefault = { BridgeWebEngine() }
    }

    public func makePage(_ options: WebPageOptions, delegate: any PlatformWebPageDelegate) -> any PlatformWebPage {
        BridgeWebPage(options, delegate: delegate)
    }
}

@MainActor
final class BridgeWebPage: PlatformWebPage {
    private weak var delegate: (any PlatformWebPageDelegate)?
    private let view = WebViewHandle()
    private let allowsPageScripts: Bool
    /// Why the page can do nothing: its engine did not start, or has ended.
    private var unavailable: String?
    private var lastIdentifier: UInt64 = 0
    /// The loads whose navigation has not ended.
    private var loads: Set<UInt64> = []
    private var calls: [UInt64: @MainActor (DevToolsResult) -> Void] = [:]
    private var captures: [UInt64: @MainActor (Data?) -> Void] = [:]
    /// The main frame, and the execution context of each world in its
    /// document; forgotten when the document may have changed.
    private var frame: String?
    private var worlds: [String: Int] = [:]
    private var document = 0

    private enum DevToolsResult {
        case success([String: Any])
        /// The engine's description of what went wrong.
        case failure(String)
        case processEnded
        case unavailable(String)
    }

    init(_ options: WebPageOptions, delegate: any PlatformWebPageDelegate) {
        self.delegate = delegate
        allowsPageScripts = options.allowsPageScripts
        let functions: WSUBridgeFunctions
        do {
            functions = try BridgeLoader.shared().functions
        } catch {
            unavailable = String(describing: error)
            return
        }
        let arena = CallArena()
        let schemes = options.schemes.map { $0.lowercased() }
        let pixels = Self.pixels(options.size, scale: options.scale)
        var native = WSUWebViewOptions(width: pixels.width, height: pixels.height, scale: options.scale,
                                       schemes: UnsafePointer(arena.strings(schemes)), scheme_count: Int32(schemes.count),
                                       page_scripts_enabled: options.allowsPageScripts)
        let relay = WebViewRelay(self)
        var callbacks = WebViewRelay.callbacks
        callbacks.context = Unmanaged.passRetained(relay).toOpaque()
        guard let handle = functions.wsu_web_view_create(&native, &callbacks) else {
            unavailable = "WinSwiftUI: a web view could not be made: " + bridgeLastError()
            // The bridge never calls `closed` for a view it did not make.
            Unmanaged<WebViewRelay>.fromOpaque(callbacks.context).release()
            return
        }
        view.set(handle, functions)
        setTheme(options.theme)
    }

    deinit {
        view.close()
    }

    private static func pixels(_ size: CGSize, scale: Double) -> (width: Int32, height: Int32) {
        (Int32(clamping: Int((size.width * scale).rounded())), Int32(clamping: Int((size.height * scale).rounded())))
    }

    private func nextIdentifier() -> UInt64 {
        lastIdentifier += 1
        return lastIdentifier
    }

    // MARK: PlatformWebPage

    func setSize(_ size: CGSize, scale: Double) {
        guard let (handle, functions) = view.get(), scale > 0 else { return }
        let pixels = Self.pixels(size, scale: scale)
        functions.wsu_web_view_set_size(handle, pixels.width, pixels.height, scale)
    }

    /// The colour scheme the page's media queries see, through the
    /// protocol: the engine's own setting for it was measured to change
    /// nothing in a view like these.
    func setTheme(_ theme: PlatformTheme) {
        var features: [[String: String]] = []
        if theme != .system { features = [["name": "prefers-color-scheme", "value": theme == .dark ? "dark" : "light"]] }
        devtools("Emulation.setEmulatedMedia", ["features": features]) { _ in }
    }

    func load(_ url: String) -> UInt64 {
        let token = nextIdentifier()
        guard unavailable == nil, let (handle, functions) = view.get() else {
            let message = unavailable ?? "The page is closed."
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.delegate?.webPage(self, didFinish: token, failure: WebNavigationFailure(reason: .engineUnavailable, message: message))
                }
            }
            return token
        }
        loads.insert(token)
        functions.wsu_web_view_navigate(handle, url, token)
        return token
    }

    func stopLoading() {
        guard let (handle, functions) = view.get() else { return }
        functions.wsu_web_view_stop(handle)
    }

    var processIdentifier: UInt32 {
        guard let (handle, functions) = view.get() else { return 0 }
        return functions.wsu_web_view_browser_process(handle)
    }

    nonisolated func close() {
        view.close()
    }

    func snapshot(completion: @escaping @MainActor (Data?) -> Void) {
        guard unavailable == nil, let (handle, functions) = view.get() else {
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(nil) } }
            return
        }
        let identifier = nextIdentifier()
        captures[identifier] = completion
        functions.wsu_web_view_capture(handle, identifier)
    }

    func callAsyncFunction(_ body: String, arguments: [String: Any], world: String,
                           completion: @escaping @MainActor (Result<Any?, WebScriptFailure>) -> Void) {
        let names = arguments.keys.sorted()
        guard let encoded = WebValues.encode(names.map { arguments[$0]! }) else {
            let message = "Function argument values must be numbers, strings, dates, arrays, dictionaries with string keys or NSNull."
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(.failure(.exception(message: message))) } }
            return
        }
        // The helper is an expression of its own and the function is handed to it, so that nothing of the helper
        // is in the scope of the function's body. A body may end in a comment: the line break ends it.
        let function = "function(){return(" + WebValues.helper + ")(async function(" + names.joined(separator: ",") + "){"
            + body + "\n},arguments[0])}"
        call(function, encoded, world: world, mayRetry: true, completion: completion)
    }

    private func call(_ function: String, _ encoded: String, world: String, mayRetry: Bool,
                      completion: @escaping @MainActor (Result<Any?, WebScriptFailure>) -> Void) {
        context(of: world) { [weak self] context in
            guard let self else { return completion(.failure(.pageUnavailable(message: "The page is closed."))) }
            let identifier: Int
            switch context {
            case .success(let found): identifier = found
            case .failure(let failure): return completion(.failure(failure))
            }
            let parameters: [String: Any] = [
                "functionDeclaration": function, "executionContextId": identifier, "arguments": [["value": encoded]],
                "awaitPromise": true, "returnByValue": true,
            ]
            self.devtools("Runtime.callFunctionOn", parameters) { [weak self] result in
                switch result {
                case .success(let answer):
                    completion(Self.result(of: answer))
                case .failure(let message):
                    // The document went between the world being found and the call: the function never began.
                    if mayRetry, message.contains("Cannot find context"), let self {
                        self.forgetDocument()
                        self.call(function, encoded, world: world, mayRetry: false, completion: completion)
                    } else {
                        completion(.failure(.pageUnavailable(message: message)))
                    }
                case .processEnded: completion(.failure(.processEnded))
                case .unavailable(let message): completion(.failure(.pageUnavailable(message: message)))
                }
            }
        }
    }

    /// What `Runtime.callFunctionOn` answered, as the function's result.
    private static func result(of answer: [String: Any]) -> Result<Any?, WebScriptFailure> {
        if let details = answer["exceptionDetails"] as? [String: Any] {
            // The function did not compile: the helper catches what it throws once it runs.
            let description = (details["exception"] as? [String: Any])?["description"] as? String
            let message = description ?? (details["text"] as? String) ?? "A JavaScript exception occurred"
            return .failure(.exception(message: message.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? message))
        }
        guard let text = (answer["result"] as? [String: Any])?["value"] as? String, let envelope = WebValues.object(text) else {
            return .failure(.pageUnavailable(message: "The engine gave no result."))
        }
        if let message = envelope["exception"] as? String { return .failure(.exception(message: message)) }
        guard let value = envelope["value"] else { return .failure(.unsupportedResult) }
        return .success(WebValues.decode(value, isResult: true))
    }

    // MARK: Worlds

    private func forgetDocument() {
        document += 1
        frame = nil
        worlds = [:]
    }

    /// The execution context of a world in the page's document, made if the
    /// document has none yet.
    private func context(of world: String, _ completion: @escaping @MainActor (Result<Int, WebScriptFailure>) -> Void) {
        if let known = worlds[world] { return completion(.success(known)) }
        func failure(_ result: DevToolsResult) -> WebScriptFailure {
            switch result {
            case .processEnded: return .processEnded
            case .failure(let message), .unavailable(let message): return .pageUnavailable(message: message)
            case .success: return .pageUnavailable(message: "The engine gave no world of scripts.")
            }
        }
        let document = document
        func make(in frame: String) {
            devtools("Page.createIsolatedWorld", ["frameId": frame, "worldName": "WinSwiftUI: " + world]) { [weak self] result in
                guard let self, case .success(let answer) = result, let context = answer["executionContextId"] as? Int else {
                    return completion(.failure(failure(result)))
                }
                let found = {
                    if self.document == document { self.worlds[world] = context }
                    completion(.success(context))
                }
                guard !self.allowsPageScripts else { return found() }
                self.devtools("Runtime.evaluate", ["expression": WebValues.timers, "contextId": context]) { _ in found() }
            }
        }
        if let frame { return make(in: frame) }
        devtools("Page.getFrameTree", [:]) { [weak self] result in
            guard let self, case .success(let answer) = result,
                  let frame = ((answer["frameTree"] as? [String: Any])?["frame"] as? [String: Any])?["id"] as? String else {
                return completion(.failure(failure(result)))
            }
            if self.document == document { self.frame = frame }
            make(in: frame)
        }
    }

    private func devtools(_ method: String, _ parameters: [String: Any], completion: @escaping @MainActor (DevToolsResult) -> Void) {
        guard unavailable == nil, let (handle, functions) = view.get(),
              let json = try? JSONSerialization.data(withJSONObject: parameters) else {
            let message = unavailable ?? "The page is closed."
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(.unavailable(message)) } }
            return
        }
        let identifier = nextIdentifier()
        calls[identifier] = completion
        functions.wsu_web_view_call_devtools(handle, identifier, method, String(decoding: json, as: UTF8.self))
    }

    // MARK: What the bridge reports

    /// Nothing more will come of what is still awaited.
    private func failPending(_ result: DevToolsResult) {
        let calls = calls, captures = captures
        self.calls = [:]
        self.captures = [:]
        for (_, completion) in calls.sorted(by: { $0.key < $1.key }) { completion(result) }
        for (_, completion) in captures.sorted(by: { $0.key < $1.key }) { completion(nil) }
    }

    fileprivate func ready(status: Int32, message: String) {
        guard status != 0 else { return }
        unavailable = message
        let loads = loads.sorted()
        self.loads = []
        failPending(.unavailable(message))
        for token in loads {
            delegate?.webPage(self, didFinish: token, failure: WebNavigationFailure(reason: .engineUnavailable, message: message))
        }
    }

    fileprivate func navigationStarting(decision: UInt64, _ navigation: WebNavigation) {
        let decide: @MainActor (Bool) -> Void = { [view] allow in
            guard let (handle, functions) = view.get() else { return }
            functions.wsu_web_view_decide(handle, decision, allow)
        }
        guard let delegate else { return decide(true) }
        delegate.webPage(self, decidePolicyFor: navigation, decide: decide)
    }

    fileprivate func navigationFinished(token: UInt64, failure: WebNavigationFailure?) {
        loads.remove(token)
        forgetDocument()
        delegate?.webPage(self, didFinish: token, failure: failure)
    }

    fileprivate func resourceRequested(_ identifier: UInt64, _ request: WebResourceRequest) {
        let respond: @MainActor (WebResourceResponse?) -> Void = { [view] response in
            guard let (handle, functions) = view.get() else { return }
            guard let response else { return functions.wsu_web_view_respond(handle, identifier, 0, "", "", nil, 0) }
            let headers = response.headers.map { "\($0.name): \($0.value)" }.joined(separator: "\n")
            response.body.withUnsafeBytes { bytes in
                functions.wsu_web_view_respond(handle, identifier, Int32(clamping: response.status), Self.reason(response.status), headers,
                                               bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count)
            }
        }
        guard let delegate else { return respond(nil) }
        delegate.webPage(self, didRequest: request, respond: respond)
    }

    private static func reason(_ status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 204: return "No Content"
        case 206: return "Partial Content"
        case 301: return "Moved Permanently"
        case 302: return "Found"
        case 304: return "Not Modified"
        case 400: return "Bad Request"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 500: return "Internal Server Error"
        default: return status < 400 ? "OK" : "Error"
        }
    }

    fileprivate func devtoolsFinished(_ identifier: UInt64, status: Int32, json: String) {
        guard let completion = calls.removeValue(forKey: identifier) else { return }
        if status == 0, let answer = WebValues.object(json) {
            completion(.success(answer))
        } else {
            let message = (WebValues.object(json)?["message"] as? String) ?? json
            completion(.failure(message.isEmpty ? "The engine refused the call (0x\(String(UInt32(bitPattern: status), radix: 16)))." : message))
        }
    }

    fileprivate func captured(_ identifier: UInt64, _ png: Data?) {
        captures.removeValue(forKey: identifier)?(png)
    }

    fileprivate func processEnded(browser: Bool) {
        if browser { unavailable = "The page's browser process has ended." }
        forgetDocument()
        failPending(.processEnded)
        delegate?.webPageProcessDidEnd(self)
    }
}

/// The page's reference to the bridge's view, given up once, on any thread.
private final class WebViewHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var handle: OpaquePointer?
    private var functions: WSUBridgeFunctions?

    func set(_ handle: OpaquePointer, _ functions: WSUBridgeFunctions) {
        lock.lock()
        defer { lock.unlock() }
        self.handle = handle
        self.functions = functions
    }

    func get() -> (OpaquePointer, WSUBridgeFunctions)? {
        lock.lock()
        defer { lock.unlock() }
        guard let handle, let functions else { return nil }
        return (handle, functions)
    }

    /// Releases the view: the bridge ends its processes.
    func close() {
        lock.lock()
        let handle = handle, functions = functions
        self.handle = nil
        lock.unlock()
        if let handle, let functions { functions.wsu_release(UnsafeMutableRawPointer(handle)) }
    }
}

/// The context of a view's callbacks: it takes what the bridge reports on
/// the view's thread to the page on the main queue, and lives until the
/// bridge has called `closed`.
private final class WebViewRelay: @unchecked Sendable {
    weak var page: BridgeWebPage?

    init(_ page: BridgeWebPage) {
        self.page = page
    }

    private static func relay(_ context: UnsafeMutableRawPointer?) -> WebViewRelay? {
        context.map { Unmanaged<WebViewRelay>.fromOpaque($0).takeUnretainedValue() }
    }

    private func deliver(_ report: @escaping @MainActor (BridgeWebPage) -> Void) {
        DispatchQueue.main.async { [weak page] in
            MainActor.assumeIsolated {
                if let page { report(page) }
            }
        }
    }

    static let callbacks = WSUWebViewCallbacks(
        context: nil,
        ready: { context, status, message in
            let message = message.map { String(cString: $0) } ?? ""
            relay(context)?.deliver { $0.ready(status: status, message: message) }
        },
        navigation_starting: { context, decision, navigation in
            guard let navigation = navigation?.pointee else { return }
            let value = WebNavigation(token: navigation.token, url: navigation.url.map { String(cString: $0) } ?? "",
                                      isMainFrame: navigation.main_frame, isRedirect: navigation.redirected)
            relay(context)?.deliver { $0.navigationStarting(decision: decision, value) }
        },
        navigation_finished: { context, end in
            guard let end = end?.pointee else { return }
            let failure = end.succeeded ? nil : WebNavigationFailure(reason: reason(end.error), isCommitted: end.committed)
            relay(context)?.deliver { $0.navigationFinished(token: end.token, failure: failure) }
        },
        resource_requested: { context, identifier, details in
            guard let details = details?.pointee else { return }
            var headers: [(name: String, value: String)] = []
            for index in 0..<Int(details.header_count) {
                guard let name = details.header_names[index], let value = details.header_values[index] else { continue }
                headers.append((String(cString: name), String(cString: value)))
            }
            let body = details.body.map { Data(bytes: $0, count: details.body_length) } ?? Data()
            let request = WebResourceRequest(url: details.url.map { String(cString: $0) } ?? "",
                                             method: details.method.map { String(cString: $0) } ?? "GET", headers: headers, body: body)
            relay(context)?.deliver { $0.resourceRequested(identifier, request) }
        },
        devtools_finished: { context, call, status, json in
            let json = json.map { String(cString: $0) } ?? ""
            relay(context)?.deliver { $0.devtoolsFinished(call, status: status, json: json) }
        },
        captured: { context, capture, png, length in
            let data = png.map { Data(bytes: $0, count: length) }
            relay(context)?.deliver { $0.captured(capture, data) }
        },
        process_ended: { context, process in
            relay(context)?.deliver { $0.processEnded(browser: process == WSUWebProcessBrowser) }
        },
        closed: { context in
            if let context { Unmanaged<WebViewRelay>.fromOpaque(context).release() }
        })

    private static func reason(_ error: WSUWebError) -> WebNavigationFailure.Reason {
        switch error {
        case WSUWebErrorCertificate: return .certificate
        case WSUWebErrorUnreachable: return .unreachable
        case WSUWebErrorTimeout: return .timeout
        case WSUWebErrorInvalidResponse: return .invalidResponse
        case WSUWebErrorConnectionLost: return .connectionLost
        case WSUWebErrorCannotConnect: return .cannotConnect
        case WSUWebErrorHostNotFound: return .hostNotFound
        case WSUWebErrorCanceled: return .canceled
        case WSUWebErrorRedirectFailed: return .redirectFailed
        case WSUWebErrorAuthenticationRequired: return .authenticationRequired
        default: return .unknown
        }
    }
}

/// Foundation values and JavaScript values, as JSON text between them.
///
/// A string, a Boolean, a finite number, null and an array are JSON's own.
/// The rest are objects with one key: `{"o": {...}}` a plain object or a
/// dictionary, `{"n": "NaN"}` a number that is not finite, `{"d": 0}` a date
/// in milliseconds since 1970, `{"u": 1}` undefined.
enum WebValues {
    /// The JSON text of the values, or nil when one is of no kind that crosses.
    static func encode(_ values: [Any]) -> String? {
        var encoded: [Any] = []
        for value in values {
            guard let value = encode(value) else { return nil }
            encoded.append(value)
        }
        guard let data = try? JSONSerialization.data(withJSONObject: encoded) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    private static let booleanClass: AnyClass = type(of: NSNumber(value: true))

    private static func encode(_ value: Any) -> Any? {
        if value is NSNull { return NSNull() }
        if let string = value as? String { return string }
        if let flag = value as? Bool, type(of: value) == Bool.self { return flag }
        if let date = value as? Date { return ["d": date.timeIntervalSince1970 * 1000] }
        func number(_ real: Double) -> Any {
            real.isFinite ? NSNumber(value: real) : ["n": real.isNaN ? "NaN" : real < 0 ? "-Infinity" : "Infinity"]
        }
        // Swift's own numbers, a Mac's CGFloat among them, which are NSNumbers there.
        if let integer = value as? any BinaryInteger {
            return Int64(exactly: integer).map { NSNumber(value: $0) } ?? number(Double(integer))
        }
        if let real = value as? any BinaryFloatingPoint { return number(Double(real)) }
        if let boxed = value as? NSNumber {
            if type(of: boxed) == booleanClass { return boxed.boolValue }
            return boxed.doubleValue.isFinite ? boxed : number(boxed.doubleValue)
        }
        if let array = value as? [Any] {
            var result: [Any] = []
            for element in array {
                guard let element = encode(element) else { return nil }
                result.append(element)
            }
            return result
        }
        if let dictionary = value as? [String: Any] {
            var result: [String: Any] = [:]
            for (key, element) in dictionary {
                guard let element = encode(element) else { return nil }
                result[key] = element
            }
            return ["o": result]
        }
        return nil
    }

    /// The value an encoded one stands for. Undefined is nil as a result,
    /// and `NSNull` inside one.
    static func decode(_ value: Any, isResult: Bool = false) -> Any? {
        if let array = value as? [Any] { return array.map { decode($0) ?? NSNull() } }
        guard let marked = value as? [String: Any] else { return value }
        if marked["u"] != nil { return isResult ? nil : NSNull() }
        if let number = marked["n"] as? String {
            return NSNumber(value: number == "NaN" ? Double.nan : number == "-Infinity" ? -Double.infinity : Double.infinity)
        }
        if let date = marked["d"] { return Date(timeIntervalSince1970: ((date as? NSNumber)?.doubleValue ?? .nan) / 1000) }
        guard let object = marked["o"] as? [String: Any] else { return NSNull() }
        return object.mapValues { decode($0) ?? NSNull() }
    }

    static func object(_ json: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
    }

    /// Calls `body` with the encoded arguments, waits for what it returns,
    /// and answers with JSON text: `{"value": ...}`, `{"exception": "..."}`
    /// for what it threw, or `{"unsupported": true}`.
    static let helper = """
        async function (body, encoded) {
            const unsupported = {};
            const decode = value => {
                if (value === null || typeof value !== "object") return value;
                if (Array.isArray(value)) return value.map(decode);
                if ("n" in value) return Number(value.n);
                if ("d" in value) return new Date(value.d);
                const object = {};
                for (const key of Object.keys(value.o)) object[key] = decode(value.o[key]);
                return object;
            };
            const encode = value => {
                if (value === undefined) return { u: 1 };
                if (value === null || typeof value === "boolean" || typeof value === "string") return value;
                if (typeof value === "number") return Number.isFinite(value) ? value : { n: String(value) };
                if (typeof value === "object") {
                    if (value instanceof Date) return { d: value.getTime() };
                    if (Array.isArray(value)) return Array.from(value, encode);
                    const prototype = Object.getPrototypeOf(value);
                    if (prototype === Object.prototype || prototype === null) {
                        const object = {};
                        for (const key of Object.keys(value)) object[key] = encode(value[key]);
                        return { o: object };
                    }
                }
                throw unsupported;
            };
            let result;
            try {
                result = await body(...decode(JSON.parse(encoded)));
            } catch (error) {
                let message;
                try { message = String(error); } catch { message = "An exception with no description"; }
                return JSON.stringify({ exception: message });
            }
            try {
                return JSON.stringify({ value: encode(result) });
            } catch {
                return JSON.stringify({ unsupported: true });
            }
        }
        """

    /// Timers for a world of a page whose own scripts are not allowed: the
    /// engine then runs no timer's code, but it does tell a listener that an
    /// abort signal has timed out.
    static let timers = """
        (() => {
            let last = 0;
            const live = new Map();
            const start = (code, delay, repeats, parameters) => {
                if (typeof code !== "function") throw new TypeError("A timer's code must be a function.");
                const identifier = ++last, wait = Math.max(repeats ? 4 : 0, Number(delay) || 0);
                const arm = () => {
                    const signal = AbortSignal.timeout(wait);
                    live.set(identifier, signal);
                    signal.addEventListener("abort", () => {
                        if (live.get(identifier) !== signal) return;
                        if (repeats) arm(); else live.delete(identifier);
                        code(...parameters);
                    });
                };
                arm();
                return identifier;
            };
            globalThis.setTimeout = (code, delay, ...parameters) => start(code, delay, false, parameters);
            globalThis.setInterval = (code, delay, ...parameters) => start(code, delay, true, parameters);
            globalThis.clearTimeout = globalThis.clearInterval = identifier => { live.delete(identifier); };
        })()
        """
}
