@testable import WSUAppKit
import WSUPlatform
import XCTest

// What the runtime tests share. Each test installs a headless platform of
// its own and returns the application to its state before launch, so that
// windows and key status never leak from one test into the next.

/// Installs a fresh headless platform and forgets every window of the last one.
@MainActor
@discardableResult
func installHeadlessPlatform() -> HeadlessPlatform {
    let application = NSApplication.shared
    application._resetRuntimeState()
    application.delegate = nil
    let platform = HeadlessPlatform()
    Platform.install(platform)
    return platform
}

/// Runs a test body on the main actor, where XCTest already is.
func onMainActor(_ body: @MainActor () throws -> Void) rethrows {
    try MainActor.assumeIsolated(body)
}

extension NSWindow {
    /// The headless window behind the window.
    var headless: HeadlessWindow { _platformWindow as! HeadlessWindow }
}

extension NSView {
    /// The headless element that shows the view. Stops the test when the
    /// view has none.
    var headless: HeadlessElement { _platformElement as! HeadlessElement }

    /// The view's canvas, if it drew anything.
    var headlessCanvas: HeadlessCanvasElement? {
        (_platformElement as? HeadlessElement)?.children.compactMap { $0 as? HeadlessCanvasElement }.first
    }
}

func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> NSRect {
    NSRect(x: x, y: y, width: width, height: height)
}

/// A window with a title bar, 400 by 300 points of content, shown and key,
/// with its bottom-left corner at (100, 200) on a 1920 by 1080 screen.
@MainActor
func makeShownWindow(style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]) -> NSWindow {
    let window = NSWindow(contentRect: rect(100, 200, 400, 300), styleMask: style, backing: .buffered, defer: false)
    window.makeKeyAndOrderFront(nil)
    return window
}

/// A view that says whether it is flipped.
class TestView: NSView {
    var flipped = false
    override var isFlipped: Bool { flipped }
}
