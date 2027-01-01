// File coordination.
//
// On macOS a system service serialises access to a file among every process
// that coordinates, and tells file presenters about changes. Windows has no
// such service, so nothing outside this process takes part. Inside the
// process the semantics are kept: a writer excludes other readers and writers
// of the same item or of an item above or below it, and the presenters
// registered here are told when a coordinator moves an item. What anybody
// changes without coordination, another program too, they are told by
// PresentedItemWatcher.swift.

/// Where a method that predates Swift errors reports its failure. Apple's is
/// an autoreleasing pointer; passing `&error` or nil works the same way.
public typealias NSErrorPointer = UnsafeMutablePointer<NSError?>?

/// An object that shows a file or directory to the user and wants to hear
/// when another party changes it.
///
/// Every requirement after `presentedItemOperationQueue` is optional in
/// Apple's protocol. Here each has a default implementation that does what
/// an absent method does.
public protocol NSFilePresenter: NSObjectProtocol {
    /// The item being presented, or nil while there is none.
    var presentedItemURL: URL? { get }
    /// The queue on which the presenter's methods are called.
    var presentedItemOperationQueue: OperationQueue { get }

    func relinquishPresentedItem(toReader reader: @escaping @Sendable ((@Sendable () -> Void)?) -> Void)
    func relinquishPresentedItem(toWriter writer: @escaping @Sendable ((@Sendable () -> Void)?) -> Void)
    func savePresentedItemChanges(completionHandler: @escaping @Sendable ((any Error)?) -> Void)
    func accommodatePresentedItemDeletion(completionHandler: @escaping @Sendable ((any Error)?) -> Void)
    func presentedItemDidMove(to newURL: URL)
    func presentedItemDidChange()
    /// Something below the presented folder has to go.
    func accommodatePresentedSubitemDeletion(at url: URL, completionHandler: @escaping @Sendable ((any Error)?) -> Void)
    /// Something is in the presented folder, or below it, that was not.
    func presentedSubitemDidAppear(at url: URL)
    /// Something below the presented folder has another name or place there.
    func presentedSubitem(at oldURL: URL, didMoveTo newURL: URL)
    /// Something below the presented folder changed, or is gone.
    func presentedSubitemDidChange(at url: URL)
    /// The item has another version (`NSFileVersion`).
    func presentedItemDidGain(_ version: NSFileVersion)
    /// A version of the item was removed.
    func presentedItemDidLose(_ version: NSFileVersion)
    /// Somebody settled a version that was in conflict with the item.
    func presentedItemDidResolveConflict(_ version: NSFileVersion)
}

extension NSFilePresenter {
    public func relinquishPresentedItem(toReader reader: @escaping @Sendable ((@Sendable () -> Void)?) -> Void) {
        reader(nil)
    }

    public func relinquishPresentedItem(toWriter writer: @escaping @Sendable ((@Sendable () -> Void)?) -> Void) {
        writer(nil)
    }

    public func savePresentedItemChanges(completionHandler: @escaping @Sendable ((any Error)?) -> Void) {
        completionHandler(nil)
    }

    public func accommodatePresentedItemDeletion(completionHandler: @escaping @Sendable ((any Error)?) -> Void) {
        completionHandler(nil)
    }

    public func presentedItemDidMove(to newURL: URL) {}

    public func presentedItemDidChange() {}

    public func accommodatePresentedSubitemDeletion(at url: URL, completionHandler: @escaping @Sendable ((any Error)?) -> Void) {
        completionHandler(nil)
    }

    // Apple: a presenter of a file package that lacks one of these is told
    // that the package changed.

    public func presentedSubitemDidAppear(at url: URL) { packageDidChange() }

    public func presentedSubitem(at oldURL: URL, didMoveTo newURL: URL) { packageDidChange() }

    public func presentedSubitemDidChange(at url: URL) { packageDidChange() }

    private func packageDidChange() {
        if (try? presentedItemURL?._wsuResourceValues(forKeys: [.isPackageKey]))?.isPackage == true { presentedItemDidChange() }
    }

    public func presentedItemDidGain(_ version: NSFileVersion) {}

    public func presentedItemDidLose(_ version: NSFileVersion) {}

    public func presentedItemDidResolveConflict(_ version: NSFileVersion) {}
}

/// Coordinates reading and writing of files and directories among the
/// parties that use them.
open class NSFileCoordinator: NSObject {
    /// How a coordinated read is to be done.
    public struct ReadingOptions: OptionSet, Sendable {
        public let rawValue: UInt

        public init(rawValue: UInt) {
            self.rawValue = rawValue
        }

        /// Do not ask presenters to save their changes first.
        public static let withoutChanges = ReadingOptions(rawValue: 1 << 0)
        /// Give the accessor the target of a symbolic link.
        public static let resolvesSymbolicLink = ReadingOptions(rawValue: 1 << 1)
        public static let immediatelyAvailableMetadataOnly = ReadingOptions(rawValue: 1 << 2)
        public static let forUploading = ReadingOptions(rawValue: 1 << 3)
    }

    /// What a coordinated write will do to the item.
    public struct WritingOptions: OptionSet, Sendable {
        public let rawValue: UInt

        public init(rawValue: UInt) {
            self.rawValue = rawValue
        }

        public static let forDeleting = WritingOptions(rawValue: 1 << 0)
        public static let forMoving = WritingOptions(rawValue: 1 << 1)
        public static let forMerging = WritingOptions(rawValue: 1 << 2)
        public static let forReplacing = WritingOptions(rawValue: 1 << 3)
        public static let contentIndependentMetadataOnly = WritingOptions(rawValue: 1 << 4)
    }

    private weak var filePresenter: (any NSFilePresenter)?
    private let cancellation = FileCoordination.Cancellation()

    /// Identifies the coordinator's purpose. Coordinators with one purpose
    /// do not wait for each other.
    open var purposeIdentifier: String = UUID().uuidString

    /// Creates a coordinator. A presenter passed here is not told about this
    /// coordinator's own changes.
    public init(filePresenter filePresenterOrNil: (any NSFilePresenter)?) {
        filePresenter = filePresenterOrNil
        super.init()
    }

    public override convenience init() {
        self.init(filePresenter: nil)
    }

    // MARK: Presenters

    /// Registers a presenter. It is not retained by the registry's caller; remove it before it goes away.
    open class func addFilePresenter(_ filePresenter: any NSFilePresenter) {
        FileCoordination.shared.add(filePresenter)
    }

    open class func removeFilePresenter(_ filePresenter: any NSFilePresenter) {
        FileCoordination.shared.remove(filePresenter)
    }

    /// The presenters registered in this process.
    open class var filePresenters: [any NSFilePresenter] {
        FileCoordination.shared.presenters
    }

    // MARK: Coordinated access

    /// The URL a reader is given for `url`: the item's own, whose name is
    /// spelled as the disk keeps it where that differs in capitals alone.
    private static func readingURL(_ url: URL, _ options: ReadingOptions) -> URL {
        let target = options.contains(.resolvesSymbolicLink) ? url._wsuResolvingSymlinksInPath() : url
        let name = target.lastPathComponent
        // The name the disk keeps, as the app has it (NamePaths.swift).
        guard target.isFileURL, let kept = FolderEntry.entry(ofItemAtPath: _wsuWindowsPath(target._wsuPath)).map({ _wsuMacName($0.name) }),
              kept != name, kept.compare(name, options: .caseInsensitive) == .orderedSame
        else { return target }
        return target.deletingLastPathComponent()._wsuAppendingPathComponent(kept, isDirectory: target.hasDirectoryPath)
    }

    private func access(_ requests: [(url: URL, writing: Bool)], _ outError: NSErrorPointer, _ body: () -> Void) {
        if FileCoordination.shared.access(requests, purpose: purposeIdentifier, unless: cancellation, body) { return }
        outError?.pointee = NSError(
            domain: NSCocoaErrorDomain, code: CocoaError.Code.userCancelled.rawValue, userInfo: requests.first.map { [NSURLErrorKey: $0.url] })
    }

    /// Reads the item at `url`. `reader` is called once the read may proceed,
    /// with the URL to read from, and the method returns when it has finished.
    open func coordinate(
        readingItemAt url: URL, options: ReadingOptions = [], error outError: NSErrorPointer,
        byAccessor reader: (URL) -> Void
    ) {
        let target = options.contains(.resolvesSymbolicLink) ? url.resolvingSymlinksInPath() : url
        access([(target, false)], outError) { reader(Self.readingURL(url, options)) }
    }

    /// Writes the item at `url`. `writer` is called once the write may
    /// proceed, with the URL to write to.
    open func coordinate(
        writingItemAt url: URL, options: WritingOptions = [], error outError: NSErrorPointer,
        byAccessor writer: (URL) -> Void
    ) {
        access([(url, true)], outError) { writer(url) }
    }

    /// Reads one item and writes another as a single coordinated operation.
    open func coordinate(
        readingItemAt readingURL: URL, options readingOptions: ReadingOptions = [], writingItemAt writingURL: URL,
        options writingOptions: WritingOptions = [], error outError: NSErrorPointer,
        byAccessor readerWriter: (URL, URL) -> Void
    ) {
        let source = readingOptions.contains(.resolvesSymbolicLink) ? readingURL.resolvingSymlinksInPath() : readingURL
        access([(source, false), (writingURL, true)], outError) {
            readerWriter(Self.readingURL(readingURL, readingOptions), writingURL)
        }
    }

    /// Writes two items as a single coordinated operation, such as a move.
    open func coordinate(
        writingItemAt url1: URL, options options1: WritingOptions = [], writingItemAt url2: URL,
        options options2: WritingOptions = [], error outError: NSErrorPointer,
        byAccessor writer: (URL, URL) -> Void
    ) {
        access([(url1, true), (url2, true)], outError) {
            writer(url1, url2)
        }
    }

    /// Announces, inside a coordinated write, that an item is about to move.
    /// Only sandboxed apps on macOS need this; there is nothing to do here.
    open func item(at oldURL: URL, willMoveTo newURL: URL) {}

    /// Announces, inside a coordinated write, that an item has moved, so that
    /// its presenters learn the new location.
    open func item(at oldURL: URL, didMoveTo newURL: URL) {
        FileCoordination.shared.itemMoved(from: oldURL, to: newURL, except: filePresenter)
    }

    /// Cancels the coordinator's access that is waiting, and what it is asked
    /// for later: each returns without calling its accessor, with the error
    /// `NSUserCancelledError`. An accessor that runs goes on. It can be called
    /// from any thread, and waits for nothing.
    open func cancel() {
        FileCoordination.shared.cancel(cancellation)
    }
}

// MARK: The process-wide state

internal final class FileCoordination: @unchecked Sendable {
    static let shared = FileCoordination()

    /// Whether a coordinator was cancelled, which belongs to `condition`.
    final class Cancellation: @unchecked Sendable {
        fileprivate var isCancelled = false
    }

    private struct Claim {
        var path: String
        var writing: Bool
        var purpose: String
    }

    private let condition = NSCondition()
    /// The presenters, each with the watch of its item.
    private var registered: [PresentedItemWatcher] = []
    private var claims: [Int: Claim] = [:]
    private var nextClaim = 0

    // Presenters

    var presenters: [any NSFilePresenter] {
        condition.withLock { registered.compactMap(\.presenter) }
    }

    func add(_ presenter: any NSFilePresenter) {
        let watcher = PresentedItemWatcher(presenter), url = presenter.presentedItemURL
        register(watcher, inPlaceOf: presenter)
        watcher.start(at: url)
    }

    func remove(_ presenter: any NSFilePresenter) {
        register(nil, inPlaceOf: presenter)
    }

    /// Takes a presenter off the list, with those that have gone, and puts
    /// `next` on it. The presenters looked at are let go of when the list is
    /// done with: the hold this has on one may be the last, and a presenter
    /// may take itself off the list as it goes.
    private func register(_ next: PresentedItemWatcher?, inPlaceOf presenter: any NSFilePresenter) {
        let key = ObjectIdentifier(presenter)
        let (former, held) = condition.withLock { () -> ([PresentedItemWatcher], [(any NSFilePresenter)?]) in
            let held = registered.map(\.presenter)
            var former: [PresentedItemWatcher] = [], kept: [PresentedItemWatcher] = []
            for (watcher, presenter) in zip(registered, held) {
                if presenter == nil || watcher.key == key { former.append(watcher) } else { kept.append(watcher) }
            }
            if let next { kept.append(next) }
            registered = kept
            return (former, held)
        }
        for watcher in former { watcher.stop() }
        withExtendedLifetime(held) {}
    }

    func itemMoved(from oldURL: URL, to newURL: URL, except own: (any NSFilePresenter)?) {
        tellPresenters(of: oldURL, except: own) { $0.presentedItemDidMove(to: newURL) }
    }

    /// Has every presenter of an item told something of it, on its queue.
    func tellPresenters(
        of url: URL, except own: (any NSFilePresenter)? = nil, _ body: @escaping @Sendable (any NSFilePresenter) -> Void
    ) {
        let key = Self.key(url)
        for presenter in presenters where presenter !== own && presenter.presentedItemURL.map(Self.key) == key {
            presenter.presentedItemOperationQueue.addOperation { body(presenter) }
        }
    }

    // Access

    /// A path in a form that compares equal for one item.
    static func key(_ url: URL) -> String {
        var path = url.standardizedFileURL.path.replacingOccurrences(of: "\\", with: "/").lowercased()
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }

    /// Whether two paths name one item or an item and something inside it.
    private static func overlap(_ a: String, _ b: String) -> Bool {
        a == b || a.hasPrefix(b + "/") || b.hasPrefix(a + "/")
    }

    /// Whether somebody is writing the item, something in it or what it is in.
    func isWriting(_ url: URL) -> Bool {
        let key = Self.key(url)
        return condition.withLock { claims.values.contains { $0.writing && Self.overlap($0.path, key) } }
    }

    /// Ends the waits of a coordinator, and lets it have nothing later.
    func cancel(_ cancellation: Cancellation) {
        condition.withLock {
            cancellation.isCancelled = true
            condition.broadcast()
        }
    }

    /// Runs `body` while holding the given claims. A claim waits for
    /// conflicting claims of other purposes; claims of one purpose, which
    /// includes nested calls on one coordinator, never wait for each other.
    /// False, without running it, once the coordinator is cancelled.
    func access(
        _ requests: [(url: URL, writing: Bool)], purpose: String, unless cancellation: Cancellation, _ body: () -> Void
    ) -> Bool {
        let wanted = requests.map { Claim(path: Self.key($0.url), writing: $0.writing, purpose: purpose) }
        let identifiers: [Int]? = condition.withLock {
            while !cancellation.isCancelled, claims.values.contains(where: { held in
                held.purpose != purpose && wanted.contains { ($0.writing || held.writing) && Self.overlap($0.path, held.path) }
            }) {
                condition.wait()
            }
            guard !cancellation.isCancelled else { return nil }
            return wanted.map { claim in
                nextClaim += 1
                claims[nextClaim] = claim
                return nextClaim
            }
        }
        guard let identifiers else { return false }
        body()
        let watchers = condition.withLock {
            identifiers.forEach { claims[$0] = nil }
            condition.broadcast()
            return registered
        }
        if requests.contains(where: \.writing) { for watcher in watchers { watcher.coordinatedWriteEnded() } }
        return true
    }
}
