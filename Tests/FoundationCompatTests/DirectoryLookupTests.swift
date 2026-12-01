import FoundationCompat
import WinSDK
import XCTest

/// The directory lookups in the file system's own spelling:
/// Sources/FoundationCompat/DirectoryLookups.swift.
///
/// Every path is under a folder the test makes. The lookup tests point `TMP`,
/// `TEMP` or `USERPROFILE` of this process at a differently spelled name of
/// that folder for the length of one call and put them back.
final class DirectoryLookupTests: XCTestCase {
    private let manager = FileManager.default
    /// The test's folder, as Windows' final path names it.
    private var folder: String!

    override func setUpWithError() throws {
        let made = manager.temporaryDirectory.appendingPathComponent("WSUDirectoryLookups-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: made, withIntermediateDirectories: false)
        folder = try finalPath(made.path)
    }

    override func tearDownWithError() throws {
        // A junction is removed as a directory; what it names is the test's too.
        try? manager.removeItem(atPath: folder)
        XCTAssertFalse(manager.fileExists(atPath: folder), "the test's folder could not be removed")
    }

    // MARK: Helpers of the test's own, independent of the code under test

    /// The path Windows reports for an open handle: the oracle for the disk's spelling.
    private func finalPath(_ path: String) throws -> String {
        let handle = path.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, 0, DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil, DWORD(OPEN_EXISTING),
                        DWORD(FILE_FLAG_BACKUP_SEMANTICS), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { throw XCTSkip("could not open \(path): \(GetLastError())") }
        defer { CloseHandle(handle) }
        var wide = [WCHAR](repeating: 0, count: 32_768)
        let length = GetFinalPathNameByHandleW(handle, &wide, DWORD(wide.count), DWORD(FILE_NAME_NORMALIZED | VOLUME_NAME_DOS))
        var text = String(decoding: wide[..<Int(length)], as: UTF16.self)
        if text.hasPrefix(#"\\?\"#) { text.removeFirst(4) }
        return text
    }

    /// The 8.3 name Windows has for an existing path, or nil if the volume makes none.
    private func shortName(_ path: String) -> String? {
        var wide = [WCHAR](repeating: 0, count: 32_768)
        let length = path.withCString(encodedAs: UTF16.self) { GetShortPathNameW($0, &wide, DWORD(wide.count)) }
        guard length > 0 else { return nil }
        let short = String(decoding: wide[..<Int(length)], as: UTF16.self)
        return short.contains("~") ? short : nil
    }

    private func makeFolder(_ relative: String) throws -> String {
        let path = folder + "\\" + relative
        try manager.createDirectory(atPath: path, withIntermediateDirectories: true)
        return path
    }

    /// A junction, which needs no privilege (as in DarwinTests' LinkTests).
    private func makeJunction(_ link: String, to target: String) throws {
        try manager.createDirectory(atPath: link, withIntermediateDirectories: false)
        let handle = link.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_WRITE), 0, nil, DWORD(OPEN_EXISTING),
                        DWORD(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { throw XCTSkip("could not open \(link): \(GetLastError())") }
        defer { CloseHandle(handle) }
        let substitute = Array((#"\??\"# + target).utf16), printed = Array(target.utf16)
        var names: [UInt16] = substitute + [0] + printed + [0]
        var buffer = [UInt8](repeating: 0, count: 16 + names.count * 2)
        buffer.withUnsafeMutableBytes { bytes in
            bytes.storeBytes(of: UInt32(0xA000_0003), toByteOffset: 0, as: UInt32.self)
            bytes.storeBytes(of: UInt16(8 + names.count * 2), toByteOffset: 4, as: UInt16.self)
            bytes.storeBytes(of: UInt16(0), toByteOffset: 8, as: UInt16.self)
            bytes.storeBytes(of: UInt16(substitute.count * 2), toByteOffset: 10, as: UInt16.self)
            bytes.storeBytes(of: UInt16(substitute.count * 2 + 2), toByteOffset: 12, as: UInt16.self)
            bytes.storeBytes(of: UInt16(printed.count * 2), toByteOffset: 14, as: UInt16.self)
            names.withUnsafeMutableBytes { bytes.baseAddress!.advanced(by: 16).copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        }
        var returned: DWORD = 0
        guard DeviceIoControl(handle, 0x0009_00A4, &buffer, DWORD(buffer.count), nil, 0, &returned, nil) else {
            throw XCTSkip("this volume refused a junction: error \(GetLastError())")
        }
    }

    /// Runs `body` with environment variables of this process set, then puts them back.
    private func with<T>(_ values: [String: String], _ body: () throws -> T) rethrows -> T {
        func set(_ name: String, _ value: String?) {
            _ = name.withCString(encodedAs: UTF16.self) { key in
                if let value { return value.withCString(encodedAs: UTF16.self) { SetEnvironmentVariableW(key, $0) } }
                return SetEnvironmentVariableW(key, nil)
            }
        }
        let saved = values.keys.map { ($0, ProcessInfo.processInfo.environment[$0]) }
        defer { for (name, value) in saved { set(name, value) } }
        for (name, value) in values { set(name, value) }
        return try body()
    }

    /// A spelling of `path` that is not the disk's: its 8.3 name if it has one, or else upper case.
    private func otherSpelling(of path: String) -> String {
        shortName(path) ?? path.uppercased()
    }

    // MARK: The spelling

    func testShortNamesBecomeTheirLongNames() throws {
        let long = try makeFolder("A Long Folder Name\\Inner Folder With Spaces")
        guard let short = shortName(long) else { throw XCTSkip("this volume makes no 8.3 names") }
        XCTAssertNotEqual(short, long)
        XCTAssertEqual(_wsuCanonicalSpelling(ofPath: short), long)
        XCTAssertEqual(_wsuCanonicalSpelling(ofPath: short + "\\"), long + "\\")
    }

    func testCaseAndTheDriveLetterAreTheDisks() throws {
        let path = try makeFolder("Mixed Case\\Deeper")
        let lowerDrive = path.prefix(1).lowercased() + path.dropFirst()
        for spelling in [path.uppercased(), path.lowercased(), lowerDrive, path.replacingOccurrences(of: "\\", with: "/")] {
            XCTAssertEqual(_wsuCanonicalSpelling(ofPath: spelling), path, spelling)
        }
        XCTAssertEqual(_wsuCanonicalSpelling(ofPath: path), path)
        XCTAssertEqual(_wsuCanonicalSpelling(ofPath: "c:\\"), "C:\\")
        XCTAssertEqual(_wsuCanonicalSpelling(ofPath: "c:/"), "C:\\")
    }

    func testAJunctionIsKeptNotFollowed() throws {
        let target = try makeFolder("Target Folder")
        try manager.createDirectory(atPath: target + "\\Inner", withIntermediateDirectories: false)
        let link = folder + "\\Through Here"
        try makeJunction(link, to: target)
        XCTAssertEqual(try finalPath(link + "\\Inner"), target + "\\Inner")
        XCTAssertEqual(_wsuCanonicalSpelling(ofPath: (link + "\\inner").uppercased()), link + "\\Inner")
    }

    func testWhatDoesNotExistIsKeptAsWritten() throws {
        let path = try makeFolder("Present")
        XCTAssertEqual(_wsuCanonicalSpelling(ofPath: path.uppercased() + "\\missing Part\\MORE\\"), path + "\\missing Part\\MORE\\")
        // A wildcard and a dot component are not names to look up.
        XCTAssertEqual(_wsuCanonicalSpelling(ofPath: path.uppercased() + "\\*"), path + "\\*")
        XCTAssertEqual(_wsuCanonicalSpelling(ofPath: path.uppercased() + "\\..\\PRESENT"), path + "\\..\\PRESENT")
    }

    func testOtherFormsAreLeftAlone() {
        for path in ["relative\\Path", "relative/Path", "c:relative", "c:", "", #"\\?\c:\windows"#, #"\\.\pipe\lad-start"#, #"\\x"#] {
            XCTAssertEqual(_wsuCanonicalSpelling(ofPath: path), path, path)
        }
    }

    // MARK: The lookups

    func testTheTemporaryDirectoryIsTheDisksSpelling() throws {
        let real = try makeFolder("Temporary Folder For Lookups")
        let spelled = otherSpelling(of: real)
        try with(["TMP": spelled, "TEMP": spelled]) {
            // What Windows Foundation gives: the variable's spelling.
            XCTAssertEqual(manager.temporaryDirectory.path, URL(fileURLWithPath: spelled).path)
            XCTAssertEqual(manager._wsuTemporaryDirectory.path, URL(fileURLWithPath: real).path)
            XCTAssertTrue(manager._wsuTemporaryDirectory.hasDirectoryPath)
            // In a Mac app's form, with the trailing slash a Mac's has (PathForm.swift).
            XCTAssertEqual(_wsuNSTemporaryDirectory(), _wsuMacPath(real + "\\"))
            // Caches are the temporary directory on Windows.
            let caches = try XCTUnwrap(manager._wsuURLs(for: .cachesDirectory, in: .userDomainMask).first)
            XCTAssertEqual(caches.path, URL(fileURLWithPath: real).path)
            let found = try manager._wsuURL(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
            XCTAssertEqual(found.path, URL(fileURLWithPath: real).path)
        }
    }

    func testUserDirectoriesAreTheDisksSpelling() throws {
        let profile = try makeFolder("Profile Folder")
        for inside in ["AppData\\Local", "AppData\\Roaming", "Documents", "Desktop", "Downloads"] {
            _ = try makeFolder("Profile Folder\\" + inside)
        }
        let spelled = otherSpelling(of: profile)
        try with(["USERPROFILE": spelled]) {
            let given = try XCTUnwrap(manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first)
            guard given.path.lowercased().hasPrefix(URL(fileURLWithPath: spelled).path.lowercased()) else {
                throw XCTSkip("Foundation did not take Application Support from USERPROFILE: \(given.path)")
            }
            XCTAssertNotEqual(given.path, URL(fileURLWithPath: profile + "\\AppData\\Local").path)
            for (directory, inside) in [(FileManager.SearchPathDirectory.applicationSupportDirectory, "AppData\\Local"),
                                        (.documentDirectory, "Documents"), (.desktopDirectory, "Desktop"), (.downloadsDirectory, "Downloads")] {
                let found = try XCTUnwrap(manager._wsuURLs(for: directory, in: .userDomainMask).first, inside)
                XCTAssertEqual(found.path, URL(fileURLWithPath: profile + "\\" + inside).path)
            }
            let support = try manager._wsuURL(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
            XCTAssertEqual(support.path, URL(fileURLWithPath: profile + "\\AppData\\Local").path)
        }
    }

    func testTheHomeDirectoryIsTheDisksSpelling() throws {
        // Windows Foundation takes the home directory from the user's profile, whatever HOME or
        // USERPROFILE say; it is in the disk's spelling unless the profile's record is not.
        let given = manager.homeDirectoryForCurrentUser.path
        let expected = URL(fileURLWithPath: _wsuCanonicalSpelling(ofPath: given)).path
        XCTAssertEqual(manager._wsuHomeDirectoryForCurrentUser.path, expected)
        XCTAssertEqual(URL(fileURLWithPath: _wsuNSHomeDirectory()).path, expected)
        XCTAssertEqual(_wsuNSHomeDirectory(), _wsuMacPath(_wsuCanonicalSpelling(ofPath: NSHomeDirectory())))
        if (try? finalPath(given)).map({ URL(fileURLWithPath: $0).path }) == expected {
            XCTAssertEqual(manager._wsuHomeDirectoryForCurrentUser.path, try URL(fileURLWithPath: finalPath(given)).path)
        }
    }
}
