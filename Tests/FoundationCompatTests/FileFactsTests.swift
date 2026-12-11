import FoundationCompat
import WSUUniformTypeIdentifiers
import XCTest

/// What a file is, as a Mac says it: `Sources/FoundationCompat/FileFacts.swift`
/// and `Quarantine.swift`. Every test works in a folder of its own in the
/// temporary directory and removes it.
final class FileFactsTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("wsu-file-facts-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        // A read-only file is removed like any other, as on a Mac.
        if let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) {
            for case let url as URL in enumerator { try? FileManager.default._wsuSetAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path) }
        }
        try? FileManager.default.removeItem(at: root)
    }

    private func file(_ name: String, _ text: String = "contents") throws -> URL {
        let url = root.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func folder(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func attribute(_ name: String, of url: URL) -> String? {
        let size = getxattr(url.path, name, nil, 0, 0, 0)
        guard size >= 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        let read = getxattr(url.path, name, &bytes, size, 0, 0)
        return read >= 0 ? String(decoding: bytes.prefix(read), as: UTF8.self) : nil
    }

    // MARK: Content types

    func testAFilesContentTypeIsItsExtensions() throws {
        let cases: [(String, UTType)] = [("Notes.txt", .plainText), ("Datasheet.PDF", .pdf), ("Photo.jpeg", .jpeg),
                                         ("Script.py", .pythonScript), ("Setup.exe", .exe)]
        for (name, expected) in cases {
            let values = try file(name)._wsuResourceValues(forKeys: [.contentTypeKey])
            XCTAssertEqual(values.contentType, expected, name)
        }
        // An extension nothing declares gets the type made up for it, the
        // same one `UTType(filenameExtension:)` gives.
        let unknown = try file("Part.zzqx")._wsuResourceValues(forKeys: [.contentTypeKey]).contentType
        XCTAssertEqual(unknown, UTType(filenameExtension: "zzqx"))
        XCTAssertEqual(unknown?.isDynamic, true)
        XCTAssertEqual(unknown?.conforms(to: .data), true)
        XCTAssertEqual(try file("README")._wsuResourceValues(forKeys: [.contentTypeKey]).contentType, .data)
    }

    func testAFileWithoutAnExtensionThatMayBeExecutedIsAUnixExecutable() throws {
        let tool = try file("tool")
        try FileManager.default._wsuSetAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        XCTAssertEqual(try tool._wsuResourceValues(forKeys: [.contentTypeKey]).contentType, .unixExecutable)
    }

    func testADirectoryIsAFolderUnlessItsExtensionIsAPackages() throws {
        XCTAssertEqual(try folder("Drawings")._wsuResourceValues(forKeys: [.contentTypeKey]).contentType, .folder)
        // A folder is no document, whatever its name ends in.
        let named = try folder("Folder.txt")._wsuResourceValues(forKeys: [.contentTypeKey, .isPackageKey, .isApplicationKey, .isRegularFileKey])
        XCTAssertEqual(named.contentType, .folder)
        XCTAssertEqual(named.isPackage, false, "Windows Foundation calls every folder with a dot in its name a package")
        XCTAssertEqual(named._wsuIsApplication, false)
        XCTAssertEqual(named.isRegularFile, false)
        let versioned = try folder("v1.2 drawings")._wsuResourceValues(forKeys: [.isPackageKey])
        XCTAssertEqual(versioned.isPackage, false)

        let application = try folder("Viewer.app")._wsuResourceValues(forKeys: [.contentTypeKey, .isPackageKey, .isApplicationKey, .isDirectoryKey])
        XCTAssertEqual(application.contentType, .applicationBundle)
        XCTAssertEqual(application.isPackage, true)
        XCTAssertEqual(application._wsuIsApplication, true)
        XCTAssertEqual(application.isDirectory, true)
        let document = try folder("Report.rtfd")._wsuResourceValues(forKeys: [.contentTypeKey, .isPackageKey, .isApplicationKey])
        XCTAssertEqual(document.contentType, .rtfd)
        XCTAssertEqual(document.isPackage, true)
        XCTAssertEqual(document._wsuIsApplication, false)
    }

    func testAFileIsNeitherAPackageNorAnApplication() throws {
        for name in ["Notes.txt", "Viewer.app", "Setup.exe"] {
            let values = try file(name)._wsuResourceValues(forKeys: [.isPackageKey, .isApplicationKey, .isRegularFileKey])
            XCTAssertEqual(values.isPackage, false, name)
            XCTAssertEqual(values._wsuIsApplication, false, name)
            XCTAssertEqual(values.isRegularFile, true, name)
        }
    }

    func testOnlyWhatWasAskedForIsAnswered() throws {
        let url = try file("Notes.txt")
        let values = try url._wsuResourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        XCTAssertNil(values.contentType)
        XCTAssertNil(values.quarantineProperties, "values that carry nothing of this layer's are Foundation's own")
        XCTAssertEqual(values.fileSize, 8)
        let asked = try url._wsuResourceValues(forKeys: [.contentTypeKey, .fileSizeKey])
        XCTAssertEqual(asked.fileSize, 8)
        XCTAssertNil(asked._wsuIsExecutable)
        XCTAssertNil(asked._wsuQuarantineProperties)
        XCTAssertEqual(asked._wsuAllValues[.contentTypeKey] as? UTType, .plainText)
        XCTAssertNil(asked._wsuAllValues[.quarantinePropertiesKey])
        XCTAssertEqual(Set(asked._wsuAllValues.keys), [.contentTypeKey, .fileSizeKey])
    }

    func testAMissingItemHasNoAnswers() {
        let missing = root.appendingPathComponent("Missing.txt")
        XCTAssertThrowsError(try missing._wsuResourceValues(forKeys: [.contentTypeKey])) { error in
            XCTAssertEqual((error as? CocoaError)?.code, .fileReadNoSuchFile)
        }
    }

    // MARK: Permissions

    func testAFileMayBeExecutedOnceItsModeSaysSo() throws {
        let url = try file("Notes.txt")
        XCTAssertEqual(try url._wsuResourceValues(forKeys: [.isExecutableKey])._wsuIsExecutable, false, "a new file is no program")
        try FileManager.default._wsuSetAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        XCTAssertEqual(try url._wsuResourceValues(forKeys: [.isExecutableKey])._wsuIsExecutable, true)
        try FileManager.default._wsuSetAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        XCTAssertEqual(try url._wsuResourceValues(forKeys: [.isExecutableKey])._wsuIsExecutable, false)
        try FileManager.default._wsuSetAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
        XCTAssertEqual(try url._wsuResourceValues(forKeys: [.isExecutableKey])._wsuIsExecutable, false)
        // A directory the user may search.
        XCTAssertEqual(try folder("Drawings")._wsuResourceValues(forKeys: [.isExecutableKey])._wsuIsExecutable, true)
    }

    /// LAD stages a document as a read-only file in a private folder, hands
    /// out a copy the user may edit, and reads each mode back.
    func testAModeReadsBackAsItWasSet() throws {
        let manager = FileManager.default
        let privateFolder = root.appendingPathComponent("Private", isDirectory: true)
        try manager._wsuCreateDirectory(at: privateFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for (place, directory) in [("a private folder", privateFolder), ("an ordinary folder", try folder("Shared"))] {
            for mode in [0o444, 0o644, 0o755, 0o600] {
                let url = directory.appendingPathComponent("mode-\(String(mode, radix: 8)).txt")
                XCTAssertTrue(manager._wsuCreateFile(atPath: url.path, contents: Data("x".utf8), attributes: [.posixPermissions: 0o600]))
                try manager._wsuSetAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
                let read = (try manager._wsuAttributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue
                XCTAssertEqual(read.map { String($0, radix: 8) }, String(mode, radix: 8), "in \(place)")
            }
        }
    }

    func testWritingWithoutOverwritingRefusesWhatIsThere() throws {
        let url = try file("Notes.txt", "first")
        XCTAssertThrowsError(try Data("second".utf8).write(to: url, options: .withoutOverwriting)) { error in
            XCTAssertEqual((error as? CocoaError)?.code, .fileWriteFileExists)
        }
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "first")
        let fresh = root.appendingPathComponent("Fresh.txt")
        try Data("new".utf8).write(to: fresh, options: .withoutOverwriting)
        XCTAssertEqual(try String(contentsOf: fresh, encoding: .utf8), "new")
        XCTAssertThrowsError(try Data("x".utf8).write(to: try folder("Taken"), options: .withoutOverwriting))
    }

    // MARK: Quarantine

    func testMarkingAFileAsReceivedWritesWindowsMarkAndAMacs() throws {
        let url = try file("Datasheet.pdf")
        XCTAssertNil(try url._wsuResourceValues(forKeys: [.quarantinePropertiesKey])._wsuQuarantineProperties)
        XCTAssertLessThan(getxattr(url.path, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW), 0)

        var values = URLResourceValues()
        values._wsuQuarantineProperties = ["LSQuarantineAgentName": "LAD", "LSQuarantineType": "LSQuarantineTypeOtherDownload"]
        var marked = url
        let before = Date()
        try marked._wsuSetResourceValues(values)

        // Windows' own mark: the Internet zone.
        XCTAssertEqual(attribute("Zone.Identifier", of: url), "[ZoneTransfer]\r\nZoneId=3\r\n")
        // A Mac's: flags, the time in hexadecimal seconds, the agent, an identifier.
        let mac = try XCTUnwrap(attribute("com.apple.quarantine", of: url))
        let fields = mac.split(separator: ";", omittingEmptySubsequences: false)
        XCTAssertEqual(fields.count, 4, mac)
        XCTAssertEqual(fields[0], "0081")
        let seconds = try XCTUnwrap(UInt64(fields[1], radix: 16))
        XCTAssertEqual(Double(seconds), before.timeIntervalSince1970, accuracy: 5)
        XCTAssertEqual(fields[2], "LAD")
        XCTAssertNotNil(UUID(uuidString: String(fields[3])))
        XCTAssertGreaterThan(getxattr(url.path, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW), 0)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "contents", "the file's own contents are untouched")

        let read = try XCTUnwrap(try url._wsuResourceValues(forKeys: [.quarantinePropertiesKey])._wsuQuarantineProperties)
        XCTAssertEqual(read["LSQuarantineAgentName"] as? String, "LAD")
        XCTAssertEqual(read["LSQuarantineType"] as? String, "LSQuarantineTypeOtherDownload")
        XCTAssertEqual((read["LSQuarantineTimeStamp"] as? Date)?.timeIntervalSince1970, Double(seconds))
        XCTAssertNil(read["LSQuarantineDataURL"])
    }

    func testTheURLsAreKeptWhereWindowsKeepsThem() throws {
        let url = try file("Download.pdf")
        var values = URLResourceValues()
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        values._wsuQuarantineProperties = [
            "LSQuarantineAgentName": "Web; Browser\n", "LSQuarantineTimeStamp": stamp, "LSQuarantineType": "LSQuarantineTypeWebDownload",
            "LSQuarantineDataURL": URL(string: "https://example.com/files/Download.pdf")!,
            "LSQuarantineOriginURL": "https://example.com/page",
        ]
        var marked = url
        try marked._wsuSetResourceValues(values)
        XCTAssertEqual(attribute("Zone.Identifier", of: url),
                       "[ZoneTransfer]\r\nZoneId=3\r\nReferrerUrl=https://example.com/page\r\nHostUrl=https://example.com/files/Download.pdf\r\n")
        XCTAssertEqual(attribute("com.apple.quarantine", of: url)?.hasPrefix("0081;6553f100;Web_ Browser_;"), true)
        let read = try XCTUnwrap(try url._wsuResourceValues(forKeys: [.quarantinePropertiesKey, .isRegularFileKey])._wsuQuarantineProperties)
        XCTAssertEqual(read["LSQuarantineDataURL"] as? URL, URL(string: "https://example.com/files/Download.pdf"))
        XCTAssertEqual(read["LSQuarantineOriginURL"] as? URL, URL(string: "https://example.com/page"))
        XCTAssertEqual(read["LSQuarantineType"] as? String, "LSQuarantineTypeWebDownload")
        XCTAssertEqual(read["LSQuarantineTimeStamp"] as? Date, stamp)
    }

    func testAFileWindowsMarkedItselfReadsAsReceived() throws {
        let url = try file("FromABrowser.pdf")
        let zone = Array("[ZoneTransfer]\r\nZoneId=3\r\nHostUrl=https://example.com/a.pdf\r\n".utf8)
        XCTAssertEqual(setxattr(url.path, "Zone.Identifier", zone, zone.count, 0, 0), 0)
        let read = try XCTUnwrap(try url._wsuResourceValues(forKeys: [.quarantinePropertiesKey])._wsuQuarantineProperties)
        XCTAssertEqual(read["LSQuarantineType"] as? String, "LSQuarantineTypeWebDownload")
        XCTAssertEqual(read["LSQuarantineDataURL"] as? URL, URL(string: "https://example.com/a.pdf"))
        XCTAssertNil(read["LSQuarantineAgentName"])

        // A file from the local intranet is not held back.
        let local = try file("FromTheIntranet.pdf")
        let intranet = Array("[ZoneTransfer]\r\nZoneId=1\r\n".utf8)
        XCTAssertEqual(setxattr(local.path, "Zone.Identifier", intranet, intranet.count, 0, 0), 0)
        XCTAssertNil(try local._wsuResourceValues(forKeys: [.quarantinePropertiesKey])._wsuQuarantineProperties)
    }

    func testSettingNoPropertiesRemovesTheMarks() throws {
        let url = try file("Notes.txt")
        var values = URLResourceValues()
        values._wsuQuarantineProperties = ["LSQuarantineAgentName": "LAD"]
        var marked = url
        try marked._wsuSetResourceValues(values)
        XCTAssertNotNil(attribute("Zone.Identifier", of: url))

        var removal = URLResourceValues()
        removal._wsuQuarantineProperties = nil
        try marked._wsuSetResourceValues(removal)
        XCTAssertNil(attribute("Zone.Identifier", of: url))
        XCTAssertNil(attribute("com.apple.quarantine", of: url))
        XCTAssertNil(try url._wsuResourceValues(forKeys: [.quarantinePropertiesKey])._wsuQuarantineProperties)
        // Removing what is not there is no failure, and values that say
        // nothing of quarantine leave it alone.
        try marked._wsuSetResourceValues(removal)
        try marked._wsuSetResourceValues(values)
        try marked._wsuSetResourceValues(URLResourceValues())
        XCTAssertNotNil(attribute("com.apple.quarantine", of: url))
    }

    func testPropertiesSetThroughFoundationsOwnMemberCount() throws {
        let url = try file("Notes.txt")
        var values = URLResourceValues()
        values.quarantineProperties = ["LSQuarantineAgentName": "Other"]
        var marked = url
        try marked._wsuSetResourceValues(values)
        XCTAssertEqual(attribute("com.apple.quarantine", of: url)?.contains(";Other;"), true)
    }

    func testMarkingFailsWhereTheFileCannotBeWritten() throws {
        var missing = root.appendingPathComponent("Missing.txt")
        var values = URLResourceValues()
        values._wsuQuarantineProperties = ["LSQuarantineAgentName": "LAD"]
        XCTAssertThrowsError(try missing._wsuSetResourceValues(values)) { error in
            XCTAssertEqual((error as? CocoaError)?.code, .fileNoSuchFile)
        }
        var readOnly = try file("ReadOnly.txt")
        try FileManager.default._wsuSetAttributes([.posixPermissions: 0o444], ofItemAtPath: readOnly.path)
        XCTAssertThrowsError(try readOnly._wsuSetResourceValues(values)) { error in
            XCTAssertEqual((error as? CocoaError)?.code, .fileWriteNoPermission)
        }
    }

    /// As LAD stages a document: written private, marked, made read-only,
    /// moved into place, and found again by its mode and its mark.
    func testAMarkedReadOnlyCopyKeepsItsMarkWhenMovedIntoPlace() throws {
        let manager = FileManager.default
        let folder = root.appendingPathComponent("LAD Library", isDirectory: true)
        try manager._wsuCreateDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let temporary = folder.appendingPathComponent(".\(UUID().uuidString)"), final = folder.appendingPathComponent("Datasheet.pdf")
        XCTAssertTrue(manager._wsuCreateFile(atPath: temporary.path, contents: Data("%PDF-1.7".utf8), attributes: [.posixPermissions: 0o600]))
        var values = URLResourceValues()
        values._wsuQuarantineProperties = ["LSQuarantineAgentName": "LAD", "LSQuarantineType": "LSQuarantineTypeOtherDownload"]
        var marked = temporary
        try marked._wsuSetResourceValues(values)
        try manager._wsuSetAttributes([.posixPermissions: 0o444], ofItemAtPath: temporary.path)
        try manager._wsuMoveItem(at: temporary, to: final)

        XCTAssertEqual((try manager._wsuAttributesOfItem(atPath: final.path)[.posixPermissions] as? NSNumber)?.intValue, 0o444)
        XCTAssertGreaterThan(getxattr(final.path, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW), 0)
        let facts = try final._wsuResourceValues(forKeys: [.contentTypeKey, .isRegularFileKey, .isSymbolicLinkKey, .isExecutableKey,
                                                            .isApplicationKey, .isPackageKey])
        XCTAssertEqual(facts.contentType, .pdf)
        XCTAssertEqual(facts.isRegularFile, true)
        XCTAssertEqual(facts.isSymbolicLink, false)
        XCTAssertEqual(facts._wsuIsExecutable, false)
        XCTAssertEqual(facts._wsuIsApplication, false)
        XCTAssertEqual(facts.isPackage, false)
        XCTAssertEqual(try Data(contentsOf: final), Data("%PDF-1.7".utf8))
        // The mark can be taken away, as a test of LAD's does, and the copy replaced.
        XCTAssertEqual(removexattr(final.path, "com.apple.quarantine", 0), -1, "a read-only file's attributes cannot be changed")
        try manager._wsuRemoveItem(at: final)
        XCTAssertFalse(manager.fileExists(atPath: final.path))
    }

    // MARK: Names

    func testAnApplicationIsShownWithoutItsExtension() throws {
        let manager = FileManager.default
        XCTAssertEqual(manager._wsuDisplayName(atPath: try folder("Notes Viewer.app").path), "Notes Viewer")
        XCTAssertEqual(manager._wsuDisplayName(atPath: try folder("Upper.APP").path), "Upper")
        XCTAssertEqual(manager._wsuDisplayName(atPath: try file("Notes.txt").path), "Notes.txt")
        XCTAssertEqual(manager._wsuDisplayName(atPath: try folder("Drawings.v2").path), "Drawings.v2")
        // What is not there is named as it was given.
        XCTAssertEqual(manager._wsuDisplayName(atPath: "/System/Applications/TextEdit.app"), "TextEdit.app")
        XCTAssertEqual(manager._wsuDisplayName(atPath: try file("NotAFolder.app").path), "NotAFolder.app")
    }
}
