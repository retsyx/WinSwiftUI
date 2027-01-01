import Foundation

// An `NSError` of the POSIX domain as a `POSIXError`.
//
// On a Mac `error as? POSIXError`, and `catch let error as POSIXError`, take
// an `NSError` with the domain `NSPOSIXErrorDomain`, because Foundation's
// error types are bridged from it. Windows Foundation bridges `CocoaError`
// and not `POSIXError`, so the cast gave nil and the clause was passed over:
// an app that makes such errors from `errno` did not see that the file it was
// about to add had arrived meanwhile. The language does these casts through
// the conformance below, wherever they are written.

extension POSIXError: @retroactive _ObjectiveCBridgeable {
    public func _bridgeToObjectiveC() -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code.rawValue))
    }

    public static func _forceBridgeFromObjectiveC(_ source: NSError, result: inout POSIXError?) {
        guard _conditionallyBridgeFromObjectiveC(source, result: &result) else {
            fatalError("Could not cast an NSError of the domain \(source.domain), code \(source.code), to POSIXError")
        }
    }

    public static func _conditionallyBridgeFromObjectiveC(_ source: NSError, result: inout POSIXError?) -> Bool {
        result = nil
        guard source.domain == NSPOSIXErrorDomain, let number = Int32(exactly: source.code), let code = POSIXErrorCode(rawValue: number)
        else { return false }
        result = POSIXError(code)
        return true
    }

    public static func _unconditionallyBridgeFromObjectiveC(_ source: NSError?) -> POSIXError {
        var result: POSIXError?
        if let source { _forceBridgeFromObjectiveC(source, result: &result) }
        guard let result else { fatalError("Could not cast nil to POSIXError") }
        return result
    }
}
