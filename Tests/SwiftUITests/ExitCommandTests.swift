import WSUPlatform
import XCTest

@testable import WSUAppKit
@testable import WSUSwiftUI

// Escape runs the nearest `onExitCommand` around the view that has focus,
// wherever focus is (work package 3.19; Runtime/ExitCommands.swift).

private final class Count {
    var outer = 0
    var inner = 0
}

/// A focusable AppKit view inside SwiftUI content.
private final class FocusView: NSView {
    override var acceptsFirstResponder: Bool { true }
}

private final class FocusLog {
    weak var view: FocusView?
}

private struct FocusRepresentable: NSViewRepresentable {
    let log: FocusLog
    func makeNSView(context: Context) -> FocusView {
        let view = FocusView(frame: .zero)
        log.view = view
        return view
    }
    func updateNSView(_ nsView: FocusView, context: Context) {}
}

private struct FocusedToggle: View {
    let count: Count
    let focus: Bool
    let innerHandles: Bool
    @FocusState private var focused: Bool
    @State private var isOn = false
    var body: some View {
        VStack {
            Toggle("On", isOn: $isOn)
                .focused($focused)
                .onExitCommand(perform: innerHandles ? { count.inner += 1 } : nil)
            Text("Other")
        }
        .onExitCommand { count.outer += 1 }
        .onAppear { focused = focus }
    }
}

/// Text that shows a popover whose focused toggle has an exit command, as
/// LAD's revision list in a popover has.
private struct PopoverPresenter: View {
    let count: Count
    @State private var isShown = true
    var body: some View {
        Text("Anchor")
            .popover(isPresented: $isShown) {
                FocusedToggle(count: count, focus: true, innerHandles: true)
            }
    }
}

@MainActor
final class ExitCommandTests: XCTestCase {
    private func install() -> HeadlessPlatform {
        let application = NSApplication.shared
        application._resetRuntimeState()
        application.delegate = nil
        let platform = HeadlessPlatform()
        platform.characterWidthFactor = 1
        platform.lineHeightFactor = 2
        Platform.install(platform)
        return platform
    }

    private func host<V: View>(_ view: V, platform: HeadlessPlatform) -> (NSWindow, NSHostingView<some View>) {
        let window = NSWindow(contentRect: NSRect(x: 100, y: 200, width: 400, height: 300),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        let hosting = NSHostingView(rootView: view.font(.system(size: 10)))
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        hosting.layoutSubtreeIfNeeded()
        platform.simulateLoopTurn()
        hosting.layoutSubtreeIfNeeded()
        return (window, hosting)
    }

    func testEscapeOnAFocusedControlRunsTheNearestExitCommand() {
        let platform = install()
        let count = Count()
        let (window, _) = host(FocusedToggle(count: count, focus: true, innerHandles: true), platform: platform)
        let headless = window._platformWindow as! HeadlessWindow
        XCTAssertNotNil(headless.focusedElement, "the toggle has focus")
        XCTAssertTrue(headless.userPressesKey(VirtualKey.escape, characters: "\u{1b}"))
        XCTAssertEqual(count.inner, 1)
        XCTAssertEqual(count.outer, 0, "only the nearest runs")
        // With a modifier it is another key.
        headless.userPressesKey(VirtualKey.escape, characters: "\u{1b}", modifiers: [.control])
        XCTAssertEqual(count.inner, 1)
    }

    func testAHandlerWithNoActionLeavesTheCommandToTheOneAbove() {
        let platform = install()
        let count = Count()
        let (window, _) = host(FocusedToggle(count: count, focus: true, innerHandles: false), platform: platform)
        let headless = window._platformWindow as! HeadlessWindow
        XCTAssertTrue(headless.userPressesKey(VirtualKey.escape, characters: "\u{1b}"))
        XCTAssertEqual(count.outer, 1)
    }

    func testWithNothingFocusedNothingRuns() {
        let platform = install()
        let count = Count()
        let (window, _) = host(FocusedToggle(count: count, focus: false, innerHandles: true), platform: platform)
        let headless = window._platformWindow as! HeadlessWindow
        XCTAssertNil(headless.focusedElement)
        headless.userPressesKey(VirtualKey.escape, characters: "\u{1b}")
        XCTAssertEqual(count.inner, 0)
        XCTAssertEqual(count.outer, 0)
    }

    /// Through the responder chain: an AppKit view inside the content is
    /// first responder, and `cancelOperation(_:)` goes up to the hosting view.
    func testCancelOperationFromAnAppKitViewRunsItsExitCommand() throws {
        let platform = install()
        let count = Count()
        let log = FocusLog()
        let (window, _) = host(VStack {
            FocusRepresentable(log: log).frame(width: 100, height: 40)
                .onExitCommand { count.inner += 1 }
        }.onExitCommand { count.outer += 1 }, platform: platform)
        let view = try XCTUnwrap(log.view)
        XCTAssertTrue(window.makeFirstResponder(view))
        view.cancelOperation(nil)
        XCTAssertEqual(count.inner, 1)
        XCTAssertEqual(count.outer, 0)
        // The key, interpreted: Escape is `cancelOperation:`.
        view.interpretKeyEvents([try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))])
        XCTAssertEqual(count.inner, 2)
    }

    /// With no handler the command goes on up the chain.
    func testWithNoHandlerTheCommandGoesOnUpTheChain() throws {
        let platform = install()
        let log = FocusLog()
        let (window, hosting) = host(FocusRepresentable(log: log).frame(width: 100, height: 40), platform: platform)
        final class Catcher: NSResponder {
            var cancelled = 0
            override func cancelOperation(_ sender: Any?) { cancelled += 1 }
        }
        let catcher = Catcher()
        let view = try XCTUnwrap(log.view)
        XCTAssertTrue(window.makeFirstResponder(view))
        hosting.nextResponder = catcher
        view.cancelOperation(nil)
        XCTAssertEqual(catcher.cancelled, 1)
    }

    /// Content in a popover, which is a layer of its own: the command runs,
    /// and the popover, whose Escape was taken, stays.
    func testEscapeInAPopoverRunsTheFocusedViewsExitCommand() throws {
        let platform = install()
        let count = Count()
        let (window, hosting) = host(PopoverPresenter(count: count), platform: platform)
        let headless = window._platformWindow as! HeadlessWindow
        for _ in 0..<3 {
            platform.simulateLoopTurn()
            hosting.layoutSubtreeIfNeeded()
        }
        XCTAssertEqual(headless.popovers.count, 1)
        XCTAssertNotNil(headless.focusedElement, "the popover's toggle has focus")
        XCTAssertTrue(headless.userPressesKey(VirtualKey.escape, characters: "\u{1b}"))
        XCTAssertEqual(count.inner, 1)
        XCTAssertEqual(headless.popovers.count, 1, "the popover stays")
    }
}
