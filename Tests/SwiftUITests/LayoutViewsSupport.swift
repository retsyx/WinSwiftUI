import XCTest

@testable import WSUSwiftUI

// Shared by the tests of the layout views (work package 3.5). The names are
// distinct from the helpers that RuntimeLayoutTests keeps private.

/// A platform with arithmetic measurements:
/// - text is 10 points per character and 20 per line, wrapping at whole characters;
/// - a symbol image is a square 20 points a side at the medium scale, 15 at
///   small and 25 at large, and twice that in the large title font;
/// - the named image "photo" is 40 by 30 points; no other name exists.
@MainActor
final class LayoutViewsPlatform: _Platform {
    func measureText(_ string: String, font: Font?, lineLimit: Int?, width: CGFloat?) -> CGSize {
        let ideal = CGFloat(string.count) * 10
        guard let width, width < ideal else { return CGSize(width: ideal, height: 20) }
        let perLine = max(1, Int(width / 10))
        var lines = Int((Double(string.count) / Double(perLine)).rounded(.up))
        if let lineLimit { lines = min(lines, lineLimit) }
        return CGSize(width: CGFloat(min(string.count, perLine)) * 10, height: CGFloat(lines) * 20)
    }

    func symbolSize(_ name: String, font: Font?, scale: Image.Scale) -> CGSize {
        var side: CGFloat
        switch scale {
        case .small: side = 15
        case .medium: side = 20
        case .large: side = 25
        }
        if font == .largeTitle { side *= 2 }
        return CGSize(width: side, height: side)
    }

    func imageSize(named name: String, bundle: Bundle?) -> CGSize? {
        name == "photo" ? CGSize(width: 40, height: 30) : nil
    }
}

/// Shows `view` in a host of the given size and runs one pass.
@MainActor
func layoutViewsHost<V: View>(_ view: V, width: CGFloat = 400, height: CGFloat = 300) -> _ViewHost {
    let host = _ViewHost(platform: LayoutViewsPlatform())
    host.size = CGSize(width: width, height: height)
    host.setRoot(view)
    host.update()
    return host
}

extension _ViewHost {
    /// The frame of the text node showing `string`, if there is exactly one.
    func layoutFrame(ofText string: String) -> CGRect? {
        let frames = layoutFrames(named: "Text(\(string))")
        return frames.count == 1 ? frames[0] : nil
    }

    /// The frames of every node with a debug name.
    func layoutFrames(named name: String) -> [CGRect] {
        var frames: [CGRect] = []
        root.walk { if $0.debugName == name { frames.append($0.frame) } }
        return frames
    }

    /// Every node of a class, in tree order.
    func layoutNodes<T>(of type: T.Type) -> [T] {
        var nodes: [T] = []
        root.walk { if let node = $0 as? T { nodes.append(node) } }
        return nodes
    }

    /// The strings of the text nodes, in tree order.
    var layoutTexts: [String] {
        layoutNodes(of: _TextNode.self).map(\.string)
    }

    /// The strings of the text nodes under the first layout container, one
    /// entry per item of the container, in the order the items are drawn.
    var layoutDrawingOrder: [String] {
        var container: _ViewNode?
        root.walk { node in
            if container == nil, node !== root, node.children.count == 1, node.debugName.hasSuffix("Layout") { container = node }
        }
        guard let content = container?.children.first else { return [] }
        var items: [any _LayoutItem] = []
        content.appendItems(to: &items)
        return _inDrawingOrder(items).map { item in
            var strings: [String] = []
            item.node.walk { if let text = $0 as? _TextNode { strings.append(text.string) } }
            return strings.joined()
        }
    }
}

func layoutRect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
    CGRect(x: x, y: y, width: width, height: height)
}

/// Replaces the host's root view and runs one pass.
@MainActor
func layoutViewsShow<V: View>(_ view: V, in host: _ViewHost) {
    host.setRoot(view)
    host.update()
}
