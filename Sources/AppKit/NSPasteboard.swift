import ShimSupport
import WSUPlatform
import WSUUniformTypeIdentifiers

/// A place where data is put for copy and paste and for drag and drop.
///
/// A pasteboard holds items, each with its own types. They are kept in the
/// process; the general pasteboard also gives the system clipboard their
/// flat form, and a drag's pasteboard the platform's drag
/// (Runtime/PasteboardStores.swift).
open class NSPasteboard: NSObject {
    /// The kind of data an item on the pasteboard holds, named by a uniform
    /// type identifier.
    public struct PasteboardType: RawRepresentable, Hashable, Sendable {
        public var rawValue: String
        public init(_ rawValue: String) { self.rawValue = rawValue }
        public init(rawValue: String) { self.rawValue = rawValue }

        public static let string = PasteboardType("public.utf8-plain-text")
        public static let pdf = PasteboardType("com.adobe.pdf")
        public static let tiff = PasteboardType("public.tiff")
        public static let png = PasteboardType("public.png")
        public static let rtf = PasteboardType("public.rtf")
        public static let rtfd = PasteboardType("com.apple.flat-rtfd")
        public static let html = PasteboardType("public.html")
        public static let tabularText = PasteboardType("public.utf8-tab-separated-values-text")
        public static let font = PasteboardType("com.apple.cocoa.pasteboard.character-formatting")
        public static let ruler = PasteboardType("com.apple.cocoa.pasteboard.paragraph-formatting")
        public static let color = PasteboardType("com.apple.cocoa.pasteboard.color")
        public static let sound = PasteboardType("com.apple.cocoa.pasteboard.sound")
        public static let multipleTextSelection = PasteboardType("com.apple.cocoa.pasteboard.multiple-text-selection")
        public static let textFinderOptions = PasteboardType("com.apple.cocoa.pasteboard.find-panel-search-options")
        public static let URL = PasteboardType("public.url")
        public static let fileURL = PasteboardType("public.file-url")
        public static let fileContents = PasteboardType("com.apple.cocoa.pasteboard.file-contents")
    }

    /// The name of a pasteboard.
    public struct Name: RawRepresentable, Hashable, Sendable {
        public var rawValue: String
        public init(_ rawValue: String) { self.rawValue = rawValue }
        public init(rawValue: String) { self.rawValue = rawValue }

        public static let general = Name("Apple CFPasteboard general")
        public static let font = Name("Apple CFPasteboard font")
        public static let ruler = Name("Apple CFPasteboard ruler")
        public static let find = Name("Apple CFPasteboard find")
        public static let drag = Name("Apple CFPasteboard drag")
    }

    /// Options for `readObjects(forClasses:options:)`.
    public struct ReadingOptionKey: RawRepresentable, Hashable, Sendable {
        public var rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }

        /// A Boolean: read only file URLs.
        public static let urlReadingFileURLsOnly = ReadingOptionKey(rawValue: "NSPasteboardURLReadingFileURLsOnlyKey")
        /// An array of type identifiers: read only URLs whose contents conform to one.
        public static let urlReadingContentsConformToTypes = ReadingOptionKey(rawValue: "NSPasteboardURLReadingContentsConformToTypesKey")
    }

    public let name: Name

    /// Where the pasteboard's contents are: the platform's clipboard for the
    /// general pasteboard, the drag in progress for a drag's, memory for the
    /// rest. See Runtime/PasteboardStores.swift.
    let _store: any _NSPasteboardStore

    init(_name name: Name, store: any _NSPasteboardStore) {
        self.name = name
        _store = store
        super.init()
    }

    private static let _general = NSPasteboard(_name: .general, store: _NSClipboardStore())

    /// The pasteboard that copy and paste use: the system clipboard.
    open class var general: NSPasteboard { _general }

    /// The pasteboard with a given name, created if it does not exist. The
    /// general pasteboard is the system clipboard; every other name is a
    /// pasteboard of this process, kept in memory.
    public convenience init(name: Name) {
        self.init(_name: name, store: name == .general ? NSPasteboard._general._store : _NSMemoryPasteboardStore.named(name))
    }

    /// A new pasteboard with a name nobody else uses, kept in memory.
    open class func withUniqueName() -> NSPasteboard {
        NSPasteboard(name: Name("WSUPasteboard-" + UUID().uuidString))
    }

    /// A number that goes up whenever the pasteboard's contents change owner.
    open var changeCount: Int { _store.changeCount }

    /// Empties the pasteboard before new contents are written. Returns the new
    /// change count.
    @discardableResult
    open func clearContents() -> Int {
        _store.clear()
        return _store.changeCount
    }

    /// Frees a named pasteboard's contents once nobody holds it.
    open func releaseGlobally() {
        _NSMemoryPasteboardStore.forget(name)
    }

    // MARK: Reading

    /// Every type on the pasteboard, of every item, the first item's first.
    open var types: [PasteboardType]? { _store.types.map { PasteboardType($0) } }

    /// The first of `types` that the pasteboard has.
    open func availableType(from types: [PasteboardType]) -> PasteboardType? {
        let present = Set(_store.types)
        return types.first { present.contains($0.rawValue) }
    }

    /// The pasteboard's items, as they were written: by this process, kept
    /// here while nobody else has written since; by another application, as
    /// the platform's flat list stands for them, one item per file URL (or
    /// one when there are none) with every other type on the first. See
    /// Runtime/PasteboardStores.swift.
    open var pasteboardItems: [NSPasteboardItem]? {
        _store.items.map { NSPasteboardItem(_contents: $0) }
    }

    /// What the platform is given for the pasteboard's items.
    var _platformItems: [DataItem] { _NSFlatPasteboard.flatten(_store.items) }

    /// Reads the pasteboard's items as instances of the given classes, such as
    /// `NSURL`, `NSString` or `NSImage`. Nil on error; empty when nothing matches.
    ///
    /// Each item is read as the first of the classes it can be. URLs come
    /// back as `URL` values and strings as `String` values, which is what a
    /// Swift cast of AppKit's `NSURL` and `NSString` results gives on macOS.
    open func readObjects(forClasses classArray: [AnyClass], options: [ReadingOptionKey: Any]? = nil) -> [Any]? {
        let fileURLsOnly = options?[.urlReadingFileURLsOnly] as? Bool ?? false
        let contentTypes = (options?[.urlReadingContentsConformToTypes] as? [String])?.compactMap { UTType($0) }
        func accepted(_ url: URL) -> Bool {
            guard let contentTypes else { return true }
            guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
            return contentTypes.contains { type.conforms(to: $0) }
        }
        var objects: [Any] = []
        for item in pasteboardItems ?? [] {
            for cls in classArray {
                if cls is NSURL.Type {
                    if let url = item.string(forType: .fileURL).flatMap({ URL(string: $0) }), accepted(url) {
                        objects.append(url)
                        break
                    }
                    if !fileURLsOnly, let url = item.string(forType: .URL).flatMap({ URL(string: $0) }), accepted(url) {
                        objects.append(url)
                        break
                    }
                } else if cls is NSAttributedString.Type {
                    // Rich text, then HTML, then plain text.
                    if let text = item.data(forType: .rtf).flatMap({ NSAttributedString(rtf: $0, documentAttributes: nil) })
                        ?? item.data(forType: .html).flatMap({ NSAttributedString(html: $0, documentAttributes: nil) })
                        ?? item.string(forType: .string).map({ NSAttributedString(string: $0) }) {
                        objects.append(text)
                        break
                    }
                } else if cls is NSString.Type {
                    if let string = item.string(forType: .string) {
                        objects.append(string)
                        break
                    }
                } else if cls is NSImage.Type {
                    let imageTypes: [PasteboardType] = [.png, .tiff, PasteboardType("public.jpeg")]
                    if let image = imageTypes.lazy.compactMap({ item.data(forType: $0) }).compactMap({ NSImage(data: $0) }).first {
                        objects.append(image)
                        break
                    }
                } else if cls is NSPasteboardItem.Type {
                    objects.append(item)
                    break
                } else if cls is NSFilePromiseReceiver.Type {
                    // An item with a file promise would be read as a receiver.
                    let promiseTypes = NSFilePromiseReceiver.readableDraggedTypes.map { PasteboardType($0) }
                    if item.availableType(from: promiseTypes) != nil {
                        unimplemented("NSPasteboard.readObjects(forClasses:options:) reading NSFilePromiseReceiver")
                    }
                }
            }
        }
        return objects
    }

    open func canReadObject(forClasses classArray: [AnyClass], options: [ReadingOptionKey: Any]? = nil) -> Bool {
        !(readObjects(forClasses: classArray, options: options) ?? []).isEmpty
    }

    /// Whether the pasteboard has a type that is, or conforms to, one of `types`.
    open func canReadItem(withDataConformingToTypes types: [String]) -> Bool {
        _store.types.contains { present in
            types.contains { wanted in
                if present == wanted { return true }
                guard let presentType = UTType(present), let wantedType = UTType(wanted) else { return false }
                return presentType.conforms(to: wantedType)
            }
        }
    }

    /// The data of a type from the first item that has the type.
    open func data(forType dataType: PasteboardType) -> Data? { _store.data(forType: dataType.rawValue) }

    open func string(forType dataType: PasteboardType) -> String? {
        data(forType: dataType).flatMap { String(data: $0, encoding: .utf8) }
    }

    /// The data of a type read as a property list, or as a string when it
    /// is not a serialized one.
    open func propertyList(forType dataType: PasteboardType) -> Any? {
        guard let data = data(forType: dataType) else { return nil }
        if let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) { return plist }
        return String(data: data, encoding: .utf8)
    }

    // MARK: Writing

    /// Empties the pasteboard and says which types will be written to it.
    @discardableResult
    open func declareTypes(_ newTypes: [PasteboardType], owner newOwner: Any?) -> Int {
        _store.clear()
        return addTypes(newTypes, owner: newOwner)
    }

    /// Adds types to the first item's. A declared type shows in `types` and
    /// has no data until it is set: owners are not asked to provide data
    /// later.
    @discardableResult
    open func addTypes(_ newTypes: [PasteboardType], owner newOwner: Any?) -> Int {
        _store.declare(newTypes.map(\.rawValue))
        return _store.changeCount
    }

    /// Writes objects after the items on the pasteboard, one item per
    /// object, each with the types the object gives and their data. An
    /// object that gives no data adds no item. True when an item was added.
    @discardableResult
    open func writeObjects(_ objects: [any NSPasteboardWriting]) -> Bool {
        var items: [_NSPasteboardItemContents] = []
        for object in objects {
            var item = _NSPasteboardItemContents()
            for type in object.writableTypes(for: self) {
                let data: Data
                switch object.pasteboardPropertyList(forType: type) {
                case let value as Data: data = value
                case let value as String: data = Data(value.utf8)
                case let value?:
                    guard let serialized = try? PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0) else { continue }
                    data = serialized
                case nil: continue
                }
                item.set(data, forType: type.rawValue)
            }
            if !item.entries.isEmpty { items.append(item) }
        }
        guard !items.isEmpty else { return false }
        _store.append(items)
        return true
    }

    /// Sets the data of a type on the first item, which is made if the
    /// pasteboard has none.
    @discardableResult
    open func setData(_ data: Data?, forType dataType: PasteboardType) -> Bool {
        guard let data else { return false }
        _store.set(data, forType: dataType.rawValue)
        return true
    }

    @discardableResult
    open func setString(_ string: String, forType dataType: PasteboardType) -> Bool {
        setData(Data(string.utf8), forType: dataType)
    }

    /// Writes a property list: a string as its text, anything else serialized.
    @discardableResult
    open func setPropertyList(_ plist: Any, forType dataType: PasteboardType) -> Bool {
        if let string = plist as? String { return setString(string, forType: dataType) }
        guard let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0) else {
            return false
        }
        return setData(data, forType: dataType)
    }
}

// `NSString` and `NSURL` are pasteboard writers too: see PasteboardWritingConformances.swift.

/// An object that can be written to a pasteboard.
public protocol NSPasteboardWriting: NSObjectProtocol {
    func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType]
    func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any?
}

/// One item on a pasteboard: the same data in one or more types.
open class NSPasteboardItem: NSObject, NSPasteboardWriting {
    public override init() { super.init() }

    /// An item as read from a pasteboard: its types, and the data of those
    /// that have some.
    init(_contents contents: _NSPasteboardItemContents) {
        super.init()
        for (type, data) in contents.entries {
            let type = NSPasteboard.PasteboardType(type)
            _order.append(type)
            if let data { _values[type] = data }
        }
    }

    private var _order: [NSPasteboard.PasteboardType] = []
    private var _values: [NSPasteboard.PasteboardType: Data] = [:]

    /// The item's types, most faithful first.
    open var types: [NSPasteboard.PasteboardType] { _order }

    open func availableType(from types: [NSPasteboard.PasteboardType]) -> NSPasteboard.PasteboardType? {
        types.first { _order.contains($0) }
    }

    open func data(forType type: NSPasteboard.PasteboardType) -> Data? { _values[type] }

    open func string(forType type: NSPasteboard.PasteboardType) -> String? {
        _values[type].flatMap { String(data: $0, encoding: .utf8) }
    }

    open func propertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        _values[type].flatMap { try? PropertyListSerialization.propertyList(from: $0, options: [], format: nil) }
    }

    @discardableResult
    open func setData(_ data: Data, forType type: NSPasteboard.PasteboardType) -> Bool {
        if _values[type] == nil { _order.append(type) }
        _values[type] = data
        return true
    }

    @discardableResult
    open func setString(_ string: String, forType type: NSPasteboard.PasteboardType) -> Bool {
        setData(Data(string.utf8), forType: type)
    }

    @discardableResult
    open func setPropertyList(_ propertyList: Any, forType type: NSPasteboard.PasteboardType) -> Bool {
        guard let data = try? PropertyListSerialization.data(fromPropertyList: propertyList, format: .binary, options: 0) else {
            return false
        }
        return setData(data, forType: type)
    }

    open func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] { _order }

    open func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? { _values[type] }
}

// MARK: Dragging

/// The operations a drag can perform on its destination.
public struct NSDragOperation: OptionSet, Sendable {
    public let rawValue: UInt
    public init(rawValue: UInt) { self.rawValue = rawValue }

    public static let copy = NSDragOperation(rawValue: 1)
    public static let link = NSDragOperation(rawValue: 2)
    public static let generic = NSDragOperation(rawValue: 4)
    public static let `private` = NSDragOperation(rawValue: 8)
    public static let move = NSDragOperation(rawValue: 16)
    public static let delete = NSDragOperation(rawValue: 32)
    public static let every = NSDragOperation(rawValue: UInt.max)
}

/// How the items of a drag are arranged around the pointer.
public enum NSDraggingFormation: Int, Sendable {
    case `default` = 0
    case none = 1
    case pile = 2
    case list = 3
    case stack = 4
}

/// What a drag destination can learn about the drag over it.
@preconcurrency @MainActor public protocol NSDraggingInfo: NSObjectProtocol {
    /// The window the drag is over.
    var draggingDestinationWindow: NSWindow? { get }
    /// The operations the source allows.
    var draggingSourceOperationMask: NSDragOperation { get }
    /// The pointer's position in the destination window's coordinates.
    var draggingLocation: NSPoint { get }
    var draggedImageLocation: NSPoint { get }
    /// The image being dragged. Deprecated on macOS in favour of dragging items.
    var draggedImage: NSImage? { get }
    /// The data being dragged.
    var draggingPasteboard: NSPasteboard { get }
    /// The object the drag started from, or nil for a drag from another application.
    var draggingSource: Any? { get }
    /// A number that identifies this drag.
    var draggingSequenceNumber: Int { get }
    var draggingFormation: NSDraggingFormation { get set }
    var animatesToDestination: Bool { get set }
    var numberOfValidItemsForDrop: Int { get set }
    var springLoadingHighlight: NSSpringLoadingHighlight { get }
    func slideDraggedImage(to screenPoint: NSPoint)
    /// The names of the files that the source promised and has now created
    /// in `dropDestination`. Deprecated on macOS in favour of file promises.
    func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]?
    func resetSpringLoading()

    /// Calls `block` with each dragged item that can be read as one of
    /// `classArray`, with its frame in `view`'s coordinates.
    func enumerateDraggingItems(
        options enumOpts: NSDraggingItemEnumerationOptions, for view: NSView?, classes classArray: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any],
        using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void)
}

extension NSDraggingInfo {
    /// On macOS a category on `NSObject` declares this method without
    /// implementing it, so a class can adopt the protocol without writing it,
    /// and calling it on such a class raises "unrecognized selector". This
    /// default stands for that: it lets the class compile and traps if called.
    public func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? {
        fatalError("-[\(type(of: self)) namesOfPromisedFilesDroppedAtDestination:]: unrecognized selector sent to instance")
    }
}

/// How `enumerateDraggingItems` visits the items of a drag.
public struct NSDraggingItemEnumerationOptions: OptionSet, Sendable {
    public let rawValue: UInt
    public init(rawValue: UInt) { self.rawValue = rawValue }

    public static let concurrent = NSDraggingItemEnumerationOptions(rawValue: 1 << 0)
    public static let clearNonenumeratedImages = NSDraggingItemEnumerationOptions(rawValue: 1 << 16)
}

/// How a spring-loading destination is highlighted during a drag.
public enum NSSpringLoadingHighlight: Int, Sendable {
    case none = 0
    case standard = 1
    case emphasized = 2
}

/// One item of a drag: what it writes to the pasteboard and where its image is.
@preconcurrency @MainActor open class NSDraggingItem: NSObject {
    public init(pasteboardWriter: any NSPasteboardWriting) {
        item = pasteboardWriter
        super.init()
    }

    /// The pasteboard writer or reader the item stands for.
    public let item: Any

    /// The item's frame in the coordinates of the view the drag started in.
    open var draggingFrame: NSRect = .zero

    /// Supplies the images that make up the item's drag image.
    open var imageComponentsProvider: (() -> [NSDraggingImageComponent])?

    open var imageComponents: [NSDraggingImageComponent]? { imageComponentsProvider?() }

    /// Sets the frame and uses `contents`, an `NSImage`, as the drag image.
    open func setDraggingFrame(_ frame: NSRect, contents: Any?) {
        draggingFrame = frame
        guard let contents else {
            imageComponentsProvider = nil
            return
        }
        imageComponentsProvider = {
            let component = NSDraggingImageComponent(key: .icon)
            component.contents = contents
            component.frame = NSRect(origin: .zero, size: frame.size)
            return [component]
        }
    }
}

/// One image of a dragging item's drag image.
@preconcurrency @MainActor open class NSDraggingImageComponent: NSObject {
    public struct Key: RawRepresentable, Hashable, Sendable {
        public var rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }

        public static let icon = Key(rawValue: "icon")
        public static let label = Key(rawValue: "label")
    }

    public init(key: Key) {
        self.key = key
        super.init()
    }

    open var key: Key
    open var contents: Any?
    open var frame: NSRect = .zero
}

/// A view or window that accepts drags.
///
/// Every requirement is optional in Apple's protocol and has a default here:
/// a destination that implements nothing refuses every drag.
@preconcurrency @MainActor public protocol NSDraggingDestination: NSObjectProtocol {
    func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation
    func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation
    func draggingExited(_ sender: (any NSDraggingInfo)?)
    func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool
    func performDragOperation(_ sender: any NSDraggingInfo) -> Bool
    func concludeDragOperation(_ sender: (any NSDraggingInfo)?)
    func draggingEnded(_ sender: any NSDraggingInfo)
    func wantsPeriodicDraggingUpdates() -> Bool
    func updateDraggingItemsForDrag(_ sender: (any NSDraggingInfo)?)
}

extension NSDraggingDestination {
    public func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { [] }
    public func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { [] }
    public func draggingExited(_ sender: (any NSDraggingInfo)?) {}
    public func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool { true }
    public func performDragOperation(_ sender: any NSDraggingInfo) -> Bool { false }
    public func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {}
    public func draggingEnded(_ sender: any NSDraggingInfo) {}
    public func wantsPeriodicDraggingUpdates() -> Bool { true }
    public func updateDraggingItemsForDrag(_ sender: (any NSDraggingInfo)?) {}
}
