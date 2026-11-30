import WSUPlatform
import XCTest

@testable import WSUSwiftUI

// Shared by the tests of work package 3.10A, against the headless platform.
//
// As in CommitTests: with the factors set below and a 10-point font, a
// character is 10 points wide and a line 20 high. A symbol is drawn at the
// font's point size, and the headless platform's symbol images are squares
// of that size.

/// A host showing a view in a root element, optionally inside a window.
@MainActor
struct ElementsShown {
    let host: _ViewHost
    let root: HeadlessElement
    let platform: HeadlessPlatform
    let window: HeadlessWindow?

    /// The root's children, as a short description each.
    var summary: [String] { root.children.map(describeElement) }

    /// Every element under the root, depth first.
    var elements: [HeadlessElement] { Array(root.subtree.dropFirst()) }

    func first<T: HeadlessElement>(_ type: T.Type) -> T? {
        elements.lazy.compactMap { $0 as? T }.first
    }

    func text(_ string: String) -> HeadlessTextElement? {
        elements.lazy.compactMap { $0 as? HeadlessTextElement }.first { $0.string == string }
    }

    /// Shows a new value of the root view and runs a pass.
    func show<V: View>(_ view: V) {
        host.setRoot(view)
        host.update()
    }
}

@MainActor
func describeElement(_ element: HeadlessElement) -> String {
    switch element {
    case let text as HeadlessTextElement: return "text(\(text.string))"
    case is HeadlessShapeElement: return "shape"
    case let image as HeadlessImageElement: return "image(\((image.image as? HeadlessImage)?.summary ?? "none"))"
    case is HeadlessCanvasElement: return "canvas"
    default: return "\(element.kindName)[\(element.children.map(describeElement).joined(separator: ", "))]"
    }
}

/// Shows `view` in a host of the given size and runs one pass. In a window,
/// the host's root element fills the window's content, which is shown and
/// active, so that the test can act as the user.
@MainActor
func elementsShow<V: View>(_ view: V, width: CGFloat = 400, height: CGFloat = 300, inWindow: Bool = false)
    -> ElementsShown {
    let platform = HeadlessPlatform()
    platform.characterWidthFactor = 1
    platform.lineHeightFactor = 2
    let host = _ViewHost(services: platform)
    var environment = EnvironmentValues()
    environment.font = .system(size: 10)
    host.environment = environment
    let root = platform.makeContainer() as! HeadlessElement
    root.frame = CGRect(x: 0, y: 0, width: width, height: height)
    var window: HeadlessWindow?
    if inWindow {
        let shown = platform.makeHeadlessWindow()
        shown.contentSize = CGSize(width: width, height: height)
        shown.rootElement.insertChild(root, at: nil)
        shown.show(activating: true)
        window = shown
    }
    host.rootElement = root
    host.size = CGSize(width: width, height: height)
    host.setRoot(view)
    host.update()
    return ElementsShown(host: host, root: root, platform: platform, window: window)
}

func elementRect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
    CGRect(x: x, y: y, width: width, height: height)
}

/// Records what handlers saw.
final class ElementLog {
    var entries: [String] = []

    func add(_ entry: String) { entries.append(entry) }

    /// The entries so far, which are then forgotten.
    func take() -> [String] {
        defer { entries = [] }
        return entries
    }
}

/// A bitmap of `width` by `height` pixels in the layout given, from bytes.
func makeBitmap(width: Int, height: Int, bytes: [UInt8], bitmapInfo: CGBitmapInfo) -> CGImage? {
    guard let provider = CGDataProvider(data: NSData(data: Data(bytes))) else { return nil }
    return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                   space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: bitmapInfo, provider: provider, decode: nil,
                   shouldInterpolate: false, intent: .defaultIntent)
}
