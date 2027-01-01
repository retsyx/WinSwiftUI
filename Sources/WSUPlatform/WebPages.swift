import Foundation
import WSUCoreGraphics

// Web pages: the engine behind the WebKit shim.
//
// An engine is not a part of `PlatformServices`. A page is drawn off screen,
// in processes of the engine's own, and nothing but a browser engine draws
// one: so the same engine serves whichever platform shows the app's windows,
// the headless one too. The module that has an engine sets
// `WebEngine.makeDefault`; the platform over the native bridge does, with
// Microsoft Edge WebView2, when a program links it.

/// The engine in use.
@MainActor
public enum WebEngine {
    private static var installed: (any PlatformWebEngine)?
    /// Makes the engine the first time one is needed. The module that
    /// implements one sets this.
    public static var makeDefault: (@MainActor () -> any PlatformWebEngine)?

    /// The engine, or nil in a program that has none.
    public static var current: (any PlatformWebEngine)? {
        if installed == nil { installed = makeDefault?() }
        return installed
    }

    /// Replaces the engine. For tests.
    public static func install(_ engine: (any PlatformWebEngine)?) {
        installed = engine
    }
}

@MainActor
public protocol PlatformWebEngine: AnyObject {
    /// A new page, which starts at once and asks `delegate` what it may do.
    /// The delegate is not kept alive.
    func makePage(_ options: WebPageOptions, delegate: any PlatformWebPageDelegate) -> any PlatformWebPage
}

public struct WebPageOptions: Sendable {
    /// The page's size in points, and how many pixels make a point.
    public var size: CGSize
    public var scale: Double
    /// URL schemes of the app's own: the delegate answers every request for
    /// a URL of one.
    public var schemes: [String]
    /// False stops the scripts a page brings; functions called with
    /// `callAsyncFunction` run all the same. An engine may then load only
    /// documents of the page's own schemes
    /// (`WebNavigationFailure.Reason.scriptsNotStopped`).
    public var allowsPageScripts: Bool
    /// The colour scheme pages are told the user prefers.
    public var theme: PlatformTheme

    public init(size: CGSize, scale: Double = 1, schemes: [String] = [], allowsPageScripts: Bool = true,
                theme: PlatformTheme = .system) {
        self.size = size
        self.scale = scale
        self.schemes = schemes
        self.allowsPageScripts = allowsPageScripts
        self.theme = theme
    }
}

/// A navigation that is about to request `url`.
public struct WebNavigation: Sendable {
    /// What `PlatformWebPage.load` returned for the load that began it; 0
    /// for a navigation the page began.
    public var token: UInt64
    public var url: String
    /// Of the page itself; false for a frame in it.
    public var isMainFrame: Bool
    /// A server redirected an earlier request of this navigation here.
    public var isRedirect: Bool
    /// A load that stays in the document shown, at another of its parts:
    /// nothing is requested, and no end of it is reported.
    public var isSameDocument: Bool

    public init(token: UInt64, url: String, isMainFrame: Bool, isRedirect: Bool, isSameDocument: Bool = false) {
        self.token = token
        self.url = url
        self.isMainFrame = isMainFrame
        self.isRedirect = isRedirect
        self.isSameDocument = isSameDocument
    }
}

/// Why a navigation failed.
public struct WebNavigationFailure: Error, Sendable {
    public enum Reason: Sendable {
        case unknown, certificate, unreachable, timeout, invalidResponse, connectionLost, cannotConnect, hostNotFound,
             canceled, redirectFailed, authenticationRequired
        /// The page's scripts are not allowed, and the engine cannot stop
        /// the scripts of this document: it is not of the page's own schemes.
        case scriptsNotStopped
        /// There is no engine to load with: none in the program, or its
        /// runtime is not installed. The message says which.
        case engineUnavailable
    }

    public var reason: Reason
    public var message: String
    /// The new page had replaced the old one when it failed.
    public var isCommitted: Bool

    public init(reason: Reason, message: String = "", isCommitted: Bool = false) {
        self.reason = reason
        self.message = message
        self.isCommitted = isCommitted
    }
}

/// A request for a URL of one of the page's own schemes.
public struct WebResourceRequest: Sendable {
    public var url: String
    public var method: String
    public var headers: [(name: String, value: String)]
    public var body: Data

    public init(url: String, method: String, headers: [(name: String, value: String)], body: Data) {
        self.url = url
        self.method = method
        self.headers = headers
        self.body = body
    }
}

public struct WebResourceResponse: Sendable {
    public var status: Int
    public var headers: [(name: String, value: String)]
    public var body: Data

    public init(status: Int, headers: [(name: String, value: String)], body: Data) {
        self.status = status
        self.headers = headers
        self.body = body
    }
}

/// Why a function called in a page gave no result.
public enum WebScriptFailure: Error, Sendable {
    /// The function threw, or returned a promise that was rejected.
    case exception(message: String)
    /// The result is of no kind that crosses: a function, a symbol, an
    /// object that is not a plain one.
    case unsupportedResult
    /// The process that runs the page's scripts ended.
    case processEnded
    /// The page is closed, or its engine never started.
    case pageUnavailable(message: String)
}

/// One web page, off screen. Used on the main actor, except `close`.
@MainActor
public protocol PlatformWebPage: AnyObject {
    func setSize(_ size: CGSize, scale: Double)
    func setTheme(_ theme: PlatformTheme)
    /// Starts loading a URL, and returns the token the delegate hears of the
    /// navigation with. The delegate is asked before anything is requested.
    func load(_ url: String) -> UInt64
    func stopLoading()
    /// Calls an asynchronous JavaScript function whose body is `body` and
    /// whose parameters are the keys of `arguments`, in the page's main
    /// frame, in the world of scripts named `world`: its globals are its
    /// own, and the page's scripts cannot see them. Arguments and the result
    /// are Foundation values: numbers and Booleans (`NSNumber`), strings,
    /// dates, arrays, dictionaries with string keys and `NSNull`; a result
    /// of nil is JavaScript's undefined. A promise is waited for.
    func callAsyncFunction(_ body: String, arguments: [String: Any], world: String,
                           completion: @escaping @MainActor (Result<Any?, WebScriptFailure>) -> Void)
    /// What the page shows now, as a PNG file of its size in pixels, or a
    /// pixel more where the scale is no whole number; nil when it cannot be
    /// read.
    func snapshot(completion: @escaping @MainActor (Data?) -> Void)
    /// The identifier of the page's browser process; 0 while it has none.
    var processIdentifier: UInt32 { get }
    /// Ends the page: its processes are ended at once, whatever they are
    /// doing, and its data is removed. The delegate hears nothing more. Any
    /// thread.
    nonisolated func close()
}

@MainActor
public protocol PlatformWebPageDelegate: AnyObject {
    /// A navigation is about to start, or a redirect of one: nothing is
    /// requested until `decide` is called, with false to cancel it. For a
    /// load that `load` began the page shown can be asked before that (a
    /// script, a snapshot). For a navigation the page began, a frame's or a
    /// redirect the engine answers nothing until the decision: what is
    /// asked of the page waits a quarter of a second for it, then fails.
    func webPage(_ page: any PlatformWebPage, decidePolicyFor navigation: WebNavigation,
                 decide: @escaping @MainActor (Bool) -> Void)
    /// A navigation of the page itself ended. One that was refused is not
    /// reported.
    func webPage(_ page: any PlatformWebPage, didFinish token: UInt64, failure: WebNavigationFailure?)
    /// The page asks for a URL of one of its own schemes, and waits for
    /// `respond`: nil fails the request as a network error would.
    func webPage(_ page: any PlatformWebPage, didRequest request: WebResourceRequest,
                 respond: @escaping @MainActor (WebResourceResponse?) -> Void)
    /// The process that draws the page and runs its scripts ended.
    func webPageProcessDidEnd(_ page: any PlatformWebPage)
}
