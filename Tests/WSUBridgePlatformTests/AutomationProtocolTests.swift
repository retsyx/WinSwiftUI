import Foundation
@testable import WSUBridgePlatform
import WSUPlatform
import XCTest

/// The automation channel's protocol, read and written. Nothing here calls
/// the bridge or opens a pipe.
final class AutomationProtocolTests: XCTestCase {
    private func command(_ line: String, file: StaticString = #filePath, line number: UInt = #line) -> AutomationCommand? {
        switch AutomationProtocol.parse(line).result {
        case .success(let command): return command
        case .failure(let error):
            XCTFail("\(line): \(error)", file: file, line: number)
            return nil
        }
    }

    private func error(_ line: String) -> String? {
        if case .failure(let error) = AutomationProtocol.parse(line).result { return error.message }
        return nil
    }

    func testEachCommandWithItsDefaults() {
        XCTAssertEqual(command(#"{"cmd":"windows"}"#), .windows)
        XCTAssertEqual(command(#"{"cmd":"pointer","phase":"down","x":10,"y":20.5}"#),
                       .pointer(.down, window: nil, point: CGPoint(x: 10, y: 20.5), button: .primary, modifiers: []))
        XCTAssertEqual(command(#"{"cmd":"pointer","phase":"leave","window":2}"#),
                       .pointer(.leave, window: 2, point: .zero, button: .primary, modifiers: []))
        XCTAssertEqual(command(#"{"cmd":"click","x":1,"y":2}"#),
                       .click(window: nil, point: CGPoint(x: 1, y: 2), button: .primary, modifiers: [], count: 1))
        XCTAssertEqual(command(#"{"cmd":"drag","from":[1,2],"to":[30,40]}"#),
                       .drag(window: nil, from: CGPoint(x: 1, y: 2), to: CGPoint(x: 30, y: 40), steps: 10, interval: 0.016,
                             button: .primary, modifiers: []))
        XCTAssertEqual(command(#"{"cmd":"drop","x":5,"y":6,"text":"hello"}"#),
                       .drop(window: nil, from: CGPoint(x: 5, y: 6), to: CGPoint(x: 5, y: 6), steps: 4, text: "hello",
                             files: []))
        XCTAssertEqual(command(#"{"cmd":"scroll","x":5,"y":6,"dy":-48}"#),
                       .scroll(window: nil, point: CGPoint(x: 5, y: 6), delta: CGSize(width: 0, height: -48),
                               isPrecise: false, modifiers: []))
        XCTAssertEqual(command(#"{"cmd":"magnify","x":5,"y":6,"scale":1.5}"#),
                       .magnify(window: nil, point: CGPoint(x: 5, y: 6), scale: 1.5, steps: 1, modifiers: []))
        XCTAssertEqual(command(#"{"cmd":"key","key":"return"}"#),
                       .key(window: nil, key: .virtualKey(0x0D), phase: .press, modifiers: []))
        XCTAssertEqual(command(#"{"cmd":"type","text":"héllo\n"}"#), .type(window: nil, text: "héllo\n"))
        XCTAssertEqual(command(#"{"cmd":"at","x":3,"y":4}"#), .elementAt(window: nil, point: CGPoint(x: 3, y: 4)))
        XCTAssertEqual(command(#"{"cmd":"idle"}"#), .idle(timeout: 10, quiet: 0.1))
        XCTAssertEqual(command(#"{"cmd":"wait","ms":250}"#), .wait(seconds: 0.25))
    }

    func testEveryField() {
        XCTAssertEqual(command(#"{"cmd":"drag","window":3,"from":[0,0],"to":[10,0],"steps":4,"interval":0,"#
                               + #""button":"right","modifiers":["shift","Ctrl"]}"#),
                       .drag(window: 3, from: .zero, to: CGPoint(x: 10, y: 0), steps: 4, interval: 0, button: .secondary,
                             modifiers: [.shift, .control]))
        XCTAssertEqual(command(#"{"cmd":"click","x":1,"y":2,"count":2,"button":"middle","modifiers":"alt"}"#),
                       .click(window: nil, point: CGPoint(x: 1, y: 2), button: .middle, modifiers: .alt, count: 2))
        XCTAssertEqual(command(#"{"cmd":"scroll","x":0,"y":0,"dx":3,"dy":4,"precise":true,"modifiers":["option"]}"#),
                       .scroll(window: nil, point: .zero, delta: CGSize(width: 3, height: 4), isPrecise: true,
                               modifiers: .alt))
        XCTAssertEqual(command(#"{"cmd":"key","key":"s","phase":"down","modifiers":["control"]}"#),
                       .key(window: nil, key: .virtualKey(0x53), phase: .down, modifiers: .control))
        XCTAssertEqual(command(#"{"cmd":"idle","timeout":500,"quiet":0}"#), .idle(timeout: 0.5, quiet: 0))
        XCTAssertEqual(command(#"{"cmd":"drop","window":2,"x":5,"y":6,"from":[0,1],"steps":2,"text":"","#
                               + #""files":["C:\\a b.txt","D:\\c.png"]}"#),
                       .drop(window: 2, from: CGPoint(x: 0, y: 1), to: CGPoint(x: 5, y: 6), steps: 2, text: "",
                             files: [#"C:\a b.txt"#, #"D:\c.png"#]))
        XCTAssertEqual(command(#"{"cmd":"magnify","x":0,"y":0,"scale":0.5,"steps":5,"modifiers":[]}"#),
                       .magnify(window: nil, point: .zero, scale: 0.5, steps: 5, modifiers: []))
    }

    func testKeyNames() throws {
        XCTAssertEqual(try AutomationProtocol.key(.string("a")), .virtualKey(0x41))
        XCTAssertEqual(try AutomationProtocol.key(.string("A")), .virtualKey(0x41))
        XCTAssertEqual(try AutomationProtocol.key(.string("7")), .virtualKey(0x37))
        XCTAssertEqual(try AutomationProtocol.key(.string("F5")), .virtualKey(0x74))
        XCTAssertEqual(try AutomationProtocol.key(.string("f24")), .virtualKey(0x87))
        XCTAssertEqual(try AutomationProtocol.key(.string("Escape")), .virtualKey(0x1B))
        XCTAssertEqual(try AutomationProtocol.key(.string("pagedown")), .virtualKey(0x22))
        XCTAssertEqual(try AutomationProtocol.key(.string("?")), .character("?"))
        XCTAssertEqual(try AutomationProtocol.key(.string("é")), .character("é"))
        XCTAssertEqual(try AutomationProtocol.key(.number(0x2E)), .virtualKey(0x2E))
        XCTAssertThrowsError(try AutomationProtocol.key(.string("nokey")))
        XCTAssertThrowsError(try AutomationProtocol.key(.number(0)))
        XCTAssertThrowsError(try AutomationProtocol.key(.number(3.5)))
        XCTAssertThrowsError(try AutomationProtocol.key(.bool(true)))
        XCTAssertThrowsError(try AutomationProtocol.key(nil))
    }

    func testWhatIsRefused() {
        XCTAssertNotNil(error("not json"))
        XCTAssertNotNil(error("[1,2]"))
        XCTAssertNotNil(error(#"{"x":1}"#))
        XCTAssertNotNil(error(#"{"cmd":7}"#))
        XCTAssertEqual(error(#"{"cmd":"fly"}"#)?.hasPrefix("unknown command \"fly\""), true)
        XCTAssertNotNil(error(#"{"cmd":"pointer","x":1,"y":2}"#), "a pointer command needs its phase")
        XCTAssertNotNil(error(#"{"cmd":"pointer","phase":"hover","x":1,"y":2}"#))
        XCTAssertNotNil(error(#"{"cmd":"click","x":1}"#), "a point needs both coordinates")
        XCTAssertNotNil(error(#"{"cmd":"click","x":true,"y":2}"#), "a Boolean is not a number")
        XCTAssertNotNil(error(#"{"cmd":"click","x":"1","y":2}"#))
        XCTAssertNotNil(error(#"{"cmd":"click","x":1,"y":2,"count":0}"#))
        XCTAssertNotNil(error(#"{"cmd":"click","x":1,"y":2,"count":1.5}"#))
        XCTAssertNotNil(error(#"{"cmd":"click","x":1,"y":2,"button":"fourth"}"#))
        XCTAssertNotNil(error(#"{"cmd":"click","x":1,"y":2,"modifiers":["hyper"]}"#))
        XCTAssertNotNil(error(#"{"cmd":"click","x":1,"y":2,"window":"main"}"#))
        XCTAssertNotNil(error(#"{"cmd":"drag","from":[1],"to":[2,3]}"#))
        XCTAssertNotNil(error(#"{"cmd":"drag","from":[1,2],"to":[2,3],"steps":0}"#))
        XCTAssertNotNil(error(#"{"cmd":"drag","from":[1,2],"to":[2,3],"steps":100000}"#))
        XCTAssertNotNil(error(#"{"cmd":"drop","x":1,"y":2}"#), "a drop offers something")
        XCTAssertNotNil(error(#"{"cmd":"drop","x":1,"y":2,"files":[]}"#))
        XCTAssertNotNil(error(#"{"cmd":"drop","x":1,"y":2,"files":"C:\\a.txt"}"#), "files are a list")
        XCTAssertNotNil(error(#"{"cmd":"drop","x":1,"y":2,"files":[""]}"#))
        XCTAssertNotNil(error(#"{"cmd":"drop","x":1,"y":2,"text":3}"#))
        XCTAssertNotNil(error(#"{"cmd":"drop","x":1,"y":2,"text":"a","steps":0}"#))
        XCTAssertNotNil(error(#"{"cmd":"scroll","x":1,"y":2,"precise":1}"#), "a number is not a Boolean")
        XCTAssertNotNil(error(#"{"cmd":"magnify","x":1,"y":2,"scale":0}"#))
        XCTAssertNotNil(error(#"{"cmd":"key","key":"a","phase":"tap"}"#))
        XCTAssertNotNil(error(#"{"cmd":"type","text":""}"#))
        XCTAssertNotNil(error(#"{"cmd":"wait"}"#))
        XCTAssertNotNil(error(#"{"cmd":"wait","ms":-1}"#))
        XCTAssertNotNil(error(#"{"cmd":"idle","timeout":1e9}"#))
    }

    func testTheIdComesBackAsItWent() throws {
        let parsed = AutomationProtocol.parse(#"{"id":"seven","cmd":"fly"}"#)
        XCTAssertEqual(parsed.id, .string("seven"))
        let failure = try XCTUnwrap(JSONSerialization.jsonObject(
            with: Data(AutomationProtocol.failure(id: parsed.id, "no").utf8)) as? [String: Any])
        XCTAssertEqual(failure["id"] as? String, "seven")
        XCTAssertEqual(failure["ok"] as? Bool, false)
        XCTAssertEqual(failure["error"] as? String, "no")

        let numbered = AutomationProtocol.parse(#"{"id":12,"cmd":"windows"}"#)
        XCTAssertEqual(numbered.id, .number(12))
        let reply = AutomationProtocol.reply(id: numbered.id, ["windows": [Any]()])
        XCTAssertEqual(reply, #"{"id":12,"ok":true,"windows":[]}"#)
        XCTAssertNil(AutomationProtocol.parse("nonsense").id)
    }

    func testRepliesAreOneLineWithNumbersThatAreNotFiniteAsNull() {
        let reply = AutomationProtocol.reply(id: nil, ["frame": [1.5, Double.infinity, -Double.nan, 0],
                                                       "text": "two\nlines", "nested": ["value": Double.nan]])
        XCTAssertFalse(reply.contains("\n"))
        XCTAssertEqual(reply, #"{"frame":[1.5,null,null,0],"nested":{"value":null},"ok":true,"text":"two\nlines"}"#)
    }
}
