import FoundationCompat
import ShimSupport
import WSUPlatform

// File promises: a file a drag offers that the source writes only when a
// destination asks for it.
//
// A view drags an `NSFilePromiseProvider` as any pasteboard writer
// (Panels/DraggingSource.swift). On the pasteboard it writes the promised
// file's type, and its subclass's own types beside it, which a destination
// in this application reads as usual. The drag also gives the platform a
// promise (`FilePromise`) whose name the delegate gives when the drag
// begins. When the drag is dropped on another application, which on Windows
// is File Explorer, the desktop or any program that takes dropped files, the
// platform asks for the file once, in a folder of the drag's own, and the
// delegate writes it there on the queue it chose, as on a Mac. The platform
// hands the target what was written and removes the folder afterwards.
//
// Receiving promises (`NSFilePromiseReceiver`) is not implemented: what
// Windows' programs offer in their place is files that are not on disk
// (CFSTR_FILEDESCRIPTOR and CFSTR_FILECONTENTS), which the platform does not
// read yet.

extension NSPasteboard.PasteboardType {
    /// The uniform type of a promised file (`kPasteboardTypeFilePromiseContent`).
    static let _filePromiseContent = NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-content-type")
    /// A promised file's URL, once it is written (`kPasteboardTypeFileURLPromise`).
    static let _fileURLPromise = NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-url")
}

/// What an `NSFilePromiseProvider` asks of the object that makes its file.
public protocol NSFilePromiseProviderDelegate: NSObjectProtocol {
    /// The name of the file to write, for the promised type.
    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String
    /// Writes the promised file, or folder, at `url`, and calls
    /// `completionHandler` with nil when it is written or with the error that
    /// stopped it. Called on the queue `operationQueue(for:)` gives.
    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL,
                             completionHandler: @escaping ((any Error)?) -> Void)
    /// The queue the file is written on. Optional in Apple's protocol: the
    /// main queue when it is not implemented.
    func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue
}

extension NSFilePromiseProviderDelegate {
    public func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue { .main }
}

/// A pasteboard writer that promises a file, which its delegate writes when
/// a drag's destination asks for it. A subclass may write more types beside
/// the promise by overriding `writableTypes(for:)` and
/// `pasteboardPropertyList(forType:)` and calling `super` for the rest.
open class NSFilePromiseProvider: NSObject, NSPasteboardWriting {
    /// The uniform type identifier of the promised file.
    open var fileType: String = ""
    /// Names and writes the file. Not retained.
    open weak var delegate: (any NSFilePromiseProviderDelegate)?
    /// Anything the delegate wants to keep with the provider.
    open var userInfo: Any?

    public override init() {
        super.init()
    }

    public convenience init(fileType: String, delegate: any NSFilePromiseProviderDelegate) {
        self.init()
        self.fileType = fileType
        self.delegate = delegate
    }

    /// The promise's type: the promised file's uniform type.
    open func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        [._filePromiseContent]
    }

    open func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        type == ._filePromiseContent ? fileType : nil
    }

    /// The promise the platform's drag carries: named by the delegate now,
    /// written by it, on its queue, when another application takes the drop.
    /// Nil without a delegate.
    @MainActor
    func _platformPromise() -> FilePromise? {
        guard let delegate else { return nil }
        let name = delegate.filePromiseProvider(self, fileNameForType: fileType)
        let box = _UncheckedBox((provider: self, delegate: delegate))
        // The name goes to another program as Windows takes it, and the
        // place to write comes back with the names the app has.
        return FilePromise(name: _wsuWindowsName(name)) { place, completion in
            let url = _wsuAppURL(place)
            let (provider, delegate) = box.value
            delegate.operationQueue(for: provider).addOperation {
                let (provider, delegate) = box.value
                delegate.filePromiseProvider(provider, writePromiseTo: url) { completion($0) }
            }
        }
    }
}

/// A file promise read from a dragging pasteboard, which writes the
/// promised files where the destination wants them.
///
/// Receiving promises is not implemented: see the top of this file.
open class NSFilePromiseReceiver: NSObject {
    /// The pasteboard types file promises are offered in, for a view's
    /// `registerForDraggedTypes(_:)`.
    open class var readableDraggedTypes: [String] {
        [NSPasteboard.PasteboardType._fileURLPromise.rawValue, NSPasteboard.PasteboardType._filePromiseContent.rawValue]
    }

    /// The uniform types of the promised files.
    open var fileTypes: [String] { unimplemented() }

    /// The names of the files written so far.
    open var fileNames: [String] { unimplemented() }

    /// Asks the source to write the promised files in `destinationDir`, and
    /// calls `reader` on `operationQueue` with each file's URL once it is
    /// written, or with the error that stopped it.
    open func receivePromisedFiles(atDestination destinationDir: URL, options: [AnyHashable: Any] = [:],
                                   operationQueue: OperationQueue, reader: @escaping (URL, (any Error)?) -> Void) {
        unimplemented()
    }
}
