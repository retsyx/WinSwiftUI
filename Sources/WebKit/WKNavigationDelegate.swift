import ShimSupport

/// One load of a page, from the request to its end. The web view hands the
/// same object to each of the delegate's methods about it.
@preconcurrency @MainActor open class WKNavigation: NSObject {
    override init() { super.init() }
}

/// A frame of a page.
@preconcurrency @MainActor open class WKFrameInfo: NSObject {
    /// Whether the frame is the page itself, and not a frame in it.
    public let isMainFrame: Bool
    public let request: URLRequest
    public private(set) weak var webView: WKWebView?

    init(_isMainFrame: Bool, request: URLRequest, webView: WKWebView) {
        isMainFrame = _isMainFrame
        self.request = request
        self.webView = webView
        super.init()
    }
}

/// A navigation the delegate is asked to allow or cancel.
@preconcurrency @MainActor open class WKNavigationAction: NSObject {
    /// What is about to be requested.
    public let request: URLRequest
    /// The frame that is to show the result.
    public let targetFrame: WKFrameInfo?

    init(_request: URLRequest, targetFrame: WKFrameInfo) {
        request = _request
        self.targetFrame = targetFrame
        super.init()
    }
}

public enum WKNavigationActionPolicy: Int, Sendable {
    case cancel = 0
    case allow = 1
    /// Not offered: the web view downloads nothing.
    case download = 2
}

/// Decides what a web view may load, and hears how its loads end. Every
/// method is optional.
@preconcurrency @MainActor public protocol WKNavigationDelegate: NSObjectProtocol {
    /// Asked before anything of a navigation is requested, of the page or of
    /// a frame in it, and again for each redirect: `decisionHandler` must be
    /// called, now or later. Without the method every navigation is allowed.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void)
    /// The page is loaded.
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!)
    /// The load failed after the new page had replaced the old one.
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error)
    /// The load failed before anything of the new page was shown.
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error)
    /// The process that draws the page and runs its scripts ended.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView)
}

extension WKNavigationDelegate {
    public func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        decisionHandler(.allow)
    }
    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {}
    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {}
    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {}
    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {}
}

/// Answers a web view's requests for the URLs of a scheme of the app's own.
@preconcurrency @MainActor public protocol WKURLSchemeHandler: NSObjectProtocol {
    /// The page asks for the task's URL. The handler answers through the
    /// task, now or later.
    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask)
    /// The answer is no longer wanted: the load was stopped. The task must
    /// not be used again.
    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask)
}

/// One request for a URL of the app's own scheme, and the way to answer it:
/// a response, then its data, then the end. The page gets the answer when
/// it is finished.
@preconcurrency @MainActor public protocol WKURLSchemeTask: NSObjectProtocol {
    var request: URLRequest { get }
    func didReceive(_ response: URLResponse)
    func didReceive(_ data: Data)
    func didFinish()
    func didFailWithError(_ error: any Error)
}
