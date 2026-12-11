// What a file is, as Mac code asks: Docs/mac-file-semantics.md, "What a file
// is". This file is compiled the way an app is, with the standard overlay in
// its module, so the Foundation members below are the pinned ones.
//
// Everything is made in a folder of the test's own in the temporary
// directory, and removed afterwards.

import Darwin
import Foundation
import FoundationCompat
import UniformTypeIdentifiers
import XCTest

final class FileFactsPinsTests: XCTestCase {
    private let manager = FileManager.default
    private var root: URL!

    override func setUpWithError() throws {
        root = manager.temporaryDirectory.appendingPathComponent("WSUFactsPins-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    override func tearDownWithError() throws {
        if let enumerator = manager.enumerator(at: root, includingPropertiesForKeys: nil) {
            for case let url as URL in enumerator { try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path) }
        }
        try? manager.removeItem(at: root)
    }

    /// A document checked before it is opened, as LAD checks its library's.
    private func isADocument(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        let values = try? url.resourceValues(forKeys: [.contentTypeKey, .isRegularFileKey, .isSymbolicLinkKey, .isExecutableKey,
                                                       .isApplicationKey, .isPackageKey])
        guard let values, values.isRegularFile == true, values.isSymbolicLink != true, values.isExecutable != true,
              values.isApplication != true, values.isPackage != true, let type = values.contentType,
              type == UTType(filenameExtension: ext), !type.conforms(to: .executable), !type.conforms(to: .script) else { return false }
        return true
    }

    func testADocumentIsARegularFileOfItsTypeThatCannotBeRun() throws {
        let notes = root.appendingPathComponent("Notes.txt")
        try Data("Notes\n".utf8).write(to: notes)
        XCTAssertTrue(isADocument(notes))
        XCTAssertEqual(try notes.resourceValues(forKeys: [.contentTypeKey]).contentType, .plainText)

        // The same file, once it may be executed.
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: notes.path)
        XCTAssertEqual(try notes.resourceValues(forKeys: [.isExecutableKey]).isExecutable, true)
        XCTAssertFalse(isADocument(notes))
        try manager.setAttributes([.posixPermissions: 0o444], ofItemAtPath: notes.path)
        XCTAssertEqual(try notes.resourceValues(forKeys: [.isExecutableKey]).isExecutable, false)
        XCTAssertTrue(isADocument(notes))

        let folder = root.appendingPathComponent("Folder.txt", isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        XCTAssertFalse(isADocument(folder))
        XCTAssertEqual(try folder.resourceValues(forKeys: [.isPackageKey]).isPackage, false)

        let script = root.appendingPathComponent("Build.py")
        try Data("print(1)\n".utf8).write(to: script)
        XCTAssertFalse(isADocument(script))
        XCTAssertFalse(isADocument(root.appendingPathComponent("Missing.txt")))
    }

    func testAnApplicationIsAPackageShownWithoutItsExtension() throws {
        let application = root.appendingPathComponent("Notes Viewer.app", isDirectory: true)
        try manager.createDirectory(at: application.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        let values = try application.resourceValues(forKeys: [.isApplicationKey, .isPackageKey, .contentTypeKey, .isDirectoryKey])
        XCTAssertEqual(values.isApplication, true)
        XCTAssertEqual(values.isPackage, true)
        XCTAssertEqual(values.isDirectory, true)
        XCTAssertEqual(values.contentType, .applicationBundle)
        XCTAssertEqual(manager.displayName(atPath: application.path), "Notes Viewer")
        XCTAssertEqual(manager.displayName(atPath: root.path), root.lastPathComponent)
        // A path that names nothing here is shown by its last component.
        XCTAssertEqual(manager.displayName(atPath: "/System/Applications/Utilities/Terminal.app"), "Terminal.app")
    }

    /// As LAD marks a staged copy and finds the mark again.
    func testAFileMarkedAsReceivedCarriesAMacsAttributeAndWindowsMark() throws {
        let copy = root.appendingPathComponent("Datasheet.pdf")
        XCTAssertTrue(manager.createFile(atPath: copy.path, contents: Data("%PDF-1.7".utf8), attributes: [.posixPermissions: 0o600]))
        XCTAssertNil(try copy.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties)

        var values = URLResourceValues()
        values.quarantineProperties = ["LSQuarantineAgentName": "LAD", "LSQuarantineType": "LSQuarantineTypeOtherDownload"]
        var marked = copy
        try marked.setResourceValues(values)
        try manager.setAttributes([.posixPermissions: 0o444], ofItemAtPath: copy.path)

        XCTAssertGreaterThan(getxattr(copy.path, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW), 0)
        var zone = [UInt8](repeating: 0, count: 256)
        let length = getxattr(copy.path, "Zone.Identifier", &zone, zone.count, 0, 0)
        XCTAssertEqual(String(decoding: zone.prefix(max(0, length)), as: UTF8.self), "[ZoneTransfer]\r\nZoneId=3\r\n")
        XCTAssertEqual((try manager.attributesOfItem(atPath: copy.path)[.posixPermissions] as? NSNumber)?.intValue, 0o444)
        XCTAssertEqual(try Data(contentsOf: copy), Data("%PDF-1.7".utf8))

        let read = try copy.resourceValues(forKeys: [.quarantinePropertiesKey, .contentTypeKey, .fileSizeKey])
        XCTAssertEqual(read.quarantineProperties?["LSQuarantineAgentName"] as? String, "LAD")
        XCTAssertEqual(read.quarantineProperties?["LSQuarantineType"] as? String, "LSQuarantineTypeOtherDownload")
        XCTAssertEqual(read.contentType, .pdf)
        XCTAssertEqual(read.fileSize, 8)
        XCTAssertEqual(Set(read.allValues.keys), [.quarantinePropertiesKey, .contentTypeKey, .fileSizeKey])
        XCTAssertEqual(read.allValues[.contentTypeKey] as? UTType, .pdf)
        XCTAssertNotNil(read.allValues[.quarantinePropertiesKey] as? [String: Any])

        // Values an app makes itself hold what it put in them.
        XCTAssertEqual(values.quarantineProperties?.count, 2)
        XCTAssertNil(URLResourceValues().quarantineProperties)
        XCTAssertTrue(URLResourceValues().allValues.isEmpty)

        // The quarantine is lifted by setting none.
        try manager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: copy.path)
        var lifted = URLResourceValues()
        lifted.quarantineProperties = nil
        try marked.setResourceValues(lifted)
        XCTAssertLessThan(getxattr(copy.path, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW), 0)
        XCTAssertNil(try copy.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties)
    }

    /// As LAD writes a copy dragged out of its library: never over anything,
    /// the user's to edit, and marked. None of it may fail on an ordinary
    /// file, or the drop is cancelled.
    func testACopyWrittenForADropIsTheUsersAndMarked() throws {
        let desktop = root.appendingPathComponent("Desktop", isDirectory: true)
        try manager.createDirectory(at: desktop, withIntermediateDirectories: true)
        let copy = desktop.appendingPathComponent("Driver_s spec.pdf")
        func write() throws {
            try Data("%PDF-1.7".utf8).write(to: copy, options: .withoutOverwriting)
            try manager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: copy.path)
            var values = URLResourceValues()
            values.quarantineProperties = ["LSQuarantineAgentName": "LAD", "LSQuarantineType": "LSQuarantineTypeOtherDownload"]
            var marked = copy
            try marked.setResourceValues(values)
        }
        try write()
        XCTAssertEqual((try manager.attributesOfItem(atPath: copy.path)[.posixPermissions] as? NSNumber)?.intValue, 0o644)
        XCTAssertGreaterThan(getxattr(copy.path, "com.apple.quarantine", nil, 0, 0, 0), 0)
        XCTAssertEqual(try Data(contentsOf: copy), Data("%PDF-1.7".utf8))
        // A second drop at the same place replaces nothing.
        XCTAssertThrowsError(try write())
        // The user's to edit.
        try Data("%PDF-1.7 edited".utf8).write(to: copy)
        XCTAssertEqual(try Data(contentsOf: copy), Data("%PDF-1.7 edited".utf8))
    }

    func testOtherResourceValuesAreSetAsBefore() throws {
        let file = root.appendingPathComponent("Dated.txt")
        try Data("x".utf8).write(to: file)
        var values = URLResourceValues()
        let date = Date(timeIntervalSince1970: 1_600_000_000)
        values.contentModificationDate = date
        var target = file
        try target.setResourceValues(values)
        XCTAssertEqual(try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, date)
        XCTAssertLessThan(getxattr(file.path, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW), 0)
    }
}
