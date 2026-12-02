import Foundation
import WinSDK
@testable import WSUBridgePlatform
import XCTest

/// The automation channel's pipe: who may open it, and that it is the
/// name's only instance. Each test makes pipes of its own, with names no
/// one else uses, and connects to them from this process.
final class AutomationPipeTests: XCTestCase {
    private func uniqueName() -> String {
        "wsu-pipe-test-\(GetCurrentProcessId())-\(UUID().uuidString.prefix(8))"
    }

    private func echoPipe(_ name: String) throws -> AutomationPipe {
        let pipe = try AutomationPipe(name: name) { "echo:" + $0 }
        pipe.start()
        return pipe
    }

    func testPlainNamesOnly() {
        for name in ["a", "wsu-snapshot-1A2b", "under_score", String(repeating: "x", count: 200)] {
            XCTAssertTrue(AutomationPipe.isValidName(name), name)
        }
        for name in ["", "with space", "slash/", "back\\slash", "dot.name", "colon:", "é", String(repeating: "x", count: 201)] {
            XCTAssertFalse(AutomationPipe.isValidName(name), name)
        }
        XCTAssertThrowsError(try AutomationPipe(name: "..\\other") { $0 })
    }

    func testTheAccessListAllowsTheUserAndNobodyElse() throws {
        let pipe = try AutomationPipe(name: uniqueName()) { $0 }
        defer { pipe.stop() }
        var dacl: PACL?
        var descriptor: PSECURITY_DESCRIPTOR?
        let status = GetSecurityInfo(pipe.pipeHandle, SE_KERNEL_OBJECT, SECURITY_INFORMATION(DACL_SECURITY_INFORMATION),
                                     nil, nil, &dacl, nil, &descriptor)
        XCTAssertEqual(status, DWORD(ERROR_SUCCESS))
        defer { if let descriptor { LocalFree(descriptor) } }
        var text: LPWSTR?
        XCTAssertTrue(ConvertSecurityDescriptorToStringSecurityDescriptorW(
            descriptor, DWORD(SDDL_REVISION_1), SECURITY_INFORMATION(DACL_SECURITY_INFORMATION), &text, nil))
        defer { if let text { LocalFree(text) } }
        let sddl = text.map { String(decodingCString: $0, as: UTF16.self) } ?? ""
        let user = try AutomationPipe.currentUserSID()
        // Protected (P): nothing inherited; one entry, full access for the user.
        XCTAssertEqual(sddl, "D:P(A;;FA;;;\(user))")
        XCTAssertTrue(user.hasPrefix("S-1-5-"), user)
    }

    func testARequestAndItsReplyAndWhoServesIt() throws {
        let name = uniqueName()
        let pipe = try echoPipe(name)
        defer { pipe.stop() }
        let client = try AutomationPipeClient(name: name)
        XCTAssertEqual(try client.request("one"), "echo:one")
        XCTAssertEqual(try client.request("two\r"), "echo:two", "a line may end with CR LF")
        XCTAssertEqual(client.serverProcessID, GetCurrentProcessId())
    }

    func testTheNameIsTakenOnlyOnceWhoeverTookItFirst() throws {
        let name = uniqueName()
        let pipe = try echoPipe(name)
        defer { pipe.stop() }
        XCTAssertThrowsError(try AutomationPipe(name: name) { $0 }) { error in
            // The one instance there may be is taken.
            XCTAssertEqual((error as? AutomationPipeError)?.code, DWORD(ERROR_PIPE_BUSY), "\(error)")
            XCTAssertTrue("\(error)".contains("exists already"), "\(error)")
        }

        // A pipe someone else made first, open to everyone: ours is not made,
        // so no client can be served by the other's instance thinking it ours.
        let squatted = uniqueName()
        let squatter = ("\\\\.\\pipe\\" + squatted).withCString(encodedAs: UTF16.self) {
            CreateNamedPipeW($0, DWORD(PIPE_ACCESS_DUPLEX), DWORD(PIPE_TYPE_BYTE), DWORD(PIPE_UNLIMITED_INSTANCES),
                             512, 512, 0, nil)
        }
        XCTAssertNotNil(squatter)
        XCTAssertNotEqual(squatter, INVALID_HANDLE_VALUE)
        defer { if let squatter { CloseHandle(squatter) } }
        XCTAssertThrowsError(try AutomationPipe(name: squatted) { $0 }) { error in
            XCTAssertEqual((error as? AutomationPipeError)?.code, DWORD(ERROR_ACCESS_DENIED), "\(error)")
        }
    }

    func testOneClientAtATimeAndTheNextAfterIt() throws {
        let name = uniqueName()
        let pipe = try echoPipe(name)
        defer { pipe.stop() }
        var first: AutomationPipeClient? = try AutomationPipeClient(name: name)
        XCTAssertEqual(try first?.request("a"), "echo:a")
        XCTAssertThrowsError(try AutomationPipeClient(name: name)) { error in
            XCTAssertEqual((error as? AutomationPipeError)?.code, DWORD(ERROR_PIPE_BUSY), "\(error)")
        }
        first = nil
        // The server takes the next client once the first has gone.
        var second: AutomationPipeClient?
        for _ in 0..<100 where second == nil {
            second = try? AutomationPipeClient(name: name)
            if second == nil { Thread.sleep(forTimeInterval: 0.02) }
        }
        XCTAssertEqual(try second?.request("b"), "echo:b")
    }

    func testAClientThroughTheNetworkIsRefused() throws {
        // The same pipe reached as a remote client would reach it, through
        // the machine's own file server, if it runs: refused either way.
        let name = uniqueName()
        let pipe = try echoPipe(name)
        defer { pipe.stop() }
        let remote = ("\\\\localhost\\pipe\\" + name).withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ) | DWORD(GENERIC_WRITE), 0, nil, DWORD(OPEN_EXISTING), 0, nil)
        }
        let error = GetLastError()
        if let remote, remote != INVALID_HANDLE_VALUE {
            CloseHandle(remote)
            XCTFail("a client through \\\\localhost was let in")
        } else {
            XCTAssertNotEqual(error, DWORD(ERROR_SUCCESS))
            print("a client through \\\\localhost: refused, error \(error) (\(windowsErrorDescription(error)))")
        }
        // The local client is still served.
        XCTAssertEqual(try AutomationPipeClient(name: name).request("local"), "echo:local")

        // The control: a pipe made the same way but for the flag is reached
        // that way, when the file server runs. Otherwise the refusal above
        // proves nothing, which is said.
        let open = uniqueName()
        let sddl = try AutomationPipe.securityDescriptor()
        var descriptor: PSECURITY_DESCRIPTOR?
        XCTAssertTrue(sddl.withCString(encodedAs: UTF16.self) {
            ConvertStringSecurityDescriptorToSecurityDescriptorW($0, DWORD(SDDL_REVISION_1), &descriptor, nil)
        })
        defer { if let descriptor { LocalFree(descriptor) } }
        var attributes = SECURITY_ATTRIBUTES(nLength: DWORD(MemoryLayout<SECURITY_ATTRIBUTES>.size),
                                             lpSecurityDescriptor: descriptor, bInheritHandle: false)
        let server = ("\\\\.\\pipe\\" + open).withCString(encodedAs: UTF16.self) {
            CreateNamedPipeW($0, DWORD(PIPE_ACCESS_DUPLEX) | DWORD(FILE_FLAG_FIRST_PIPE_INSTANCE), DWORD(PIPE_TYPE_BYTE),
                             1, 512, 512, 0, &attributes)
        }
        XCTAssertNotEqual(server, INVALID_HANDLE_VALUE)
        defer { if let server { CloseHandle(server) } }
        let control = ("\\\\localhost\\pipe\\" + open).withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ) | DWORD(GENERIC_WRITE), 0, nil, DWORD(OPEN_EXISTING), 0, nil)
        }
        let controlError = GetLastError()
        if let control, control != INVALID_HANDLE_VALUE {
            CloseHandle(control)
            print("control: without PIPE_REJECT_REMOTE_CLIENTS, a client through \\\\localhost is let in")
        } else {
            print("control: the file server let no client through \\\\localhost either (error \(controlError)); "
                + "the refusal above is not proof of the flag")
        }
    }

    func testStoppingEndsAServedClientAndFreesTheName() throws {
        let name = uniqueName()
        let pipe = try echoPipe(name)
        let client = try AutomationPipeClient(name: name)
        XCTAssertEqual(try client.request("x"), "echo:x")
        pipe.stop()
        XCTAssertThrowsError(try client.request("y"))
        let again = try echoPipe(name)
        defer { again.stop() }
        XCTAssertEqual(try AutomationPipeClient(name: name).request("z"), "echo:z")
    }

    func testALineTooLongEndsTheConnection() throws {
        let name = uniqueName()
        let pipe = try echoPipe(name)
        defer { pipe.stop() }
        let client = try AutomationPipeClient(name: name)
        // The reply says why, unless the server closed before the client
        // had finished writing.
        if let reply = try? client.request(String(repeating: "x", count: AutomationProtocol.maximumLineLength + 10)) {
            XCTAssertTrue(reply.contains("\"ok\":false"), reply)
        }
        XCTAssertThrowsError(try client.request("after"), "the connection is closed")
        var next: AutomationPipeClient?
        for _ in 0..<100 where next == nil {
            next = try? AutomationPipeClient(name: name)
            if next == nil { Thread.sleep(forTimeInterval: 0.02) }
        }
        XCTAssertEqual(try next?.request("next"), "echo:next")
    }
}
