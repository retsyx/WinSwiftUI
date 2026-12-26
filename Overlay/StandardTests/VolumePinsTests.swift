import Foundation
import FoundationCompat
import XCTest

/// The members of Foundation an app asks about disks and versions, as the
/// standard overlay pins them.
final class VolumePinsTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("WSUVolumePins-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Inside"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    /// An app that remembers which disk a folder is on, to find it again
    /// where the disk comes back.
    func testAFolderIsFoundAgainOnItsDisk() throws {
        let place = folder.appendingPathComponent("Inside", isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
        let values = try place.resourceValues(forKeys: [.volumeUUIDStringKey, .volumeNameKey, .volumeURLKey, .volumeIsLocalKey])
        XCTAssertEqual(values.volumeIsLocal, true)
        XCTAssertNotNil(values.volumeName)
        let uuid = try XCTUnwrap(values.volumeUUIDString), root = try XCTUnwrap(values.volume?.resolvingSymlinksInPath())
        XCTAssertTrue(place.pathComponents.starts(with: root.pathComponents), "\(place.pathComponents) \(root.pathComponents)")
        let below = place.pathComponents.dropFirst(root.pathComponents.count)

        let volumes = try XCTUnwrap(FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: []))
        let found = volumes.filter {
            (try? URL(fileURLWithPath: $0.path, isDirectory: true).resourceValues(forKeys: [.volumeUUIDStringKey]))?.volumeUUIDString == uuid
        }.map { root in
            below.reduce(root) { $0.appendingPathComponent($1, isDirectory: true) }.resolvingSymlinksInPath()
        }
        XCTAssertEqual(found.map(\.path), [place.path])
        XCTAssertEqual(below.reduce(root) { $0.appendingPathComponent($1, isDirectory: true) }.resolvingSymlinksInPath().path, place.path)
    }

    func testAFileOutsideICloudHasNoConflicts() throws {
        let file = folder.appendingPathComponent("a.txt")
        try Data([1]).write(to: file)
        XCTAssertNil(try file.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus)
        XCTAssertEqual(try file.resourceValues(forKeys: [.isUbiquitousItemKey]).isUbiquitousItem, false)
        XCTAssertEqual(NSFileVersion.unresolvedConflictVersionsOfItem(at: file)?.count, 0)
    }
}
