import WSUAppKit
import Dispatch
import ShimSupport
import WSUPlatform

/// A view that shows a web page.
///
/// The page is the engine's (`WebEngine`), made with the view and ended with
/// it. The view is its size, its colour scheme and its delegate; it shows
/// the page only in the pictures `takeSnapshot` gives, since a web view in a
/// window is not offered yet.
@preconcurrency @MainActor open class WKWebView: NSView {
    private let _configuration: WKWebViewConfiguration
    var _page: (any PlatformWebPage)?
    /// What the page reports to; it passes everything on to the view.
    private let _client = _WKPageClient()
    /// The scale the page was last given: the main screen's.
    private var _pageScale: CGFloat = 1
    /// The loads the app began, by the page's token for each.
    private var _navigations: [UInt64: WKNavigation] = [:]
    /// How many navigations of the page itself were allowed to start.
    private var _documents = 0
    /// The scheme tasks whose answer is still awaited.
    private var _tasks: [_WKSchemeTask] = []

    open weak var navigationDelegate: (any WKNavigationDelegate)?

    // MARK: Creating a web view

    public init(frame: CGRect, configuration: WKWebViewConfiguration) {
        _configuration = configuration.copy() as! WKWebViewConfiguration
        super.init(frame: frame)
        guard !_configuration.websiteDataStore.isPersistent else {
            unimplemented("a WKWebView whose WKWebsiteDataStore is the persistent one")
        }
        _pageScale = WKWebView._screenScale
        let options = WebPageOptions(size: bounds.size, scale: Double(_pageScale), schemes: _configuration._schemeHandlers.keys.sorted(),
                                     allowsPageScripts: _configuration.defaultWebpagePreferences.allowsContentJavaScript,
                                     theme: _theme)
        _client.view = self
        _page = WebEngine.current?.makePage(options, delegate: _client)
    }

    public convenience override init(frame frameRect: NSRect) {
        self.init(frame: frameRect, configuration: WKWebViewConfiguration())
    }

    public required init?(coder: NSCoder) { unimplemented() }

    /// Letting go of the web view ends its page and the processes that draw
    /// it. The handlers of tasks still awaited are told that nobody wants
    /// their answers.
    isolated deinit {
        _page?.close()
        _stopTasks { _ in true }
    }

    /// A copy of the settings the web view was made with.
    open var configuration: WKWebViewConfiguration { _configuration.copy() as! WKWebViewConfiguration }

    // MARK: The view

    /// A view in no window has the main screen's pixels to a point.
    private static var _screenScale: CGFloat { NSScreen.main?.backingScaleFactor ?? 1 }

    private var _theme: PlatformTheme {
        effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
    }

    private func _resizePage() {
        _pageScale = WKWebView._screenScale
        _page?.setSize(bounds.size, scale: Double(_pageScale))
    }

    open override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        _resizePage()
    }

    open override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        _page?.setTheme(_theme)
    }

    open override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { unimplemented("a WKWebView shown in a window") }
    }

    // MARK: Loading

    /// Starts loading what the request names. The navigation delegate is
    /// asked before anything is requested.
    @discardableResult
    open func load(_ request: URLRequest) -> WKNavigation? {
        guard let url = request.url else { return nil }
        let plain = (request.httpMethod ?? "GET").uppercased() == "GET" && request.httpBody == nil && request.httpBodyStream == nil
            && (request.allHTTPHeaderFields ?? [:]).isEmpty
        guard plain else { unimplemented("WKWebView.load(_:) of a request with a method, a body or header fields of its own") }
        let navigation = WKNavigation()
        guard let page = _page else {
            let error = WKError(.unknown, userInfo: [
                NSLocalizedDescriptionKey: "No web engine is available: the program does not link WinSwiftUI's native bridge.",
            ])
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.navigationDelegate?.webView(self, didFailProvisionalNavigation: navigation, withError: error)
                }
            }
            return navigation
        }
        // A file's URL goes to the engine with its names as Windows takes them.
        _navigations[page.load(url.isFileURL ? _wsuFileSystemURL(url).absoluteString : url.absoluteString)] = navigation
        return navigation
    }

    /// Stops the loads under way. Scheme tasks still awaited are stopped.
    open func stopLoading() {
        _page?.stopLoading()
        _stopTasks { _ in true }
    }

    // MARK: Scripts

    /// Calls an asynchronous JavaScript function whose body is
    /// `functionBody` and whose parameters are the keys of `arguments`, in
    /// the given world, and waits for a promise it returns. Arguments and
    /// the result are numbers, strings, dates, arrays, dictionaries and
    /// `NSNull`.
    ///
    /// Only the main frame and worlds other than the page's are offered.
    open func callAsyncJavaScript(_ functionBody: String, arguments: [String: Any] = [:], in frame: WKFrameInfo? = nil,
                                  in contentWorld: WKContentWorld,
                                  completionHandler: (@MainActor @Sendable (Result<Any, any Error>) -> Void)? = nil) {
        if let frame, !frame.isMainFrame { unimplemented("WKWebView.callAsyncJavaScript in a frame other than the main frame") }
        if contentWorld === WKContentWorld.page { unimplemented("WKWebView.callAsyncJavaScript in WKContentWorld.page") }
        guard let page = _page else {
            DispatchQueue.main.async { MainActor.assumeIsolated { completionHandler?(.failure(WKError(.unknown))) } }
            return
        }
        page.callAsyncFunction(functionBody, arguments: arguments, world: contentWorld._engineName) { result in
            switch result {
            // JavaScript's undefined is nil, boxed as the Objective-C method's nil result is.
            case .success(let value): completionHandler?(.success(value as Any))
            case .failure(.exception(let message)):
                completionHandler?(.failure(WKError(.javaScriptExceptionOccurred, userInfo: [_WKJavaScriptExceptionMessageKey: message])))
            case .failure(.unsupportedResult): completionHandler?(.failure(WKError(.javaScriptResultTypeIsUnsupported)))
            case .failure(.processEnded): completionHandler?(.failure(WKError(.webContentProcessTerminated)))
            case .failure(.pageUnavailable(let message)):
                completionHandler?(.failure(WKError(.unknown, userInfo: [NSDebugDescriptionErrorKey: message])))
            }
        }
    }

    // MARK: Snapshots

    /// A picture of the view's bounds as the page shows them now, with the
    /// main screen's pixels to a point. Only the whole view at its own size
    /// is offered: a configuration that names a part or a width traps.
    open func takeSnapshot(with snapshotConfiguration: WKSnapshotConfiguration?,
                           completionHandler: @escaping @MainActor @Sendable (NSImage?, (any Error)?) -> Void) {
        if let snapshotConfiguration, !snapshotConfiguration.rect.isNull || snapshotConfiguration.snapshotWidth != nil {
            unimplemented("WKWebView.takeSnapshot of a part of the view or at another width")
        }
        guard let page = _page else {
            DispatchQueue.main.async { MainActor.assumeIsolated { completionHandler(nil, WKError(.unknown)) } }
            return
        }
        if _pageScale != WKWebView._screenScale { _resizePage() }
        let size = bounds.size
        let pixels = (width: Int((size.width * _pageScale).rounded()), height: Int((size.height * _pageScale).rounded()))
        page.snapshot { png in
            guard let png else { return completionHandler(nil, WKError(.unknown)) }
            // Decoding millions of pixels is not for the main thread.
            DispatchQueue.global(qos: .userInitiated).async {
                let decoded = CGImageSourceCreateWithData(png as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
                // Where the screen's scale is no whole number the engine draws a pixel past the view's edge.
                let image = decoded.flatMap { whole in
                    whole.width > pixels.width || whole.height > pixels.height
                        ? whole.cropping(to: CGRect(x: 0, y: 0, width: min(whole.width, pixels.width), height: min(whole.height, pixels.height)))
                        : whole
                }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let image else { return completionHandler(nil, WKError(.unknown)) }
                        completionHandler(NSImage(cgImage: image, size: size), nil)
                    }
                }
            }
        }
    }

    // MARK: Scheme tasks

    /// Stops the awaited tasks that `isStopped` picks: each handler is told,
    /// and the task takes no answer after that.
    private func _stopTasks(where isStopped: (_WKSchemeTask) -> Bool) {
        let stopped = _tasks.filter(isStopped)
        _tasks.removeAll { task in stopped.contains { $0 === task } }
        for task in stopped {
            task._stop()
            task._handler.webView(self, stop: task)
        }
    }

    // MARK: What the page reports

    fileprivate func _decidePolicy(for navigation: WebNavigation, decide: @escaping @MainActor (Bool) -> Void) {
        let allow: @MainActor (Bool) -> Void = { [weak self] allowed in
            if navigation.isSameDocument {
                // The page moves within its document: no new one comes, and WebKit tells the delegate of no end.
                self?._navigations[navigation.token] = nil
            } else if allowed, navigation.isMainFrame, !navigation.isRedirect {
                self?._documents += 1
            }
            decide(allowed)
        }
        guard let delegate = navigationDelegate else { return allow(true) }
        // A URL the delegate cannot be shown is not loaded.
        guard let url = URL(string: navigation.url) else { return allow(false) }
        let request = URLRequest(url: url)
        let frame = WKFrameInfo(_isMainFrame: navigation.isMainFrame, request: request, webView: self)
        let decision = _WKDecision(allow)
        delegate.webView(self, decidePolicyFor: WKNavigationAction(_request: request, targetFrame: frame)) { policy in
            decision.answer(policy)
        }
    }

    fileprivate func _didFinish(_ token: UInt64, failure: WebNavigationFailure?) {
        let navigation = _navigations.removeValue(forKey: token) ?? WKNavigation()
        guard let failure else {
            // What the pages before this one still awaited is not wanted now.
            let document = _documents
            _stopTasks { $0._document < document }
            navigationDelegate?.webView(self, didFinish: navigation)
            return
        }
        let error = WKWebView._error(failure)
        if failure.isCommitted {
            navigationDelegate?.webView(self, didFail: navigation, withError: error)
        } else {
            navigationDelegate?.webView(self, didFailProvisionalNavigation: navigation, withError: error)
        }
    }

    fileprivate func _didRequest(_ request: WebResourceRequest, respond: @escaping @MainActor (WebResourceResponse?) -> Void) {
        guard let url = URL(string: request.url), let scheme = url.scheme?.lowercased(),
              let handler = _configuration._schemeHandlers[scheme] else { return respond(nil) }
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = request.method
        for header in request.headers { urlRequest.setValue(header.value, forHTTPHeaderField: header.name) }
        if !request.body.isEmpty { urlRequest.httpBody = request.body }
        let task = _WKSchemeTask(urlRequest, handler: handler, document: _documents) { [weak self] task, response in
            self?._tasks.removeAll { $0 === task }
            respond(response)
        }
        _tasks.append(task)
        handler.webView(self, start: task)
    }

    fileprivate func _processDidEnd() {
        // Nobody is left to take what the handlers still owed.
        _stopTasks { _ in true }
        navigationDelegate?.webViewWebContentProcessDidTerminate(self)
    }

    private static func _error(_ failure: WebNavigationFailure) -> any Error {
        let code: URLError.Code
        switch failure.reason {
        case .engineUnavailable: return WKError(.unknown, userInfo: [NSLocalizedDescriptionKey: failure.message])
        case .scriptsNotStopped:
            return WKError(.unknown, userInfo: [
                NSLocalizedDescriptionKey: "The page was not loaded: its scripts are not allowed, and on Windows only the scripts of pages "
                    + "of the app's own URL schemes can be stopped.",
            ])
        case .unknown: code = .unknown
        case .certificate: code = .serverCertificateUntrusted
        case .unreachable, .cannotConnect: code = .cannotConnectToHost
        case .timeout: code = .timedOut
        case .invalidResponse: code = .badServerResponse
        case .connectionLost: code = .networkConnectionLost
        case .hostNotFound: code = .cannotFindHost
        case .canceled: code = .cancelled
        case .redirectFailed: code = .httpTooManyRedirects
        case .authenticationRequired: code = .userAuthenticationRequired
        }
        return URLError(code)
    }
}

/// The page's delegate: the web view, which it does not keep alive.
@MainActor
private final class _WKPageClient: PlatformWebPageDelegate {
    weak var view: WKWebView?

    func webPage(_ page: any PlatformWebPage, decidePolicyFor navigation: WebNavigation, decide: @escaping @MainActor (Bool) -> Void) {
        guard let view else { return decide(false) }
        view._decidePolicy(for: navigation, decide: decide)
    }

    func webPage(_ page: any PlatformWebPage, didFinish token: UInt64, failure: WebNavigationFailure?) {
        view?._didFinish(token, failure: failure)
    }

    func webPage(_ page: any PlatformWebPage, didRequest request: WebResourceRequest,
                 respond: @escaping @MainActor (WebResourceResponse?) -> Void) {
        guard let view else { return respond(nil) }
        view._didRequest(request, respond: respond)
    }

    func webPageProcessDidEnd(_ page: any PlatformWebPage) {
        view?._processDidEnd()
    }
}

/// The delegate's answer to one navigation, taken once. A handler that is
/// let go without an answer cancels the navigation, which waits for one.
@MainActor
private final class _WKDecision {
    private var decide: (@MainActor (Bool) -> Void)?

    init(_ decide: @escaping @MainActor (Bool) -> Void) {
        self.decide = decide
    }

    func answer(_ policy: WKNavigationActionPolicy) {
        guard let decide else { return }
        self.decide = nil
        switch policy {
        case .allow: decide(true)
        case .cancel: decide(false)
        case .download: unimplemented("WKNavigationActionPolicy.download")
        }
    }

    deinit {
        guard let decide else { return }
        DispatchQueue.main.async { MainActor.assumeIsolated { decide(false) } }
    }
}

/// A request for a URL of the app's own scheme, answered through
/// `WKURLSchemeTask`. Using a task out of order, or after it has finished or
/// was stopped, is a mistake of the app's that stops it, as WebKit's
/// exception does.
@MainActor
final class _WKSchemeTask: NSObject, WKURLSchemeTask {
    let request: URLRequest
    let _handler: any WKURLSchemeHandler
    /// The page the request is of: the count of navigations when it came.
    let _document: Int
    private var respond: (@MainActor (_WKSchemeTask, WebResourceResponse?) -> Void)?
    private var response: URLResponse?
    private var body = Data()
    private var stopped = false

    init(_ request: URLRequest, handler: any WKURLSchemeHandler, document: Int,
         respond: @escaping @MainActor (_WKSchemeTask, WebResourceResponse?) -> Void) {
        self.request = request
        _handler = handler
        _document = document
        self.respond = respond
        super.init()
    }

    private func check(_ member: String) {
        precondition(!stopped, "WKURLSchemeTask.\(member): the task was stopped")
        precondition(respond != nil, "WKURLSchemeTask.\(member): the task has already finished")
    }

    func didReceive(_ response: URLResponse) {
        check("didReceive(_:)")
        precondition(body.isEmpty, "WKURLSchemeTask.didReceive(_:): the response comes before the data")
        self.response = response
    }

    func didReceive(_ data: Data) {
        check("didReceive(_:)")
        precondition(response != nil, "WKURLSchemeTask.didReceive(_:): data was given before a response")
        body.append(data)
    }

    func didFinish() {
        check("didFinish()")
        guard let response else { preconditionFailure("WKURLSchemeTask.didFinish(): the task finished without a response") }
        var status = 200
        var headers: [(name: String, value: String)] = []
        if let http = response as? HTTPURLResponse {
            status = http.statusCode
            for (name, value) in http.allHeaderFields { headers.append(("\(name)", "\(value)")) }
            headers.sort { $0.name < $1.name }
        } else if let type = response.mimeType {
            headers.append(("Content-Type", response.textEncodingName.map { "\(type); charset=\($0)" } ?? type))
        }
        finish(WebResourceResponse(status: status, headers: headers, body: body))
    }

    func didFailWithError(_ error: any Error) {
        check("didFailWithError(_:)")
        finish(nil)
    }

    private func finish(_ response: WebResourceResponse?) {
        let respond = respond
        self.respond = nil
        respond?(self, response)
    }

    /// The load was stopped: the request fails, and the task is not used again.
    func _stop() {
        stopped = true
        respond?(self, nil)
        respond = nil
    }
}
