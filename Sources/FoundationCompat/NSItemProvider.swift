import WSUUniformTypeIdentifiers

/// Who may see a representation registered with an item provider.
public enum NSItemProviderRepresentationVisibility: Int, Sendable {
    /// Every process.
    case all = 0
    /// Processes of the same development team.
    case team = 1
    /// Processes of the same app group.
    case group = 2
    /// Only the process that registered it.
    case ownProcess = 3
}

/// How a file representation may be handed over.
public struct NSItemProviderFileOptions: OptionSet, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    /// The file may be opened where it is instead of being copied.
    public static let openInPlace = NSItemProviderFileOptions(rawValue: 1)
}

/// A lazily provided item for drag and drop or pasteboard transfer: a list
/// of representations, each named by a type identifier and loaded on demand.
open class NSItemProvider: NSObject, @unchecked Sendable {
    /// Loads a representation's data and reports it through the completion.
    public typealias DataLoadHandler =
        @Sendable (@escaping @Sendable (Data?, (any Error)?) -> Void) -> Progress?

    /// The domain of the errors an item provider reports.
    public static let errorDomain = "NSItemProviderErrorDomain"

    /// The codes of the errors an item provider reports.
    public enum ErrorCode: Int, Sendable {
        case unknownError = -1
        case itemUnavailableError = -1000
        case unexpectedValueClassError = -1100
        case unavailableCoercionError = -1200
    }

    private struct Representation {
        var typeIdentifier: String
        var visibility: NSItemProviderRepresentationVisibility
        var load: DataLoadHandler
    }

    private let lock = NSLock()
    private var representations: [Representation] = []
    private var _suggestedName: String?

    /// Creates a provider with no representations.
    public override init() {
        super.init()
    }

    /// A name for the item, used as a filename when it is written out.
    open var suggestedName: String? {
        get { lock.withLock { _suggestedName } }
        set { lock.withLock { _suggestedName = newValue } }
    }

    /// Registers a representation whose data `loadHandler` produces when asked.
    /// Representations are offered in the order they are registered.
    open func registerDataRepresentation(
        forTypeIdentifier typeIdentifier: String, visibility: NSItemProviderRepresentationVisibility,
        loadHandler: @escaping @Sendable (@escaping @Sendable (Data?, (any Error)?) -> Void) -> Progress?
    ) {
        lock.withLock {
            representations.append(
                Representation(typeIdentifier: typeIdentifier, visibility: visibility, load: loadHandler))
        }
    }

    /// The type identifiers of the registered representations, in registration order.
    open var registeredTypeIdentifiers: [String] {
        lock.withLock { representations.map(\.typeIdentifier) }
    }

    /// Whether a representation is, or conforms to, the given type.
    open func hasItemConformingToTypeIdentifier(_ typeIdentifier: String) -> Bool {
        representation(conformingTo: typeIdentifier) != nil
    }

    /// Whether a representation is, or conforms to, the given type.
    open func hasRepresentationConforming(
        toTypeIdentifier typeIdentifier: String, fileOptions: NSItemProviderFileOptions = []
    ) -> Bool {
        representation(conformingTo: typeIdentifier) != nil
    }

    /// Loads the data of the first representation that is, or conforms to,
    /// the given type. The completion runs on an arbitrary queue.
    @discardableResult
    open func loadDataRepresentation(
        forTypeIdentifier typeIdentifier: String,
        completionHandler: @escaping @Sendable (Data?, (any Error)?) -> Void
    ) -> Progress {
        let progress = Progress(totalUnitCount: 1)
        guard let representation = representation(conformingTo: typeIdentifier) else {
            let error = NSError(
                domain: NSItemProvider.errorDomain, code: ErrorCode.itemUnavailableError.rawValue,
                userInfo: [NSLocalizedDescriptionKey: "Cannot load representation of type \(typeIdentifier)"])
            DispatchQueue.global().async { completionHandler(nil, error) }
            return progress
        }
        DispatchQueue.global().async {
            let child = representation.load { data, error in
                progress.completedUnitCount = progress.totalUnitCount
                completionHandler(data, error)
            }
            if let child { progress.addChild(child, withPendingUnitCount: 0) }
        }
        return progress
    }

    /// Asks the representation of `typeIdentifier`, or the first that
    /// conforms to it, for its data by calling its load handler at once, on
    /// the calling thread. The completion runs wherever the load handler
    /// calls it: at once, for a handler that has its data at hand.
    ///
    /// Not Apple's API. The SwiftUI shim uses it to start a drag, which must
    /// hand the platform its data before the pointer handler returns, where
    /// `loadDataRepresentation` always answers later, on another queue.
    public func _wsuLoadDataInPlace(
        forTypeIdentifier typeIdentifier: String,
        completionHandler: @escaping @Sendable (Data?, (any Error)?) -> Void
    ) {
        guard let representation = representation(conformingTo: typeIdentifier) else {
            completionHandler(nil, NSError(
                domain: NSItemProvider.errorDomain, code: ErrorCode.itemUnavailableError.rawValue,
                userInfo: [NSLocalizedDescriptionKey: "Cannot load representation of type \(typeIdentifier)"]))
            return
        }
        _ = representation.load(completionHandler)
    }

    private func representation(conformingTo typeIdentifier: String) -> Representation? {
        let all = lock.withLock { representations }
        if let exact = all.first(where: { $0.typeIdentifier.caseInsensitiveCompare(typeIdentifier) == .orderedSame }) {
            return exact
        }
        guard let wanted = UTType(typeIdentifier) else { return nil }
        return all.first { UTType($0.typeIdentifier)?.conforms(to: wanted) == true }
    }
}
