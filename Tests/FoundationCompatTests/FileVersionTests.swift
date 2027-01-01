@testable import FoundationCompat
import Synchronization
import XCTest

final class FileVersionTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("WSUFileVersionTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSFileVersion._storeForTesting = folder.appendingPathComponent("Store")
    }

    override func tearDownWithError() throws {
        NSFileVersion._storeForTesting = nil
        try FileManager.default.removeItem(at: folder)
    }

    private func make(_ name: String, _ text: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    /// Hears of versions.
    private final class Presenter: NSObject, NSFilePresenter {
        let presentedItemURL: URL?
        let presentedItemOperationQueue = OperationQueue()
        private let lock = NSLock()
        private var heard: [String] = []
        var log: [String] { lock.withLock { heard } }

        init(_ url: URL) { presentedItemURL = url }

        func presentedItemDidGain(_ version: NSFileVersion) { lock.withLock { heard.append("gain") } }
        func presentedItemDidLose(_ version: NSFileVersion) { lock.withLock { heard.append("lose") } }
    }

    /// Reads a presenter that has none of the methods.
    private final class Plain: NSObject, NSFilePresenter {
        let presentedItemURL: URL? = nil
        let presentedItemOperationQueue = OperationQueue()
    }

    func testAnItemWithoutVersions() throws {
        let item = try make("Design.txt", "now")
        XCTAssertEqual(NSFileVersion.unresolvedConflictVersionsOfItem(at: item), [])
        XCTAssertEqual(NSFileVersion.otherVersionsOfItem(at: item), [])
        let current = try XCTUnwrap(NSFileVersion.currentVersionOfItem(at: item))
        XCTAssertEqual(current.url.lastPathComponent, "Design.txt")
        XCTAssertNotNil(current.modificationDate)
        XCTAssertTrue(current.isResolved)
        XCTAssertFalse(current.isConflict)
        XCTAssertThrowsError(try current.remove())
        XCTAssertNoThrow(try NSFileVersion.removeOtherVersionsOfItem(at: item))

        let missing = folder.appendingPathComponent("Missing.txt")
        XCTAssertNil(NSFileVersion.unresolvedConflictVersionsOfItem(at: missing))
        XCTAssertNil(NSFileVersion.otherVersionsOfItem(at: missing))
        XCTAssertNil(NSFileVersion.currentVersionOfItem(at: missing))
        XCTAssertThrowsError(try NSFileVersion.addOfItem(at: missing, withContentsOf: item, options: []))
    }

    func testAddingFindingAndRemovingVersions() throws {
        let item = try make("Design.txt", "now"), other = try make("Other.txt", "before")
        let presenter = Presenter(item)
        NSFileCoordinator.addFilePresenter(presenter)
        defer { NSFileCoordinator.removeFilePresenter(presenter) }
        let date = Date(timeIntervalSince1970: 1_000_000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: other.path)

        let first = try NSFileVersion.addOfItem(at: item, withContentsOf: other, options: [])
        XCTAssertEqual(first.url.lastPathComponent, "Design.txt")
        XCTAssertEqual(try String(contentsOf: first.url, encoding: .utf8), "before")
        XCTAssertEqual(first.modificationDate, date)
        XCTAssertFalse((first.localizedNameOfSavingComputer ?? "").isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))
        let second = try NSFileVersion.addOfItem(at: item, withContentsOf: other, options: .byMoving)
        XCTAssertFalse(FileManager.default.fileExists(atPath: other.path))

        let versions = try XCTUnwrap(NSFileVersion.otherVersionsOfItem(at: item))
        XCTAssertEqual(Set(versions), [first, second])
        XCTAssertEqual(NSFileVersion.unresolvedConflictVersionsOfItem(at: item), [], "Only iCloud makes conflicts.")
        let identifier = try XCTUnwrap(first.persistentIdentifier as? NSObject)
        XCTAssertTrue(identifier.isEqual(versions.first { $0 == first }?.persistentIdentifier))
        XCTAssertFalse(identifier.isEqual(second.persistentIdentifier))
        XCTAssertEqual(NSFileVersion.version(ofItemAt: item, forPersistentIdentifier: identifier), first)

        try first.remove()
        XCTAssertEqual(NSFileVersion.otherVersionsOfItem(at: item), [second])
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.url.path))
        try NSFileVersion.removeOtherVersionsOfItem(at: item)
        XCTAssertEqual(NSFileVersion.otherVersionsOfItem(at: item), [])
        XCTAssertEqual(try String(contentsOf: item, encoding: .utf8), "now")
        presenter.presentedItemOperationQueue.waitUntilAllOperationsAreFinished()
        XCTAssertEqual(presenter.log.sorted(), ["gain", "gain", "lose", "lose"])
        Plain().presentedItemDidGain(second)
        Plain().presentedItemDidResolveConflict(second)
    }

    /// What is moved into a version is the caller's until the version is there.
    func testAMoveThatEndsInTheMiddleLosesNothing() throws {
        struct Failed: Error {}
        let item = try make("Design.txt", "now"), manager = FileManager.default
        for ends in [false, true] {
            for step in 1...3 {
                let other = try make("Other.txt", "before")
                let left = Mutex(step)
                let added = try VersionSeam.$betweenSteps.withValue({
                    guard left.withLock({ $0 -= 1; return $0 }) == 0 else { return }
                    if ends { throw VersionSeam.Ended() } else { throw Failed() }
                }) { () throws -> Bool in
                    do { _ = try NSFileVersion.addOfItem(at: item, withContentsOf: other, options: .byMoving) } catch is Failed { return false } catch is VersionSeam.Ended { return false }
                    return true
                }
                let versions = try XCTUnwrap(NSFileVersion.otherVersionsOfItem(at: item)), message = "ends: \(ends), step \(step)"
                XCTAssertEqual(versions.count, added ? 1 : 0, message)
                XCTAssertEqual(try? String(contentsOf: versions.first?.url ?? other, encoding: .utf8), "before", message)
                XCTAssertEqual(manager.fileExists(atPath: other.path), !added, message)
                if !ends, !added {
                    let store = try XCTUnwrap(NSFileVersion._storeForTesting)
                    XCTAssertEqual(try manager.subpathsOfDirectory(atPath: store.path).filter { $0.hasSuffix(".plist") || $0.hasSuffix(".txt") }, [], message)
                }
                try NSFileVersion.removeOtherVersionsOfItem(at: item)
            }
        }
    }

    func testAPackagesVersionTakesItsPlace() throws {
        let item = folder.appendingPathComponent("Design.pack"), other = folder.appendingPathComponent("Other.pack")
        for (package, text) in [(item, "now"), (other, "before")] {
            try FileManager.default.createDirectory(at: package.appendingPathComponent("Inside"), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: package.appendingPathComponent("Inside/text"))
        }
        let version = try NSFileVersion.addOfItem(at: item, withContentsOf: other)
        XCTAssertEqual(try version.replaceItem(at: item), item)
        XCTAssertEqual(try String(contentsOf: item.appendingPathComponent("Inside/text"), encoding: .utf8), "before")
        XCTAssertEqual(NSFileVersion.otherVersionsOfItem(at: item)?.count, 1)
        try version.replaceItem(at: folder.appendingPathComponent("New.pack"), options: .byMoving)
        XCTAssertEqual(NSFileVersion.otherVersionsOfItem(at: item), [])
        XCTAssertEqual(
            Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)), ["Design.pack", "Other.pack", "New.pack", "Store"])
    }

    func testNothingIsInICloud() throws {
        let item = try make("Design.txt", "now")
        let values = try item._wsuResourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey, .isUbiquitousItemKey])
        XCTAssertNil(values.ubiquitousItemDownloadingStatus)
        XCTAssertEqual(values._wsuIsUbiquitousItem, false)
        XCTAssertFalse(FileManager.default.isUbiquitousItem(at: item))
        XCTAssertNil(FileManager.default.ubiquityIdentityToken)
        XCTAssertNil(FileManager.default.url(forUbiquityContainerIdentifier: nil))
        XCTAssertThrowsError(try FileManager.default.startDownloadingUbiquitousItem(at: item)) {
            XCTAssertEqual(($0 as? CocoaError)?.code, .ubiquitousFileUnavailable)
        }
        XCTAssertThrowsError(try FileManager.default.startDownloadingUbiquitousItem(at: folder.appendingPathComponent("No"))) {
            XCTAssertEqual(($0 as? CocoaError)?.code, .fileNoSuchFile)
        }
    }

    func testTheVolumeOfAnItem() throws {
        let item = try make("Design.txt", "now")
        let keys: Set<URLResourceKey> = [.volumeURLKey, .volumeNameKey, .volumeUUIDStringKey, .volumeIsLocalKey]
        let values = try item._wsuResourceValues(forKeys: keys.union([.fileSizeKey]))
        XCTAssertEqual(values.fileSize, 3)
        let root = try XCTUnwrap(values._wsuVolume)
        XCTAssertTrue(item.standardizedFileURL.path.lowercased().hasPrefix(root._wsuStandardizedFileURL.path.lowercased()), "\(root)")
        XCTAssertFalse(try XCTUnwrap(values._wsuVolumeName).isEmpty)
        XCTAssertEqual(values._wsuVolumeIsLocal, true)
        let uuid = try XCTUnwrap(values._wsuVolumeUUIDString)
        XCTAssertNotNil(UUID(uuidString: uuid), uuid)
        XCTAssertTrue(keys.isSubset(of: values._wsuAllValues.keys))
        XCTAssertNil(values._wsuAllValues[.volumeLocalizedNameKey], "It was not asked for.")
        XCTAssertEqual(root._wsuResolvingSymlinksInPath().path, root.path, "Windows Foundation loses a drive's slash.")
        // The volume itself says the same.
        XCTAssertEqual(try root._wsuResourceValues(forKeys: [.volumeUUIDStringKey])._wsuVolumeUUIDString, uuid)
        // Volumes are told apart, and an empty drive has nothing to say.
        let volumes = try XCTUnwrap(FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: []))
        XCTAssertEqual(volumes.filter { (try? $0._wsuResourceValues(forKeys: [.volumeUUIDStringKey]))?._wsuVolumeUUIDString == uuid }.count, 1)
    }
}
