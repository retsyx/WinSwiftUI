import ShimSupport

/// The settings a web view is made with. The web view keeps a copy.
@preconcurrency @MainActor open class WKWebViewConfiguration: NSObject, NSCopying {
    public override init() { super.init() }

    /// Where the pages' data is kept. The default is the persistent store,
    /// with which no web view can be made yet.
    open var websiteDataStore: WKWebsiteDataStore = .default()
    /// What a navigation's page may do unless the delegate says otherwise.
    open var defaultWebpagePreferences: WKWebpagePreferences! = WKWebpagePreferences()
    open var preferences = WKPreferences()

    var _schemeHandlers: [String: any WKURLSchemeHandler] = [:]

    /// Gives the requests for the URLs of a scheme to the handler. The
    /// scheme must be one WebKit has no handling of its own for, and have no
    /// handler yet. On Windows its URLs take the form scheme://host/path.
    open func setURLSchemeHandler(_ urlSchemeHandler: (any WKURLSchemeHandler)?, forURLScheme urlScheme: String) {
        let scheme = urlScheme.lowercased()
        let valid = scheme.first.map { $0.isASCII && $0.isLetter } == true
            && scheme.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "+-.".contains($0)) }
        precondition(valid, "WKWebViewConfiguration.setURLSchemeHandler: '\(urlScheme)' is not a valid URL scheme")
        precondition(!WKWebViewConfiguration._ownSchemes.contains(scheme),
                     "WKWebViewConfiguration.setURLSchemeHandler: '\(urlScheme)' is a URL scheme WebKit handles itself")
        precondition(_schemeHandlers[scheme] == nil,
                     "WKWebViewConfiguration.setURLSchemeHandler: the URL scheme '\(urlScheme)' already has a handler")
        _schemeHandlers[scheme] = urlSchemeHandler
    }

    open func urlSchemeHandler(forURLScheme urlScheme: String) -> (any WKURLSchemeHandler)? {
        _schemeHandlers[urlScheme.lowercased()]
    }

    /// The schemes whose URLs WebKit loads by itself.
    private static let _ownSchemes: Set<String> = [
        "http", "https", "ws", "wss", "file", "about", "blob", "data", "javascript", "ftp",
    ]

    public nonisolated func copy(with zone: NSZone? = nil) -> Any {
        MainActor.assumeIsolated {
            let copy = WKWebViewConfiguration()
            copy.websiteDataStore = websiteDataStore
            let preferences = WKWebpagePreferences()
            preferences.allowsContentJavaScript = defaultWebpagePreferences.allowsContentJavaScript
            copy.defaultWebpagePreferences = preferences
            copy.preferences = self.preferences
            copy._schemeHandlers = _schemeHandlers
            return copy
        }
    }
}

/// Where a web view's pages keep their data: cookies, caches and storage.
@preconcurrency @MainActor open class WKWebsiteDataStore: NSObject {
    private static let _persistent = WKWebsiteDataStore(_persistent: true)

    /// Whether the store writes to disk for later launches.
    public let isPersistent: Bool

    init(_persistent: Bool) {
        isPersistent = _persistent
        super.init()
    }

    /// The store that lasts between launches. No web view can be made with
    /// it yet.
    open class func `default`() -> WKWebsiteDataStore { _persistent }

    /// A new store that keeps nothing: a web view made with it has its data
    /// in a folder of its own in the temporary folder, which is removed when
    /// the web view goes, and nothing in the user's profile.
    open class func nonPersistent() -> WKWebsiteDataStore { WKWebsiteDataStore(_persistent: false) }
}

/// What a page may do.
@preconcurrency @MainActor open class WKWebpagePreferences: NSObject {
    public override init() { super.init() }

    /// Whether the scripts a page brings may run: its script elements, its
    /// event handler attributes and javascript: URLs. What the app runs in a
    /// world of its own is not the page's.
    ///
    /// On Windows a web view that does not allow them loads only pages of
    /// the app's own URL schemes, whose scripts it can stop; a load of any
    /// other page fails with an error.
    open var allowsContentJavaScript = true
}

/// A web view's settings for its content. None of them is offered.
@preconcurrency @MainActor open class WKPreferences: NSObject {
    public override init() { super.init() }
}

/// A namespace for scripts: a script in one world shares the page's document
/// with the others, and none of its variables and functions.
@preconcurrency @MainActor open class WKContentWorld: NSObject {
    private static let _page = WKContentWorld(_name: nil)
    private static let _defaultClient = WKContentWorld(_name: nil)
    private static var _named: [String: WKContentWorld] = [:]

    /// The world's name; nil for the page's and for the default client's.
    public let name: String?

    init(_name: String?) {
        name = _name
        super.init()
    }

    /// The world of the page's own scripts.
    open class var page: WKContentWorld { _page }
    /// The world of the app's scripts, apart from the page's.
    open class var defaultClient: WKContentWorld { _defaultClient }

    /// The world of the given name, the same object every time.
    open class func world(name: String) -> WKContentWorld {
        if let world = _named[name] { return world }
        let world = WKContentWorld(_name: name)
        _named[name] = world
        return world
    }

    /// What the engine knows the world by.
    var _engineName: String { name.map { "named " + $0 } ?? "client" }
}

/// What part of a web view a snapshot shows, and how large.
@preconcurrency @MainActor open class WKSnapshotConfiguration: NSObject {
    public override init() { super.init() }

    /// The part of the view to show, in its coordinates; the null rectangle
    /// is all of its bounds.
    open var rect: CGRect = .null
    /// The picture's width in points; nil is the width of `rect`.
    open var snapshotWidth: NSNumber?
    /// Whether the picture waits for changes the page has not shown yet. The
    /// engine draws the page for each picture, so it has them either way.
    open var afterScreenUpdates = true
}
