// Launching, as source written for macOS does it: Docs/process-and-sandbox.md.
// This file is compiled the way an app is, with the standard overlay in its
// module, so `Process`, `ProcessInfo.environment` and the `FileManager`
// members below are the pinned ones.

import Darwin
import Foundation
import FoundationCompat
import XCTest

final class LaunchPinsTests: XCTestCase {
    /// A Mac app finds a tool by splitting `PATH` on colons and looking in
    /// each directory, the way LAD looks for Codex.
    private func find(_ name: String) -> URL? {
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        for directory in path.split(separator: ":").map(String.init) where (directory as NSString).isAbsolutePath {
            let binary = URL(fileURLWithPath: directory, isDirectory: true).standardizedFileURL.appendingPathComponent(name)
            var isDirectory = ObjCBool(false)
            if FileManager.default.fileExists(atPath: binary.path, isDirectory: &isDirectory), !isDirectory.boolValue,
               FileManager.default.isExecutableFile(atPath: binary.path) {
                return binary
            }
        }
        return nil
    }

    func testPathIsShownInPOSIXFormAndSearchable() throws {
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["PATH"])
        XCTAssertFalse(path.contains(";"))
        XCTAssertFalse(path.contains("\\"))
        XCTAssertTrue(path.split(separator: ":").allSatisfy { $0.hasPrefix("/") }, path)
        // Windows has `tar.exe` in its system directory; the app asks for `tar`.
        let tar = try XCTUnwrap(find("tar"), "tar was not found in \(path)")
        XCTAssertEqual(tar.lastPathComponent, "tar")
        XCTAssertNil(find("no-such-tool-anywhere"))
    }

    func testProcessIsTheShimsWhereverItIsNamed() throws {
        // As a type and as a call: both must be the shim's.
        let process: Process = Process()
        XCTAssertTrue(type(of: process) == FoundationCompat.Process.self)
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        process.arguments = ["--version"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: process.executableURL!.path))
        try process.run()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertEqual(process.terminationReason, Process.TerminationReason.exit)
        XCTAssertTrue(text.lowercased().contains("tar"), text)
    }

    func testAToolFoundThroughThePathRuns() throws {
        let tar = try XCTUnwrap(find("tar"))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tar.path)
        process.arguments = ["--version"]
        process.environment = ["PATH": "/usr/bin:/bin"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }

    func testMacSystemPathsAnswerAsOnAMacWithoutTheTool() {
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: "/usr/bin/tar"))
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: "/usr/bin/sandbox-exec"))
        XCTAssertFalse(FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/codex"))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/codex")
        XCTAssertThrowsError(try process.run())
    }

    func testPathsInPOSIXFormWorkInThePinnedFileManagerMembers() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("WSULaunchPins-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let posix = _wsuPOSIXPath(folder.path)
        XCTAssertTrue(posix.hasPrefix("/"))
        try FileManager.default.createDirectory(atPath: posix, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertTrue(FileManager.default.createFile(atPath: posix + "/file", contents: Data("x".utf8), attributes: [.posixPermissions: 0o600]))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: posix + "/file")[.posixPermissions] as? Int, 0o600)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: posix + "/file")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: folder.path + "/file")[.posixPermissions] as? Int, 0o700)
        XCTAssertTrue(FileManager.default.fileExists(atPath: posix + "/file"))
    }
}
