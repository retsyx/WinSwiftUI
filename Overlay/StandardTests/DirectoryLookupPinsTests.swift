// The directory lookups, as Mac code uses them: compiled with the standard
// overlay in the module, so `temporaryDirectory`, `urls(for:in:)` and the
// rest are the pinned ones. See Sources/FoundationCompat/DirectoryLookups.swift.
//
// The test points TMP, TEMP and USERPROFILE of its own process at a
// differently spelled name of a folder it made, and puts them back.

import Darwin
import Foundation
import FoundationCompat
import XCTest

final class DirectoryLookupPinsTests: XCTestCase {
    private let manager = FileManager.default
    private var folder: URL!

    override func setUpWithError() throws {
        folder = manager.temporaryDirectory.appendingPathComponent("WSULookupPins-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try? manager.removeItem(at: folder)
        XCTAssertFalse(manager.fileExists(atPath: folder.path), "the test's folder could not be removed")
    }

    /// A directory as LAD makes it canonical before it compares paths: `realpath`.
    private struct Unresolved: Error { let path: String }

    private func canonical(_ url: URL) throws -> String {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard Darwin.realpath(url.path, &buffer) != nil else { throw Unresolved(path: url.path) }
        return URL(fileURLWithPath: String(cString: buffer), isDirectory: true).path
    }

    /// Runs `body` with environment variables set, as a Mac program sets them, then puts them back.
    private func with<T>(_ values: [String: String], _ body: () throws -> T) rethrows -> T {
        let saved = values.keys.map { ($0, runtimeValue(of: $0)) }
        defer {
            for (name, value) in saved {
                if let value { setenv(name, value, 1) } else { unsetenv(name) }
            }
        }
        for (name, value) in values { setenv(name, value, 1) }
        return try body()
    }

    /// The value in the C runtime's table, which `getenv` reads.
    private func runtimeValue(of name: String) -> String? {
        var value: UnsafeMutablePointer<CChar>?
        var length = 0
        guard _dupenv_s(&value, &length, name) == 0, let value else { return nil }
        defer { free(value) }
        return String(cString: value)
    }

    /// The folder's path written as Windows writes it, in upper case: a spelling that is not the disk's.
    /// The variables it goes into are read by Windows, so it is in Windows' form, not the Mac form
    /// `path` gives in an app (Docs/path-form.md).
    private func shouted(_ path: String) -> String {
        _wsuWin32Path(path).replacingOccurrences(of: "/", with: "\\").uppercased()
    }

    func testABuildFolderUnderTheTemporaryDirectoryStillStartsWithIt() throws {
        let real = try canonical(folder)
        try with(["TMP": shouted(real), "TEMP": shouted(real)]) {
            let temporary = manager.temporaryDirectory
            XCTAssertEqual(temporary.path, real)
            XCTAssertEqual(NSTemporaryDirectory(), real + "/")
            // LAD's build folder: made in the temporary directory, then resolved, then compared as text.
            let scratch = temporary.appendingPathComponent("LAD-build-\(UUID().uuidString)", isDirectory: true)
            try manager.createDirectory(at: scratch, withIntermediateDirectories: false)
            XCTAssertEqual(try canonical(scratch), scratch.path)
            XCTAssertEqual(manager.urls(for: .cachesDirectory, in: .userDomainMask).first?.path, real)
        }
    }

    func testAnInstallationUnderApplicationSupportStillStartsWithIt() throws {
        let profile = folder.appendingPathComponent("Profile Folder", isDirectory: true)
        try manager.createDirectory(at: profile.appendingPathComponent("AppData/Local"), withIntermediateDirectories: true)
        let real = try canonical(profile)
        try with(["USERPROFILE": shouted(real)]) {
            let support = try XCTUnwrap(manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first)
            guard support.path.lowercased().hasPrefix(real.lowercased()) else {
                throw XCTSkip("Foundation did not take Application Support from USERPROFILE: \(support.path)")
            }
            XCTAssertEqual(support.path, real + "/AppData/Local")
            XCTAssertEqual(try manager.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false).path,
                           support.path)
            // LAD's runtime installer: the root is resolved, and the interpreter's path must start with the lookup's.
            let root = support.appendingPathComponent("LAD/Runtimes", isDirectory: true)
            try manager.createDirectory(at: root, withIntermediateDirectories: true)
            let python = URL(fileURLWithPath: try canonical(root), isDirectory: true)
                .appendingPathComponent("cpython-test/venv/bin/python").path
            XCTAssertEqual(python, root.appendingPathComponent("cpython-test/venv/bin/python").path)
            XCTAssertTrue(python.hasPrefix(support.path))
        }
    }

    func testTheHomeDirectoryLookupsArePinned() {
        XCTAssertEqual(manager.homeDirectoryForCurrentUser, manager._wsuHomeDirectoryForCurrentUser)
        XCTAssertEqual(NSHomeDirectory(), _wsuNSHomeDirectory())
        XCTAssertEqual(manager.temporaryDirectory, manager._wsuTemporaryDirectory)
        XCTAssertEqual(NSTemporaryDirectory(), _wsuNSTemporaryDirectory())
    }
}
