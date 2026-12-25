// Apple events.
//
// Windows has none. What Mac code sends itself is a request for what its
// application does on the user's behalf, and that exists here: AppKit
// answers the events it knows (Runtime/AppleEvents.swift). An event for
// another program, or one AppKit does not know, stops with its name.

import Foundation
import ShimSupport

/// Four characters that name an event's class or identifier.
public typealias AEEventClass = UInt32
public typealias AEEventID = UInt32
/// Pairs a reply with its event.
public typealias AEReturnID = Int16
/// Groups the events of one transaction.
public typealias AETransactionID = Int32

/// The class of the events every application knows ('aevt').
public var kCoreEventClass: Int { 0x6165_7674 }
/// The application was started ('oapp').
public var kAEOpenApplication: Int { 0x6F61_7070 }
/// The application was started while it runs, or its Dock icon was clicked ('rapp').
public var kAEReopenApplication: Int { 0x7261_7070 }
/// The application is to open documents ('odoc').
public var kAEOpenDocuments: Int { 0x6F64_6F63 }
/// The application is to quit ('quit').
public var kAEQuitApplication: Int { 0x7175_6974 }
/// Has the system choose a return identifier.
public var kAutoGenerateReturnID: Int { -1 }
/// The event is part of no transaction.
public var kAnyTransactionID: Int { 0 }

/// An Apple event, or where one goes.
open class NSAppleEventDescriptor: NSObject, NSCopying {
    /// How an event is sent.
    public struct SendOptions: OptionSet, Sendable {
        public let rawValue: UInt

        public init(rawValue: UInt) {
            self.rawValue = rawValue
        }

        /// The sender wants no reply.
        public static let noReply = SendOptions(rawValue: 0x01)
        /// The reply comes as an event of its own.
        public static let queueReply = SendOptions(rawValue: 0x02)
        /// The sender waits for the reply.
        public static let waitForReply = SendOptions(rawValue: 0x03)
        /// The receiver must not ask the user anything.
        public static let neverInteract = SendOptions(rawValue: 0x10)
        /// The receiver may ask the user.
        public static let canInteract = SendOptions(rawValue: 0x20)
        /// The receiver may always ask the user.
        public static let alwaysInteract = SendOptions(rawValue: 0x30)
        /// The receiver may come forward to ask.
        public static let canSwitchLayer = SendOptions(rawValue: 0x40)
        public static let dontRecord = SendOptions(rawValue: 0x1000)
        public static let dontExecute = SendOptions(rawValue: 0x2000)
        public static let dontAnnotate = SendOptions(rawValue: 0x10000)
        public static let defaultOptions: SendOptions = [.waitForReply, .canInteract]
    }

    private enum Content {
        case null, currentProcess
        case event(AEEventClass, AEEventID, target: NSAppleEventDescriptor?, AEReturnID, AETransactionID)
    }

    private let content: Content

    private init(_ content: Content) {
        self.content = content
    }

    /// An event for a target.
    public init(
        eventClass: AEEventClass, eventID: AEEventID, targetDescriptor: NSAppleEventDescriptor?, returnID: AEReturnID,
        transactionID: AETransactionID
    ) {
        content = .event(eventClass, eventID, target: targetDescriptor, returnID, transactionID)
    }

    /// Nothing: what a reply nobody asked for is.
    open class func null() -> NSAppleEventDescriptor { NSAppleEventDescriptor(.null) }

    /// This program, as an event's target.
    open class func currentProcess() -> NSAppleEventDescriptor { NSAppleEventDescriptor(.currentProcess) }

    /// The event's class, or 0 for what is no event.
    open var eventClass: AEEventClass {
        if case .event(let value, _, _, _, _) = content { return value }
        return 0
    }

    open var eventID: AEEventID {
        if case .event(_, let value, _, _, _) = content { return value }
        return 0
    }

    open var returnID: AEReturnID {
        if case .event(_, _, _, let value, _) = content { return value }
        return 0
    }

    open var transactionID: AETransactionID {
        if case .event(_, _, _, _, let value) = content { return value }
        return 0
    }

    /// A descriptor never changes, so its copy is itself.
    open func copy(with zone: NSZone? = nil) -> Any { self }

    /// Answers the events this program sends itself; false for one it does
    /// not know. AppKit sets it. Not Apple API.
    nonisolated(unsafe) public static var _currentProcessHandler: ((AEEventClass, AEEventID) -> Bool)?

    /// Sends the event, and returns the reply. One this program sends itself
    /// has been carried out when this returns, whatever the options.
    @discardableResult
    open func sendEvent(options sendOptions: SendOptions = [], timeout timeoutInterval: TimeInterval) throws -> NSAppleEventDescriptor {
        guard case .event(let eventClass, let eventID, let target, _, _) = content else {
            // paramErr
            throw NSError(domain: NSOSStatusErrorDomain, code: -50)
        }
        guard case .currentProcess? = target?.content else { unimplemented("NSAppleEventDescriptor.sendEvent to another program") }
        guard let handler = Self._currentProcessHandler else {
            // errAEEventNotHandled: no application is there to take it.
            throw NSError(domain: NSOSStatusErrorDomain, code: -1708)
        }
        if !handler(eventClass, eventID) {
            fatalError("WinSwiftUI: NSAppleEventDescriptor.sendEvent of \(Self.text(eventClass))/\(Self.text(eventID)) is not implemented yet")
        }
        return .null()
    }

    private static func text(_ code: UInt32) -> String {
        "'" + String(decoding: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: code >> $0) }, as: UTF8.self) + "'"
    }
}
