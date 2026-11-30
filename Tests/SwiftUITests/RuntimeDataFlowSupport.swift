import Foundation
import XCTest

@testable import WSUSwiftUI

// Helpers shared by the lifecycle and data-flow tests (package 3.6). The
// names carry a `DataFlow` prefix so that they cannot clash with helpers of
// other test files in the module.

/// The arithmetic platform of RuntimeLayoutTests: every character is 10
/// points wide and every line 20 points high, wrapping at whole characters.
@MainActor
final class DataFlowPlatform: _Platform {
    func measureText(_ string: String, font: Font?, lineLimit: Int?, width: CGFloat?) -> CGSize {
        let ideal = CGFloat(string.count) * 10
        guard let width, width < ideal else { return CGSize(width: ideal, height: 20) }
        let perLine = max(1, Int(width / 10))
        var lines = Int((Double(string.count) / Double(perLine)).rounded(.up))
        if let lineLimit { lines = min(lines, lineLimit) }
        return CGSize(width: CGFloat(min(string.count, perLine)) * 10, height: CGFloat(lines) * 20)
    }
}

/// Shows `view` in a new host of the given size and runs one pass.
@MainActor
func dataFlowShow<V: View>(_ view: V, width: CGFloat = 400, height: CGFloat = 300) -> _ViewHost {
    let host = _ViewHost(platform: DataFlowPlatform())
    host.size = CGSize(width: width, height: height)
    host.setRoot(view)
    host.update()
    return host
}

/// Replaces the host's root view and runs one pass.
@MainActor
func dataFlowShow<V: View>(_ view: V, in host: _ViewHost) {
    host.setRoot(view)
    host.update()
}

/// A record of calls, in order. Views append to it from their callbacks;
/// tests take what was recorded since they last looked.
final class DataFlowLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String] = []

    func add(_ entry: String) {
        lock.lock()
        entries.append(entry)
        lock.unlock()
    }

    /// What was recorded since the last call, which is then forgotten.
    func take() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        let taken = entries
        entries.removeAll()
        return taken
    }

    /// What was recorded since the last `take()`, left in place.
    var peek: [String] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }
}

/// A place for a view to leave a binding, or any value, for the test to use.
final class DataFlowCapture<Value> {
    var binding: Binding<Value>?
}

extension _ViewHost {
    /// The strings of the text nodes, in tree order.
    var dataFlowTexts: [String] {
        var strings: [String] = []
        root.walk { if let text = $0 as? _TextNode { strings.append(text.string) } }
        return strings
    }

    /// The text node showing `string`. Fails the test if there is not exactly one.
    func dataFlowTextNode(_ string: String, file: StaticString = #filePath, line: UInt = #line) -> _ViewNode? {
        var found: [_ViewNode] = []
        root.walk { if let text = $0 as? _TextNode, text.string == string { found.append(text) } }
        XCTAssertEqual(found.count, 1, "text nodes showing \(string)", file: file, line: line)
        return found.first
    }

    /// The nodes of type `T`, in tree order.
    func dataFlowNodes<T>(_ type: T.Type) -> [T] {
        var nodes: [T] = []
        root.walk { if let node = $0 as? T { nodes.append(node) } }
        return nodes
    }

    /// The nearest ancestor of type `T` of the text node showing `string`.
    func dataFlowNode<T>(_ type: T.Type, above string: String, file: StaticString = #filePath, line: UInt = #line) -> T? {
        var current = dataFlowTextNode(string, file: file, line: line)?.parent
        while let node = current {
            if let match = node as? T { return match }
            current = node.parent
        }
        XCTFail("no \(T.self) above \(string)", file: file, line: line)
        return nil
    }
}

/// Waits, letting the main actor run other work, until `condition` holds or
/// `timeout` seconds pass.
@MainActor
func dataFlowWait(timeout: TimeInterval = 5, until condition: () -> Bool) async {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() && Date() < deadline {
        try? await Task.sleep(nanoseconds: 1_000_000)
    }
}

/// Lets the main actor run whatever is waiting for about `milliseconds`.
@MainActor
func dataFlowSettle(milliseconds: UInt64 = 50) async {
    try? await Task.sleep(nanoseconds: milliseconds * 1_000_000)
}
