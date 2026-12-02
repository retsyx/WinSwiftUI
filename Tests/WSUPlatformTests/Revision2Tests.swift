import Foundation
import XCTest

@testable import WSUPlatform

// Version 2 of the seam (Bridge/include/WSUBridge.h, Bridge/INTERFACE-RULINGS.md):
// what a test can drive and observe for each rule change and addition.

/// Logs hover as "name.entered", "name.exited" and "name.hover(x, y)".
@MainActor
private func hoverOnly(_ f: Fixture, _ name: String, _ frame: CGRect, in parent: HeadlessElement? = nil,
                       moves: Bool = false) -> HeadlessElement {
    let element = f.container(frame, in: parent, name: name)
    element.tracksPointer = true
    let log = f.log
    element.input.pointerEntered = { _ in log.add("\(name).entered") }
    element.input.pointerExited = { _ in log.add("\(name).exited") }
    if moves {
        element.input.pointerMoved = { event in
            log.add("\(name).hover\(HeadlessGeometry.format(event.location))")
            return false
        }
    }
    return element
}

// MARK: - A1: what takes a press

@MainActor
final class PressAndHoverHitTestTests: XCTestCase {
    func testAHoverOnlyElementInFrontOfAButtonLetsThePressThroughAndGetsTheHover() {
        let f = Fixture()
        let button = f.control(.button, rect(0, 0, 100, 40))
        var presses = 0
        button.handlers.activated = { presses += 1 }
        let hover = hoverOnly(f, "hover", rect(0, 0, 200, 100))
        XCTAssertFalse(hover.takesPresses)
        XCTAssertTrue(hover.tracksHover)
        XCTAssertTrue(f.window.hitTest(point(10, 10)) === button, "the press hit test passes the hover-only element")
        XCTAssertTrue(f.window.hoverTarget(at: point(10, 10)) === hover, "the hover hit test stops at it")

        f.window.userPointerMove(to: point(10, 10))
        XCTAssertEqual(f.log.entries, ["hover.entered"])
        XCTAssertEqual(f.window.hoveredElements.map(\.accessibility.identifier), ["hover"])
        f.window.userClick(at: point(10, 10))
        XCTAssertEqual(presses, 1, "the press reaches the button")
        XCTAssertEqual(f.log.entries, ["hover.entered"], "the click changes no hover")
        f.window.userPointerMove(to: point(300, 10))
        XCTAssertEqual(f.log.entries, ["hover.entered", "hover.exited"])
    }

    func testAHoverOnlyElementBehindAButtonGetsHoverWhereTheButtonDoesNotCoverIt() {
        let f = Fixture()
        let hover = hoverOnly(f, "hover", rect(0, 0, 200, 100))
        let button = f.control(.button, rect(0, 0, 100, 40))
        var presses = 0
        button.handlers.activated = { presses += 1 }
        XCTAssertTrue(f.window.hitTest(point(10, 10)) === button)
        XCTAssertTrue(f.window.hoverTarget(at: point(10, 10)) === button,
                      "the button is in front, and counts for hover since it takes presses")
        XCTAssertTrue(f.window.hoverTarget(at: point(150, 50)) === hover)

        f.window.userPointerMove(to: point(10, 10))
        XCTAssertEqual(f.log.entries, [], "the hover element is behind the button, not its ancestor")
        f.window.userClick(at: point(10, 10))
        XCTAssertEqual(presses, 1)
        f.window.userPointerMove(to: point(150, 50))
        XCTAssertEqual(f.log.entries, ["hover.entered"])
        f.window.userClick(at: point(150, 50))
        XCTAssertEqual(presses, 1, "a click on the uncovered part reaches nothing")
    }

    func testAContextMenuMakesAHoverElementTakePresses() {
        let f = Fixture()
        let button = f.control(.button, rect(0, 0, 100, 40))
        var presses = 0
        button.handlers.activated = { presses += 1 }
        let hover = hoverOnly(f, "hover", rect(0, 0, 200, 100))
        let menu = f.menu("Context", [MenuItem(title: "Cut", tag: 1)])
        hover.contextMenu = menu
        XCTAssertTrue(hover.takesPresses)
        XCTAssertTrue(f.window.hitTest(point(10, 10)) === hover)
        f.window.userClick(at: point(10, 10))
        XCTAssertEqual(presses, 0, "the hover element now stops the press")
        f.window.userClick(at: point(10, 10), button: .secondary)
        XCTAssertTrue(menu.isOpen)
        XCTAssertTrue(f.window.hoverTarget(at: point(10, 10)) === hover)
    }

    func testAHoverElementThatIsTheButtonsAncestorIsEnteredOverTheButton() {
        let f = Fixture()
        let hover = hoverOnly(f, "hover", rect(0, 0, 200, 100))
        let button = f.control(.button, rect(10, 10, 100, 40), in: hover)
        var presses = 0
        button.handlers.activated = { presses += 1 }
        f.window.userPointerMove(to: point(20, 20))
        XCTAssertEqual(f.log.entries, ["hover.entered"])
        f.window.userClick(at: point(20, 20))
        XCTAssertEqual(presses, 1)
    }

    func testAMoveHandlerOnATrackingElementIsHoverAndOnOtherElementsAPressHandler() {
        let f = Fixture()
        let target = f.target("behind", rect(0, 0, 200, 200))
        let tracker = hoverOnly(f, "front", rect(0, 0, 200, 200), moves: true)
        XCTAssertFalse(tracker.takesPresses, "a move handler while tracking is hover")
        f.window.userPointerMove(to: point(10, 10))
        XCTAssertEqual(f.log.entries, ["front.entered", "front.hover(10, 10)"], "a move with no button follows hover")
        f.log.clear()
        f.window.userPointerDown(at: point(10, 10))
        f.window.userPointerMove(to: point(20, 20))
        f.window.userPointerUp(at: point(20, 20))
        XCTAssertEqual(f.log.entries, ["behind.down(10, 10)", "behind.moved(20, 20)", "behind.up(20, 20)"],
                       "presses and moves with a button go behind it")
        tracker.tracksPointer = false
        XCTAssertTrue(tracker.takesPresses, "without tracking, the move handler is for moves while pressed")
        XCTAssertTrue(f.window.hitTest(point(10, 10)) === tracker)
        _ = target
    }

    func testKeyFocusModifierAndAccessibilityHandlersTakeNoPresses() {
        let f = Fixture()
        let behind = f.target("behind", rect(0, 0, 100, 100))
        let front = f.container(rect(0, 0, 100, 100))
        front.input.keyDown = { _ in true }
        front.input.keyUp = { _ in true }
        front.input.modifiersChanged = { _ in }
        front.input.focusChanged = { _ in }
        front.input.accessibilityActivated = {}
        front.input.accessibilityAction = { _ in }
        front.input.pointerEntered = { _ in }
        XCTAssertFalse(front.takesPresses)
        XCTAssertFalse(front.tracksHover, "hover handlers count only while tracking the pointer")
        XCTAssertTrue(f.window.hitTest(point(10, 10)) === behind)
        XCTAssertTrue(f.window.hoverTarget(at: point(10, 10)) === behind)
        for handler in ["down", "up", "canceled", "scrolled", "magnified"] {
            var input = InputHandlers()
            switch handler {
            case "down": input.pointerDown = { _ in false }
            case "up": input.pointerUp = { _ in false }
            case "canceled": input.pointerCanceled = {}
            case "scrolled": input.scrolled = { _ in false }
            default: input.magnified = { _ in false }
            }
            XCTAssertTrue(input.takePresses(tracksPointer: true), handler)
        }
    }

    func testScrollsGoWherePressesGo() {
        let f = Fixture()
        let behind = f.container(rect(0, 0, 100, 100))
        var scrolls = 0
        behind.input.scrolled = { _ in scrolls += 1; return true }
        _ = hoverOnly(f, "front", rect(0, 0, 100, 100))
        XCTAssertTrue(f.window.userScroll(at: point(10, 10), delta: CGSize(width: 0, height: 3)))
        XCTAssertEqual(scrolls, 1)
    }
}

// MARK: - A2: a window's content inside its frame

@MainActor
final class WindowInsetsTests: XCTestCase {
    func testByDefaultTheFrameIsTheContentAndTheTitleBar() {
        let f = Fixture()
        XCTAssertEqual(f.window.contentInsets, PlatformInsets(top: 32))
        XCTAssertEqual(f.window.frame, rect(0, 0, 400, 332))
        f.window.menuBar = f.menu("Bar", [])
        XCTAssertEqual(f.window.frame, rect(0, 0, 400, 332), "a menu bar has no height by default")
    }

    func testAMenuBarGrowsTheFrameAndKeepsTheContentSize() {
        let f = Fixture()
        f.platform.menuBarHeight = 40
        let log = EventLog()
        let recorder = WindowDelegateRecorder("w", log: log)
        f.window.delegate = recorder
        f.window.frame = rect(100, 50, 400, 332)
        log.clear()
        f.window.menuBar = f.menu("Bar", [])
        XCTAssertEqual(f.window.contentSize, CGSize(width: 400, height: 300))
        XCTAssertEqual(f.window.frame, rect(100, 50, 400, 372))
        XCTAssertEqual(f.window.titleBarHeight, 72)
        XCTAssertEqual(f.window.contentInsets.top, 72)
        XCTAssertEqual(f.window.contentOriginOnScreen, point(100, 122))
        XCTAssertEqual(log.entries, [], "neither the origin nor the content size changed")
        f.window.userPointerMove(to: point(0, 0))
        XCTAssertEqual(f.platform.pointerLocation, point(100, 122))
        f.window.menuBar = nil
        XCTAssertEqual(f.window.frame, rect(100, 50, 400, 332))
        XCTAssertEqual(f.root.frame, rect(0, 0, 400, 300))
    }

    func testAMaximizedWindowKeepsItsFrameAndItsContentShrinks() {
        let f = Fixture()
        f.platform.menuBarHeight = 40
        f.window.userTogglesMaximize()
        XCTAssertEqual(f.window.frame, rect(0, 0, 1920, 1040))
        let log = EventLog()
        let recorder = WindowDelegateRecorder("w", log: log)
        f.window.delegate = recorder
        f.window.menuBar = f.menu("Bar", [])
        XCTAssertEqual(f.window.frame, rect(0, 0, 1920, 1040))
        XCTAssertEqual(f.window.contentSize, CGSize(width: 1920, height: 1040 - 32 - 40))
        XCTAssertEqual(log.entries, ["w.resize((1920, 968))"])
    }

    func testBordersAtTheSidesAndBottom() {
        let f = Fixture()
        f.platform.windowBorderWidth = 2
        XCTAssertEqual(f.window.contentInsets, PlatformInsets(top: 32, leading: 2, bottom: 2, trailing: 2))
        XCTAssertEqual(f.window.frame, rect(0, 0, 404, 334))
        f.window.frame = rect(10, 20, 504, 434)
        XCTAssertEqual(f.window.contentSize, CGSize(width: 500, height: 400))
        XCTAssertEqual(f.window.contentOriginOnScreen, point(12, 52))
        let borderless = f.platform.makeHeadlessWindow(style: [.borderless])
        XCTAssertEqual(borderless.contentInsets, .zero)
    }

    func testInsetsForAStyleWithoutAWindow() {
        let platform = HeadlessPlatform()
        platform.menuBarHeight = 24
        platform.windowBorderWidth = 1
        XCTAssertEqual(platform.windowContentInsets(for: [.titled, .closable], hasMenuBar: false),
                       PlatformInsets(top: 32, leading: 1, bottom: 1, trailing: 1))
        XCTAssertEqual(platform.windowContentInsets(for: [.titled], hasMenuBar: true),
                       PlatformInsets(top: 56, leading: 1, bottom: 1, trailing: 1))
        XCTAssertEqual(platform.windowContentInsets(for: [.titled, .fullSizeContent], hasMenuBar: true),
                       PlatformInsets(top: 24, leading: 1, bottom: 1, trailing: 1),
                       "full-size content extends under the title bar, not under the menu bar")
        XCTAssertEqual(platform.windowContentInsets(for: [.borderless], hasMenuBar: false), .zero)
        XCTAssertEqual(platform.windowContentInsets(for: [], hasMenuBar: false),
                       PlatformInsets(top: 0, leading: 1, bottom: 1, trailing: 1))
    }
}

// MARK: - B3: gesture phases

@MainActor
final class GesturePhaseTests: XCTestCase {
    func testAWheelHasNoPhaseAndATouchpadGestureHasPhasesAndMomentum() {
        let f = Fixture()
        let element = f.container(rect(0, 0, 100, 100))
        var events: [ScrollEvent] = []
        element.input.scrolled = { events.append($0); return true }
        f.window.userScroll(at: point(10, 10), delta: CGSize(width: 0, height: 48))
        XCTAssertEqual(events.map(\.phase), [.none])
        XCTAssertEqual(events.map(\.momentumPhase), [.none])
        events.removeAll()
        f.window.userScrollGesture(at: point(10, 10), deltas: [CGSize(width: 0, height: 5), CGSize(width: 0, height: 7)],
                                   momentumDeltas: [CGSize(width: 0, height: 3), CGSize(width: 0, height: 1)])
        XCTAssertEqual(events.map(\.phase), [.began, .changed, .changed, .ended, .none, .none, .none])
        XCTAssertEqual(events.map(\.momentumPhase), [.none, .none, .none, .none, .began, .changed, .ended])
        XCTAssertEqual(events.map { Double($0.delta.height) }, [0, 5, 7, 0, 3, 1, 0])
        XCTAssertTrue(events.allSatisfy(\.isPrecise))
    }

    func testAPinchHasPhases() {
        let f = Fixture()
        let element = f.container(rect(0, 0, 100, 100))
        var events: [MagnifyEvent] = []
        element.input.magnified = { events.append($0); return true }
        XCTAssertTrue(f.window.userPinch(at: point(10, 10), steps: [0.1, 0.05]))
        XCTAssertEqual(events.map(\.phase), [.began, .changed, .changed, .ended])
        XCTAssertEqual(events.map(\.magnification), [0, 0.1, 0.05, 0])
        f.window.userMagnify(at: point(10, 10), by: 0.2, phase: .cancelled)
        XCTAssertEqual(events.last?.phase, .cancelled)
    }

    func testAScrollElementScrollsForEachPhasedEvent() {
        let f = Fixture()
        let scroll = f.platform.makeScroll() as! HeadlessScrollElement
        scroll.frame = rect(0, 0, 100, 100)
        f.root.insertChild(scroll, at: nil)
        f.container(rect(0, 0, 100, 400), in: scroll)
        f.window.userScrollGesture(at: point(50, 50), deltas: [CGSize(width: 0, height: -30)],
                                   momentumDeltas: [CGSize(width: 0, height: -20)])
        XCTAssertEqual(scroll.offset, point(0, 50))
    }
}

// MARK: - B4: live resize and a maximum content size

@MainActor
final class LiveResizeTests: XCTestCase {
    func testAUserResizeIsOneLiveResize() {
        let f = Fixture()
        let log = EventLog()
        let recorder = WindowDelegateRecorder("w", log: log)
        f.window.delegate = recorder
        XCTAssertTrue(f.window.userResizes(through: [CGSize(width: 500, height: 300), CGSize(width: 500, height: 300),
                                                     CGSize(width: 600, height: 350)]))
        XCTAssertEqual(log.entries, ["w.liveResize(true)", "w.resize((500, 300))", "w.resize((600, 350))",
                                     "w.liveResize(false)"])
        XCTAssertFalse(f.window.isInLiveResize)
        log.clear()
        f.window.contentSize = CGSize(width: 10, height: 10)
        XCTAssertEqual(log.entries, ["w.resize((10, 10))"], "a size set by a call is no live resize")
    }

    func testTheLimitsBindTheUserOnly() {
        let f = Fixture()
        f.window.minimumContentSize = CGSize(width: 200, height: 100)
        f.window.maximumContentSize = CGSize(width: 600, height: CGFloat.infinity)
        XCTAssertEqual(f.window.contentSize, CGSize(width: 400, height: 300), "setting a limit resizes nothing")
        f.window.userResizes(to: CGSize(width: 900, height: 50))
        XCTAssertEqual(f.window.contentSize, CGSize(width: 600, height: 100))
        f.window.contentSize = CGSize(width: 900, height: 50)
        XCTAssertEqual(f.window.contentSize, CGSize(width: 900, height: 50), "a call is applied as given")
    }

    func testMaximizingStopsAtTheMaximum() {
        let f = Fixture()
        f.window.maximumContentSize = CGSize(width: 800, height: 600)
        f.window.userTogglesMaximize()
        XCTAssertEqual(f.window.frame, rect(0, 0, 800, 632))
        XCTAssertTrue(f.window.isMaximized)
    }
}

// MARK: - B5, B13, note 124: activation

@MainActor
final class ActivationTests: XCTestCase {
    final class AppLog: PlatformApplicationDelegate {
        let log: EventLog
        init(_ log: EventLog) { self.log = log }
        func applicationDidLaunch() {}
        func applicationShouldTerminate() -> Bool { true }
        func applicationWillTerminate() {}
        func application(open urls: [URL]) {}
        func applicationAppearanceDidChange() {}
        func applicationWillWait() {}
        func applicationDidChangeActive(_ isActive: Bool) { log.add("app.active(\(isActive))") }
    }

    func testThePressThatActivatesItsWindowSaysSo() {
        let f = Fixture()
        let other = f.platform.makeHeadlessWindow()
        other.show(activating: true)
        let element = f.container(rect(0, 0, 100, 100))
        var flags: [Bool] = []
        element.input.pointerDown = { flags.append($0.activatedWindow); return true }
        element.input.pointerUp = { flags.append($0.activatedWindow); return true }
        f.window.userClick(at: point(10, 10))
        f.window.userClick(at: point(10, 10))
        XCTAssertEqual(flags, [true, false, false, false])
    }

    func testTheApplicationIsActiveWhileOneOfItsWindowsIs() {
        let platform = HeadlessPlatform()
        let log = EventLog()
        let app = AppLog(log)
        platform.launch(delegate: app)
        let a = platform.makeHeadlessWindow(), b = platform.makeHeadlessWindow()
        let recorderA = WindowDelegateRecorder("a", log: log), recorderB = WindowDelegateRecorder("b", log: log)
        a.delegate = recorderA
        b.delegate = recorderB
        XCTAssertFalse(platform.isApplicationActive)
        a.show(activating: true)
        b.show(activating: true)
        platform.userSwitchesToAnotherApplication()
        b.userActivates()
        b.hide()
        XCTAssertEqual(log.entries, ["app.active(true)", "a.active(true)", "a.occlusion(true)",
                                     "a.active(false)", "b.active(true)", "b.occlusion(true)",
                                     "b.active(false)", "app.active(false)",
                                     "app.active(true)", "b.active(true)",
                                     "b.active(false)", "app.active(false)", "b.occlusion(false)"])
    }

    func testDeactivatingAWindowDismissesItsPopovers() {
        let f = Fixture()
        let anchor = f.container(rect(10, 10, 20, 20))
        var dismissed = 0
        let content = f.platform.makeContainer()
        XCTAssertTrue(f.platform.showPopover(content, size: CGSize(width: 50, height: 50), anchor: anchor,
                                             anchorRect: rect(0, 0, 20, 20), preferredEdge: .bottom) { dismissed += 1 })
        let other = f.platform.makeHeadlessWindow()
        other.show(activating: true)
        XCTAssertEqual(dismissed, 1)
        XCTAssertTrue(f.window.popovers.isEmpty)
        f.window.userActivates()
        XCTAssertTrue(f.platform.showPopover(content, size: CGSize(width: 50, height: 50), anchor: anchor,
                                             anchorRect: rect(0, 0, 20, 20), preferredEdge: .bottom) { dismissed += 1 })
        f.platform.userSwitchesToAnotherApplication()
        XCTAssertEqual(dismissed, 2)
    }
}

// MARK: - B6: clearing focus

@MainActor
final class ClearFocusTests: XCTestCase {
    func testClearingFocusFocusesNothingAndKeysGoToTheRoot() {
        let f = Fixture()
        let field = f.field()
        var focus: [Bool] = []
        field.input.focusChanged = { focus.append($0) }
        var rootKeys = 0
        f.root.input.keyDown = { _ in rootKeys += 1; return true }
        field.userTypes("ab")
        XCTAssertTrue(field.isEditing)
        f.window.clearFocus()
        XCTAssertNil(f.window.focusedElement)
        XCTAssertEqual(focus, [true, false])
        XCTAssertFalse(field.isEditing, "the edit session ends")
        f.window.userPressesKey(VirtualKey.letter("c"), characters: "c")
        XCTAssertEqual(rootKeys, 1)
        XCTAssertEqual(field.text, "ab")
        f.window.clearFocus()
        XCTAssertEqual(focus, [true, false], "nothing focused: nothing happens")
    }
}

// MARK: - B7: controls

@MainActor
final class ControlRevisionTests: XCTestCase {
    func testARadioButtonOnlyTurnsOn() {
        let f = Fixture()
        let radio = f.control(.radioButton, rect(0, 0, 100, 32))
        var values: [Double] = []
        radio.handlers.valueChanged = { values.append($0) }
        f.window.userClick(at: point(10, 10))
        f.window.userClick(at: point(10, 10))
        XCTAssertEqual(values, [1], "a second click leaves it on and reports nothing")
        radio.value = 0
        XCTAssertTrue(radio.focus())
        f.window.userPressesKey(VirtualKey.space, characters: " ")
        XCTAssertEqual(values, [1, 1])
        XCTAssertTrue(radio.userPresses())
        XCTAssertEqual(values, [1, 1], "already on")
        radio.title = "Large"
        let m = HeadlessControl.sizeMetrics(.regular)
        XCTAssertEqual(radio.measure(CGSize(width: 10, height: 10)).width, m.indicator + 8 + 5 * 0.6 * m.fontSize, accuracy: 1e-9)
    }

    func testAToggleButtonFlipsAndIsNotActivated() {
        let f = Fixture()
        let toggle = f.control(.toggleButton, rect(0, 0, 100, 32))
        var log: [String] = []
        toggle.handlers.valueChanged = { log.append("value \($0)") }
        toggle.handlers.activated = { log.append("activated") }
        f.window.userClick(at: point(10, 10))
        XCTAssertTrue(toggle.focus())
        f.window.userPressesKey(VirtualKey.enter)
        f.window.userPressesKey(VirtualKey.space, characters: " ")
        XCTAssertEqual(log, ["value 1.0", "value 0.0", "value 1.0"])
    }

    func testAMixedCheckBoxTurnsOnWhenClicked() {
        let f = Fixture()
        let check = f.control(.checkBox, rect(0, 0, 100, 32))
        check.value = -1
        XCTAssertEqual(check.value, -1, "a mixed value is kept as set")
        var values: [Double] = []
        check.handlers.valueChanged = { values.append($0) }
        f.window.userClick(at: point(10, 10))
        f.window.userClick(at: point(10, 10))
        XCTAssertEqual(values, [1, 0])
    }

    func testTheUserCannotChooseADisabledItem() {
        let f = Fixture()
        let picker = f.control(.picker)
        picker.items = ["a", "b", "c", "d"]
        picker.disabledItems = [1, 2]
        var values: [Double] = []
        picker.handlers.valueChanged = { values.append($0) }
        XCTAssertFalse(picker.userSelects(index: 1))
        XCTAssertTrue(picker.focus())
        f.window.userPressesKey(VirtualKey.down)
        XCTAssertEqual(values, [3], "the arrow passes the disabled items by")
        f.window.userPressesKey(VirtualKey.down)
        f.window.userPressesKey(VirtualKey.up)
        XCTAssertEqual(values, [3, 0])
        picker.value = 2
        XCTAssertEqual(picker.value, 2, "a call may select a disabled item")
        picker.items = ["x", "y"]
        XCTAssertEqual(picker.disabledItems, [], "new items are all enabled")

        let segmented = f.control(.segmented, rect(0, 50, 90, 30))
        segmented.items = ["a", "b", "c"]
        segmented.disabledItems = [2]
        var segments: [Double] = []
        segmented.handlers.valueChanged = { segments.append($0) }
        f.window.userClick(at: point(75, 60))
        f.window.userClick(at: point(45, 60))
        XCTAssertEqual(segments, [1], "a click on a disabled segment does nothing")
    }

    func testContentInsetsComeFromTheTable() {
        let f = Fixture()
        let m = HeadlessControl.sizeMetrics(.regular)
        let v = (m.height - f.platform.lineHeightFactor * m.fontSize) / 2
        XCTAssertEqual(f.control(.button).contentInsets,
                       PlatformInsets(top: v, leading: m.padding, bottom: v, trailing: m.padding))
        XCTAssertEqual(f.control(.checkBox).contentInsets, PlatformInsets(top: v, leading: m.indicator + 8, bottom: v))
        XCTAssertEqual(f.control(.picker).contentInsets,
                       PlatformInsets(top: v, leading: m.padding, bottom: v, trailing: m.padding + m.indicator))
        XCTAssertEqual(f.control(.slider).contentInsets, .zero)
        let small = f.control(.button)
        small.controlSize = .small
        XCTAssertEqual(small.contentInsets.leading, HeadlessControl.sizeMetrics(.small).padding)
    }

    func testScrollIndicatorsPerAxis() {
        let f = Fixture()
        let scroll = f.platform.makeScroll() as! HeadlessScrollElement
        XCTAssertTrue(scroll.showsHorizontalIndicator && scroll.showsVerticalIndicator)
        scroll.showsHorizontalIndicator = false
        XCTAssertTrue(scroll.showsIndicators, "either shown")
        scroll.showsVerticalIndicator = false
        XCTAssertFalse(scroll.showsIndicators)
        scroll.showsIndicators = true
        XCTAssertTrue(scroll.showsHorizontalIndicator && scroll.showsVerticalIndicator)
    }
}

// MARK: - B8, B9, notes 87 and 88: fields and text

@MainActor
final class FieldRevisionTests: XCTestCase {
    /// The field's font: the regular size's 14 points, so a character is 8.4
    /// wide and a line 16.8 high.
    private func editor(_ f: Fixture, width: CGFloat = 100) -> HeadlessField {
        f.field(.textEditor, rect(0, 0, width, 200))
    }

    func testLineBreaksReadBackAsLineFeeds() {
        let f = Fixture()
        let field = editor(f)
        field.text = "a\r\nb\rc"
        XCTAssertEqual(field.text, "a\nb\nc")
        field.selection = NSRange(location: 5, length: 0)
        field.insert("x\r\ny")
        XCTAssertEqual(field.text, "a\nb\nc" + "x\ny")
        XCTAssertEqual(field.selection, NSRange(location: 8, length: 0))
    }

    func testASelectionNeverSplitsASurrogatePair() {
        let f = Fixture()
        let field = f.field()
        field.text = "a😀b"
        field.selection = NSRange(location: 2, length: 0)
        XCTAssertEqual(field.selection, NSRange(location: 1, length: 0))
        field.selection = NSRange(location: 0, length: 2)
        XCTAssertEqual(field.selection, NSRange(location: 0, length: 1))
    }

    func testWrappingAndTheHeightItGives() {
        let f = Fixture()
        let field = editor(f)
        field.text = String(repeating: "x", count: 20)
        XCTAssertTrue(field.wrapsLines)
        XCTAssertEqual(field.contentHeight(forWidth: 84), 2 * 16.8, accuracy: 1e-9)
        field.wrapsLines = false
        XCTAssertEqual(field.contentHeight(forWidth: 84), 16.8, accuracy: 1e-9)
        XCTAssertFalse(f.field().wrapsLines, "a single-line field does not wrap")
    }

    func testTextInsetsReplaceThePlatformsPadding() {
        let f = Fixture()
        let field = editor(f)
        let padding = field.contentInsets
        XCTAssertNil(field.textInsets)
        field.textInsets = PlatformInsets(top: 8, leading: 5, bottom: 8, trailing: 5)
        XCTAssertEqual(field.contentInsets, PlatformInsets(top: 8, leading: 5, bottom: 8, trailing: 5))
        field.textInsets = nil
        XCTAssertEqual(field.contentInsets, padding)
    }

    func testScrollersAndRangesScrolledToVisible() {
        let f = Fixture()
        let field = editor(f)
        XCTAssertFalse(field.showsHorizontalScroller)
        XCTAssertTrue(field.showsVerticalScroller)
        field.showsHorizontalScroller = true
        field.showsVerticalScroller = false
        XCTAssertTrue(field.showsHorizontalScroller && !field.showsVerticalScroller)
        field.text = "hello"
        field.scrollRangeToVisible(NSRange(location: 2, length: 10))
        XCTAssertEqual(field.rangesScrolledToVisible, [NSRange(location: 2, length: 3)])
    }

    func testTheRectangleOfACharactersLine() {
        let f = Fixture()
        // 100 wide, less the editor's padding of 12 on each side: 76 points,
        // so 9 characters of 8.4 to a line.
        let field = editor(f)
        field.text = "abcdefghijklm\nxy\n"
        let first = field.lineRect(containing: 3)
        XCTAssertEqual(Double(first.minY), 0)
        XCTAssertEqual(Double(first.width), 9 * 8.4, accuracy: 1e-9)
        XCTAssertEqual(Double(first.height), 16.8, accuracy: 1e-9)
        let second = field.lineRect(containing: 10)
        XCTAssertEqual(Double(second.minY), 16.8, accuracy: 1e-9)
        XCTAssertEqual(Double(second.width), 4 * 8.4, accuracy: 1e-9, "the wrapped rest and the line break")
        XCTAssertEqual(Double(field.lineRect(containing: 15).minY), 2 * 16.8, accuracy: 1e-9)
        let end = field.lineRect(containing: 17)
        XCTAssertEqual(Double(end.minY), 3 * 16.8, accuracy: 1e-9, "the end is on the empty last line")
        XCTAssertEqual(Double(end.width), 0)
        field.wrapsLines = false
        XCTAssertEqual(Double(field.lineRect(containing: 10).minY), 0, "without wrapping, one line")
    }

    func testTheRectangleOfALineOfLaidOutText() {
        let platform = HeadlessPlatform()
        let runs = [TextRun("ab😀d\nxyz", font: FontDescription(size: 10), color: .black)]
        let options = TextLayoutOptions(alignment: .center, lineSpacing: 2)
        let proposed = CGSize(width: 100, height: CGFloat.infinity)
        let first = platform.textLineRect(runs, options: options, proposed: proposed, index: 3)
        XCTAssertEqual(first, CGRect(x: (100 - 24) / 2, y: 0, width: 24, height: 12), "inside the surrogate pair: four characters and a line break")
        let second = platform.textLineRect(runs, options: options, proposed: proposed, index: 6)
        XCTAssertEqual(second, CGRect(x: (100 - 18) / 2, y: 14, width: 18, height: 12))
        XCTAssertEqual(platform.textLineRect(runs, options: options, proposed: proposed, index: 99).minY, 14)
        let limited = TextLayoutOptions(lineLimit: 1)
        XCTAssertEqual(platform.textLineRect(runs, options: limited, proposed: proposed, index: 6).minY, 0,
                       "past the line limit: the last line kept")
        XCTAssertEqual(platform.textLineRect([], options: options, proposed: proposed, index: 0), .zero)
    }

    func testClippingMeasuresAsTailTruncation() {
        let platform = HeadlessPlatform()
        let runs = [TextRun("clipped text", font: FontDescription(size: 10), color: .black)]
        let proposed = CGSize(width: 30, height: 12)
        XCTAssertEqual(platform.measureText(runs, options: TextLayoutOptions(lineLimit: 1, truncation: .clip),
                                            proposed: proposed),
                       platform.measureText(runs, options: TextLayoutOptions(lineLimit: 1, truncation: .tail),
                                            proposed: proposed))
        let text = platform.makeText() as! HeadlessTextElement
        text.setText(runs, options: TextLayoutOptions(truncation: .clip))
        XCTAssertEqual(text.options.truncation, .clip)
    }
}

// MARK: - B10, note 120: menus

@MainActor
final class MenuRevisionTests: XCTestCase {
    func testSectionHeadersAndDestructiveItems() {
        let f = Fixture()
        let menu = f.menu("Edit", [.sectionHeader("Danger"), MenuItem(title: "Delete", tag: 1, isDestructive: true),
                                   .separator])
        XCTAssertTrue(menu.items[0].isSectionHeader)
        XCTAssertTrue(menu.items[0].isSeparator)
        XCTAssertFalse(menu.items[2].isSectionHeader)
        XCTAssertNil(menu.item(tagged: 0), "a section header has no tag to be found by")
        XCTAssertTrue(menu.item(tagged: 1)!.isDestructive)
        XCTAssertEqual(menu.describe(), "menu \"Edit\"\n  ## \"Danger\"\n  1 \"Delete\" destructive\n  ---")
    }

    func testAMenusTitleChangesAndAnOpenMenuIsDismissedByTheApp() {
        let f = Fixture()
        let sub = f.menu("Sub", [MenuItem(title: "A", tag: 1)])
        let menu = f.menu("Menu", [MenuItem(title: "More", tag: 2, submenu: sub)])
        f.logMenu(menu)
        f.logMenu(sub)
        menu.title = "Renamed"
        XCTAssertEqual(menu.title, "Renamed")
        menu.dismiss()
        XCTAssertEqual(f.log.entries, [], "a closed menu: nothing")
        menu.popUp(at: .zero, in: f.root)
        sub.userOpens()
        menu.dismiss()
        XCTAssertEqual(f.log.entries, ["Menu.open", "Sub.open", "Sub.closed", "Menu.closed"])
        XCTAssertFalse(menu.isOpen || sub.isOpen)
        menu.chosen = nil
        menu.closed = nil
        menu.popUp(at: .zero, in: f.root)
        menu.dismiss()
        XCTAssertEqual(f.log.entries.count, 5, "cleared handlers are not called")
    }

    func testTheContextMenuKeyShowsTheFocusedElementsContextMenu() {
        let f = Fixture()
        let owner = f.container(rect(10, 10, 100, 100))
        let menu = f.menu("Context", [MenuItem(title: "Cut", tag: 1)])
        f.logMenu(menu)
        owner.contextMenu = menu
        let field = f.field(.textField, rect(0, 0, 50, 30), in: owner)
        XCTAssertTrue(field.focus())
        XCTAssertTrue(f.window.userPressesKey(VirtualKey.contextMenu))
        XCTAssertTrue(menu.isOpen)
        XCTAssertTrue(menu.popUpElement === owner)
        XCTAssertEqual(menu.popUpLocation, .zero)
        menu.userDismisses()
        XCTAssertTrue(f.window.userPressesKey(VirtualKey.f10, modifiers: .shift))
        XCTAssertTrue(menu.isOpen)
        menu.userDismisses()
        XCTAssertFalse(f.window.userPressesKey(VirtualKey.f10), "F10 alone is not it")
        owner.input.keyDown = { $0.virtualKey == VirtualKey.contextMenu }
        XCTAssertTrue(f.window.userPressesKey(VirtualKey.contextMenu))
        XCTAssertFalse(menu.isOpen, "a handled key shows nothing")
    }
}

// MARK: - B11: alerts and sheets

@MainActor
final class AlertRevisionTests: XCTestCase {
    private func alert(_ buttons: [PlatformAlert.Button]) -> PlatformAlert {
        PlatformAlert(title: "Replace?", buttons: buttons, suppressionTitle: "Don't ask", isSuppressionChecked: true,
                      windowTitle: "Files")
    }

    func testTheAppDismissesAnAlertItPresented() {
        let platform = HeadlessPlatform()
        var results: [AlertResult] = []
        let session = platform.presentAlert(alert([.init(title: "OK")]), in: nil) { results.append($0) }
        let presentation = platform.pendingAlerts[0]
        XCTAssertTrue(session === presentation)
        XCTAssertEqual(presentation.alert.windowTitle, "Files")
        session?.dismiss(button: -1)
        XCTAssertEqual(results, [AlertResult(button: -1, isSuppressed: true)], "with the check box as it was")
        XCTAssertTrue(presentation.wasDismissedByApp)
        session?.dismiss(button: 0)
        XCTAssertEqual(results.count, 1, "already closed")
        XCTAssertTrue(platform.pendingAlerts.isEmpty)
    }

    func testButtonsCanBeDisabledAndCarryShortcuts() {
        let platform = HeadlessPlatform()
        var results: [Int] = []
        let buttons: [PlatformAlert.Button] = [
            .init(title: "Save", isEnabled: false),
            .init(title: "Don't Save", role: .destructive, shortcut: KeyShortcut(virtualKey: VirtualKey.letter("D"), modifiers: .control)),
            .init(title: "Cancel", role: .cancel),
        ]
        platform.showAlert(alert(buttons), in: nil) { results.append($0.button) }
        let presentation = platform.pendingAlerts[0]
        XCTAssertFalse(presentation.userPressesKey(VirtualKey.enter), "Enter's default button is disabled")
        XCTAssertFalse(presentation.userPressesKey(VirtualKey.letter("D")), "the shortcut needs its modifiers")
        XCTAssertTrue(presentation.userPressesKey(VirtualKey.letter("D"), modifiers: .control))
        XCTAssertEqual(results, [1])

        platform.showAlert(alert(buttons), in: nil) { results.append($0.button) }
        XCTAssertTrue(platform.pendingAlerts[0].userPressesKey(VirtualKey.escape))
        XCTAssertEqual(results, [1, 2])
    }

    func testAShownSheetCanBeResized() {
        let f = Fixture()
        let content = f.platform.makeContainer()
        XCTAssertTrue(f.window.showSheet(content, size: CGSize(width: 200, height: 100)))
        f.window.setSheetSize(CGSize(width: 300, height: 150), for: content)
        let sheet = f.window.currentSheet!
        XCTAssertEqual(sheet.sizes, [CGSize(width: 200, height: 100), CGSize(width: 300, height: 150)])
        XCTAssertEqual(sheet.frameInWindow, rect(50, 0, 300, 150))
    }
}

// MARK: - B12: accessibility

@MainActor
final class AccessibilityRevisionTests: XCTestCase {
    func testSelectedStateCustomActionsAndAnElementThatStandsForItsChildren() {
        let f = Fixture()
        let row = f.container(rect(0, 0, 100, 20))
        row.accessibility = PlatformAccessibility(role: .listItem, label: "Row", isSelected: true,
                                                  customActions: ["Delete", "Archive"], standsForChildren: true)
        var invoked: [Int] = []
        row.input.accessibilityAction = { invoked.append($0) }
        XCTAssertTrue(row.accessibility.isSelected)
        XCTAssertTrue(row.accessibility.standsForChildren)
        XCTAssertTrue(row.userPerformsAccessibilityAction(named: "Archive"))
        XCTAssertFalse(row.userPerformsAccessibilityAction(named: "Rename"))
        XCTAssertEqual(invoked, [1])
        XCTAssertFalse(row.takesPresses, "accessibility handlers take no presses")
    }
}

// MARK: - B13: the application's icon and badge

@MainActor
final class ApplicationIconTests: XCTestCase {
    func testTheIconAndBadgeAreRecorded() {
        let platform = HeadlessPlatform()
        let icon = platform.makeSymbolImage(named: "Home", pointSize: 32, weight: 400)
        platform.applicationIcon = icon
        platform.badgeLabel = "3"
        XCTAssertTrue(platform.applicationIcon === icon)
        XCTAssertEqual(platform.badgeLabel, "3")
        platform.applicationIcon = nil
        platform.badgeLabel = nil
        XCTAssertNil(platform.applicationIcon)
        XCTAssertNil(platform.badgeLabel)
    }
}

// MARK: - B15: a window's own theme

@MainActor
final class WindowThemeTests: XCTestCase {
    func testAWindowsThemeIsItsOwnOrFollowsTheApplications() {
        let platform = HeadlessPlatform()
        let window = platform.makeHeadlessWindow()
        let other = platform.makeHeadlessWindow()
        XCTAssertEqual(window.theme, .system)
        XCTAssertEqual(window.effectiveTheme, .system)
        window.theme = .dark
        platform.setTheme(.light)
        XCTAssertEqual(window.theme, .dark)
        XCTAssertEqual(window.effectiveTheme, .dark, "a theme of its own stays when the application's changes")
        XCTAssertEqual(other.effectiveTheme, .light, "system follows the application's")
        window.theme = .system
        XCTAssertEqual(window.effectiveTheme, .light)
    }
}

// MARK: - B14 and notes 123, 133: rendering, presentations, drags

@MainActor
final class RenderImageAndPresentationTests: XCTestCase {
    func testAnElementRendersToAnImageBeforeReturning() {
        let f = Fixture()
        let row = f.container(rect(10, 10, 120, 24))
        var preview: (any PlatformImage)?
        row.input.pointerDown = { _ in
            preview = row.renderImage(scale: 2)
            return true
        }
        f.window.userPointerDown(at: point(20, 20))
        let image = preview as? HeadlessImage
        XCTAssertEqual(image?.size, CGSize(width: 120, height: 24))
        XCTAssertEqual(image?.scale, 2)
        XCTAssertEqual(image?.source, .elementRender(kind: "container"))
        XCTAssertNil(row.renderImage(scale: 0))
        XCTAssertNotNil(f.platform.makeContainer().renderImage(scale: 1), "an element in no window renders too")
    }

    func testAPopoverStaysInsideTheContentAreaAndIgnoresItsContentsOrigin() {
        let f = Fixture()
        let anchor = f.container(rect(380, 10, 20, 20))
        let content = f.platform.makeContainer() as! HeadlessElement
        content.frame = rect(25, 25, 100, 60)
        let child = f.target("child", rect(0, 0, 100, 60), in: content)
        XCTAssertTrue(f.platform.showPopover(content, size: CGSize(width: 100, height: 60), anchor: anchor,
                                             anchorRect: rect(0, 0, 20, 20), preferredEdge: .bottom) {})
        let popover = f.window.popovers[0]
        XCTAssertEqual(popover.frameInWindow, rect(300, 30, 100, 60), "moved left to stay inside 400 points")
        XCTAssertEqual(content.convertToWindow(.zero), point(300, 30), "the layer places the content")
        XCTAssertTrue(f.window.hitTest(point(305, 35)) === child)
    }

    func testTheClipboardsMarkersAreNotAmongItsTypes() {
        let platform = HeadlessPlatform()
        platform.clipboard.set([DataItem(type: "public.utf8-plain-text", data: Data("secret".utf8)),
                                DataItem(type: "org.nspasteboard.ConcealedType", data: Data())])
        XCTAssertEqual(platform.clipboard.types, ["public.utf8-plain-text"])
        XCTAssertFalse(platform.clipboard.hasType("org.nspasteboard.ConcealedType"))
        XCTAssertNil(platform.clipboard.data(forType: "org.nspasteboard.ConcealedType"))
        XCTAssertTrue(platform.headlessClipboard.isMarked("org.nspasteboard.ConcealedType"))
    }
}
