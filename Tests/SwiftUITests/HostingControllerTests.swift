import WSUPlatform
import XCTest

@testable import WSUSwiftUI

// NSHostingController (AppKitBridge/NSHostingController.swift) and
// onReceive (Runtime/LifecycleNodes.swift).
//
// With the headless platform's factors set below and a 10-point font, a
// character is 10 points wide and a line 20 high.

private final class Received {
    var values: [Int] = []
    var onMain: [Bool] = []
}

@MainActor
final class HostingControllerTests: XCTestCase {
    private func install() {
        let application = NSApplication.shared
        application._resetRuntimeState()
        application.delegate = nil
        let platform = HeadlessPlatform()
        platform.characterWidthFactor = 1
        platform.lineHeightFactor = 2
        Platform.install(platform)
    }

    func testTheViewIsAHostingViewOfTheRootView() throws {
        install()
        let controller = NSHostingController(rootView: Text("Hello").font(.system(size: 10)))
        XCTAssertEqual(controller.sizingOptions, .standardBounds)
        XCTAssertFalse(controller.isViewLoaded)
        XCTAssertTrue(String(describing: type(of: controller.view)).hasPrefix("NSHostingView<"))
        XCTAssertTrue(controller.isViewLoaded)
        XCTAssertEqual(controller.preferredContentSize, .zero, "without the option, the preferred size is left alone")
        XCTAssertEqual(controller.sizeThatFits(in: CGSize(width: 30, height: 1000)), CGSize(width: 30, height: 40),
                       "\"Hello\" wrapped three characters to a line")
    }

    func testThePreferredSizeCanFollowTheContent() throws {
        install()
        let controller = NSHostingController(rootView: AnyView(Text("Hello").font(.system(size: 10))))
        controller.sizingOptions = .preferredContentSize
        _ = controller.view
        XCTAssertEqual(controller.preferredContentSize, NSSize(width: 50, height: 20), "the content's ideal size")
        let window = NSWindow(contentRect: NSRect(x: 100, y: 200, width: 400, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = controller.view
        window.makeKeyAndOrderFront(nil)
        controller.rootView = AnyView(Text("Hello, world").font(.system(size: 10)))
        controller.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.preferredContentSize, NSSize(width: 120, height: 20), "after the content's next pass")
        window.close()
    }

    func testOnReceiveRunsTheLatestActionWhileTheViewIsShown() {
        let subject = PassthroughSubject<Int, Never>()
        let first = Received(), second = Received()
        let host = layoutViewsHost(Text("x").onReceive(subject) { first.values.append($0) })
        subject.send(1)
        XCTAssertEqual(first.values, [1])
        host.setRoot(Text("x").onReceive(subject) { second.values.append($0) })
        host.update()
        subject.send(2)
        XCTAssertEqual(first.values, [1])
        XCTAssertEqual(second.values, [2], "the action of the latest view value")
        host.setRoot(EmptyView())
        host.update()
        subject.send(3)
        XCTAssertEqual(second.values, [2], "a view no longer shown hears nothing")
    }

    func testOnReceiveRunsOnTheMainThread() {
        let subject = PassthroughSubject<Int, Never>()
        let received = Received()
        let delivered = expectation(description: "delivered")
        let host = layoutViewsHost(Text("x").onReceive(subject) { value in
            received.values.append(value)
            received.onMain.append(Thread.isMainThread)
            delivered.fulfill()
        })
        let box = _TestSendableBox(subject)
        DispatchQueue.global().async { box.value.send(7) }
        wait(for: [delivered], timeout: 10)
        XCTAssertEqual(received.values, [7])
        XCTAssertEqual(received.onMain, [true], "a value sent on another thread arrives on the main thread")
        withExtendedLifetime(host) {}
    }
}

private final class _TestSendableBox<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}
