import Foundation
import WinSDK
@testable import WSUBridgePlatform
import WSUPlatform
import XCTest

/// Programs that run, and the platform's own window. The only programs and
/// windows here are the test's: this program, another run of it, and a hidden
/// window. Nothing is activated.
final class WindowsProgramsTests: XCTestCase {
    private static let role = "WSU_WINDOWS_PROGRAMS_TEST_FOLDER"

    private func wait(_ seconds: Double = 60, until isSo: () -> Bool) -> Bool {
        let end = Date(timeIntervalSinceNow: seconds)
        while !isSo(), Date() < end { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
        return isSo()
    }

    func testThisProgramIsFoundByItsIdentifier() throws {
        let identifier = ProcessInfo.processInfo.processIdentifier
        let program = try XCTUnwrap(WindowsPrograms.program(identifier))
        XCTAssertEqual(program.processIdentifier, identifier)
        XCTAssertEqual(program.executablePath.lowercased(), try XCTUnwrap(Bundle.main.executablePath).replacingOccurrences(of: "/", with: "\\").lowercased())
        XCTAssertTrue(program.executablePath.contains(program.name))
        XCTAssertLessThan(program.launchDate, Date())
        XCTAssertEqual(WindowsPrograms.program(identifier), program)
        XCTAssertNil(WindowsPrograms.program(0))
        XCTAssertNil(WindowsPrograms.program(-1))
        XCTAssertNil(WindowsPrograms.frontWindow(of: identifier), "it has no window")
        XCTAssertFalse(WindowsPrograms.isActive(identifier))
    }

    /// Not a test: what the other run of this program does. It says what it
    /// was started with, and ends when it is told to.
    func testBeingTheOtherProgram() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment[Self.role] else { return }
        let folder = URL(fileURLWithPath: path)
        let facts = ["arguments": Array(CommandLine.arguments.dropFirst()), "inherited": [environment["WSU_INHERITED"] ?? ""]]
        try JSONEncoder().encode(facts).write(to: folder.appendingPathComponent("facts"), options: .atomic)
        // Until it is told to stop, or the test has gone and its folder with it.
        let end = Date(timeIntervalSinceNow: 60), files = FileManager.default
        while files.fileExists(atPath: folder.path), !files.fileExists(atPath: folder.appendingPathComponent("stop").path), Date() < end { Sleep(10) }
        exit(0)
    }

    func testAnotherRunOfAProgram() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("wsu-programs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let own = try XCTUnwrap(WindowsPrograms.program(ProcessInfo.processInfo.processIdentifier))
        // What this process sets for itself goes to the other too.
        XCTAssertTrue("WSU_INHERITED".withCString(encodedAs: UTF16.self) { name in
            "yes".withCString(encodedAs: UTF16.self) { SetEnvironmentVariableW(name, $0) }
        })
        let arguments = ["WSUBridgePlatformTests.WindowsProgramsTests/testBeingTheOtherProgram"]
        let launch = try XCTUnwrap(WindowsPrograms.start(own.executablePath, arguments: arguments, environment: [Self.role: folder.path]))
        let identifier = try XCTUnwrap(launch.processIdentifier)

        let program = try XCTUnwrap(WindowsPrograms.program(identifier))
        XCTAssertEqual(program.executablePath, own.executablePath)
        XCTAssertGreaterThanOrEqual(program.launchDate, own.launchDate)
        let facts = folder.appendingPathComponent("facts")
        XCTAssertTrue(wait { FileManager.default.fileExists(atPath: facts.path) }, "the other run did not start")
        let told = try JSONDecoder().decode([String: [String]].self, from: Data(contentsOf: facts))
        XCTAssertEqual(told["arguments"], arguments)
        XCTAssertEqual(told["inherited"], ["yes"])

        try Data().write(to: folder.appendingPathComponent("stop"))
        XCTAssertTrue(wait { WindowsPrograms.program(identifier) == nil }, "a program that has ended is not found")
        XCTAssertNil(WindowsPrograms.start(folder.appendingPathComponent("none.exe").path, arguments: [], environment: [:]))
    }

    func testThePlatformsWindowHearsOfDisks() throws {
        try MainActor.assumeIsolated {
            var heard: [(mounted: [URL], unmounted: [URL])] = []
            let window = try XCTUnwrap(SystemWindow { heard.append(($0, $1)) })
            let handle = window.handle
            XCTAssertFalse(IsWindowVisible(handle))

            // DEV_BROADCAST_VOLUME, as Windows sends it to every window: here
            // to this one alone, for the drives E and G.
            func send(_ event: Int, kind: DWORD, letters: DWORD) {
                var volume: (DWORD, DWORD, DWORD, DWORD, DWORD) = (20, kind, 0, letters, 0)
                withUnsafeMutablePointer(to: &volume) {
                    _ = SendMessageW(handle, UINT(WM_DEVICECHANGE), WPARAM(event), LPARAM(Int(bitPattern: $0)))
                }
            }
            send(0x8000, kind: 2, letters: 1 << 4 | 1 << 6)
            XCTAssertTrue(heard.isEmpty, "the sender does not wait for the app")
            XCTAssertTrue(wait { heard.count == 1 })
            XCTAssertEqual(heard.first?.mounted.map(\.path), ["E:/", "G:/"])
            XCTAssertEqual(heard.first?.unmounted, [])

            send(0x8000, kind: 5, letters: 1 << 4)
            send(0x0007, kind: 2, letters: 1 << 4)
            send(0x8004, kind: 2, letters: 1 << 4)
            XCTAssertTrue(wait { heard.count == 2 })
            XCTAssertEqual(heard.last?.unmounted.map(\.path), ["E:/"], "nothing was heard of what is no disk")
            window.close()
            XCTAssertFalse(IsWindow(handle))
        }
    }
}
