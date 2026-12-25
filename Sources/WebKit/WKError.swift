/// The domain of WebKit's errors.
public let WKErrorDomain = "WKErrorDomain"

/// An error of WebKit's own.
public struct WKError: CustomNSError, Hashable, Error {
    public enum Code: Int, Sendable {
        case unknown = 1
        case webContentProcessTerminated = 2
        case webViewInvalidated = 3
        case javaScriptExceptionOccurred = 4
        case javaScriptResultTypeIsUnsupported = 5
    }

    public let code: Code
    public let userInfo: [String: Any]

    public init(_ code: Code, userInfo: [String: Any] = [:]) {
        self.code = code
        var userInfo = userInfo
        if userInfo[NSLocalizedDescriptionKey] == nil { userInfo[NSLocalizedDescriptionKey] = WKError._description(code) }
        self.userInfo = userInfo
    }

    public static var errorDomain: String { WKErrorDomain }
    public var errorCode: Int { code.rawValue }
    public var errorUserInfo: [String: Any] { userInfo }
    public var localizedDescription: String { userInfo[NSLocalizedDescriptionKey] as? String ?? WKError._description(code) }

    public static var unknown: Code { .unknown }
    public static var webContentProcessTerminated: Code { .webContentProcessTerminated }
    public static var webViewInvalidated: Code { .webViewInvalidated }
    public static var javaScriptExceptionOccurred: Code { .javaScriptExceptionOccurred }
    public static var javaScriptResultTypeIsUnsupported: Code { .javaScriptResultTypeIsUnsupported }

    public static func == (first: WKError, second: WKError) -> Bool {
        first.code == second.code && first.localizedDescription == second.localizedDescription
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(code)
    }

    private static func _description(_ code: Code) -> String {
        switch code {
        case .unknown: return "An unknown error occurred"
        case .webContentProcessTerminated: return "The Web Content process was terminated"
        case .webViewInvalidated: return "The WKWebView was invalidated"
        case .javaScriptExceptionOccurred: return "A JavaScript exception occurred"
        case .javaScriptResultTypeIsUnsupported: return "JavaScript execution returned a result of an unsupported type"
        }
    }
}

/// The key, in a JavaScript exception's user info, of the exception's message.
let _WKJavaScriptExceptionMessageKey = "WKJavaScriptExceptionMessage"
