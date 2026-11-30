import Foundation
import WSUPlatform
import XCTest

@testable import WSUSwiftUI

// Helpers for the control and menu tests (package 3.10B). Names carry a
// `Control` prefix so that they cannot clash with other test files' helpers.
//
// Views are shown in a headless window, so that the tests can act as the
// user. Text is measured by arithmetic: with the factors set here and a
// 10-point font, a character is 10 points wide and a line 20 high. Stock
// controls are measured from the headless platform's table: at the regular
// size a control is 32 high, a button with no title 24 wide (its padding),
// a check box 20 wide, a switch 40, a drop-down 24 + its widest item at 14
// points a character + 20, a slider, field or progress bar as wide as it is
// offered. The window's content is 400 by 300 and the host centres its
// content in it.

@MainActor
struct ControlStage {
    let platform: HeadlessPlatform
    let window: HeadlessWindow
    let host: _ViewHost

    var root: HeadlessElement { window.rootElement }

    /// Runs a pass.
    func update() { host.update() }

    /// The elements of the window, depth first.
    var elements: [HeadlessElement] { root.subtree }

    /// The stock controls of a kind, depth first.
    func controls(_ kind: ControlKind) -> [HeadlessControl] {
        elements.compactMap { $0 as? HeadlessControl }.filter { $0.controlKind == kind }
    }

    func control(_ kind: ControlKind, file: StaticString = #filePath, line: UInt = #line) throws -> HeadlessControl {
        try XCTUnwrap(controls(kind).first, "no \(kind) in\n\(window.describe())", file: file, line: line)
    }

    var fields: [HeadlessField] { elements.compactMap { $0 as? HeadlessField } }

    /// The text elements' strings, depth first.
    var texts: [String] { elements.compactMap { ($0 as? HeadlessTextElement)?.string } }

    func text(_ string: String, file: StaticString = #filePath, line: UInt = #line) throws -> HeadlessTextElement {
        try XCTUnwrap(elements.compactMap { $0 as? HeadlessTextElement }.first { $0.string == string },
                      "no text \(string) in\n\(window.describe())", file: file, line: line)
    }

    /// The centre of an element, in the window's content coordinates.
    func centre(of element: HeadlessElement) -> CGPoint {
        element.convertToWindow(CGPoint(x: element.frame.width / 2, y: element.frame.height / 2))
    }

    /// The element's frame in the window's content coordinates.
    func frameInWindow(_ element: HeadlessElement) -> CGRect {
        CGRect(origin: element.convertToWindow(.zero), size: element.frame.size)
    }
}

/// Shows `view` in a new headless window and runs one pass.
@MainActor
func controlStage<V: View>(_ view: V, width: CGFloat = 400, height: CGFloat = 300) -> ControlStage {
    let platform = HeadlessPlatform()
    platform.characterWidthFactor = 1
    platform.lineHeightFactor = 2
    // The accent colour and other system values are read from the platform in use.
    Platform.install(platform)
    let window = platform.makeHeadlessWindow()
    window.contentSize = CGSize(width: width, height: height)
    window.show(activating: true)
    let host = _ViewHost(services: platform)
    var environment = EnvironmentValues()
    environment.font = .system(size: 10)
    host.environment = environment
    host.rootElement = window.rootElement
    host.size = CGSize(width: width, height: height)
    host.setRoot(view)
    host.update()
    return ControlStage(platform: platform, window: window, host: host)
}

/// A value a view's state leaves for the test, and a count of calls.
final class ControlBox<Value> {
    var value: Value
    init(_ value: Value) { self.value = value }
}

/// A place for a view to leave a binding to its state.
final class ControlCapture<Value> {
    var binding: Binding<Value>?
}

func controlRect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
    CGRect(x: x, y: y, width: width, height: height)
}

/// The label colour of the light appearance at a level.
func controlLabelColor(alpha: Float) -> PlatformColor {
    PlatformColor(red: 0, green: 0, blue: 0, alpha: alpha)
}
