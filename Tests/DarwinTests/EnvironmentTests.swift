import Foundation
import WSUDarwin
import XCTest

final class EnvironmentTests: XCTestCase {
    private func name() -> String { "WSU_ENV_TEST_\(UUID().uuidString.prefix(8))" }

    /// The value as Foundation and child processes see it.
    private func value(of name: String) -> String? { ProcessInfo.processInfo.environment[name] }

    /// The value in the C runtime's table, which `getenv` reads.
    private func runtimeValue(of name: String) -> String? {
        var value: UnsafeMutablePointer<CChar>?
        var length = 0
        guard _dupenv_s(&value, &length, name) == 0, let value else { return nil }
        defer { free(value) }
        return String(cString: value)
    }

    func testSetenvSetsAndUnsetenvRemoves() {
        let key = name()
        XCTAssertNil(value(of: key))
        XCTAssertEqual(setenv(key, "one", 1), 0)
        XCTAssertEqual(value(of: key), "one")
        XCTAssertEqual(runtimeValue(of: key), "one")
        XCTAssertEqual(unsetenv(key), 0)
        XCTAssertNil(value(of: key))
        XCTAssertNil(runtimeValue(of: key))
    }

    func testSetenvWithoutOverwriteKeepsAnExistingValue() {
        let key = name()
        defer { unsetenv(key) }
        XCTAssertEqual(setenv(key, "first", 0), 0)
        XCTAssertEqual(value(of: key), "first")
        XCTAssertEqual(setenv(key, "second", 0), 0)
        XCTAssertEqual(value(of: key), "first")
        XCTAssertEqual(setenv(key, "third", 1), 0)
        XCTAssertEqual(value(of: key), "third")
    }

    func testSetenvCarriesTextOutsideASCII() {
        let key = name()
        defer { unsetenv(key) }
        XCTAssertEqual(setenv(key, "設計 é", 1), 0)
        XCTAssertEqual(value(of: key), "設計 é")
    }

    func testAnEmptyValueIsSetNotRemoved() {
        let key = name()
        defer { unsetenv(key) }
        XCTAssertEqual(setenv(key, "", 1), 0)
        XCTAssertEqual(value(of: key), "")
    }

    func testInvalidNamesAreRejected() {
        WSUDarwin.errno = 0
        XCTAssertEqual(setenv("", "x", 1), -1)
        XCTAssertEqual(WSUDarwin.errno, WSUDarwin.EINVAL)
        WSUDarwin.errno = 0
        XCTAssertEqual(setenv("A=B", "x", 1), -1)
        XCTAssertEqual(WSUDarwin.errno, WSUDarwin.EINVAL)
        WSUDarwin.errno = 0
        XCTAssertEqual(unsetenv("A=B"), -1)
        XCTAssertEqual(WSUDarwin.errno, WSUDarwin.EINVAL)
    }

    func testUnsettingAnUnsetVariableSucceeds() {
        XCTAssertEqual(unsetenv(name()), 0)
    }

    func testHiddenFlagHasDarwinsValue() {
        XCTAssertEqual(UF_HIDDEN, 0x8000)
        XCTAssertEqual(WSUDarwin.stat().st_flags & UInt32(UF_HIDDEN), 0)
    }
}
