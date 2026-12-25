@testable import WSUAppKit
import WSUObjectiveC
import WSUPlatform
import XCTest

/// Records the sender's selection when the action arrives.
private final class SelectionTarget: NSObject {
    var chosen: [Int] = []

    func choose(_ sender: Any?) { chosen.append((sender as? NSSegmentedControl)?.selectedSegment ?? -2) }

    static let register: Void = {
        _objcRegisterMethod(SelectionTarget.self, "choose:") { o, a in o.choose(a[0]) }
    }()
}

final class SegmentedControlTests: XCTestCase {
    /// The width the headless platform gives a segment: 2 × 12 padding and
    /// 0.6 × 14 a character.
    private func segment(_ characters: Int) -> CGFloat { 24 + CGFloat(characters) * 8.4 }

    @MainActor
    private func makeControl(_ labels: [String], width: CGFloat? = nil) -> (NSWindow, NSSegmentedControl, SelectionTarget) {
        _ = SelectionTarget.register
        let target = SelectionTarget(), window = makeShownWindow()
        let control = NSSegmentedControl(labels: labels, trackingMode: .selectOne, target: target, action: "choose:")
        control.frame = NSRect(x: 20, y: 30, width: width ?? control.intrinsicContentSize.width, height: 32)
        window.contentView?.addSubview(control)
        return (window, control, target)
    }

    @MainActor
    private func shown(_ control: NSSegmentedControl) -> HeadlessControl { control._shownElement as! HeadlessControl }

    /// A press at a point of the control and a release at another, as an app
    /// sends them to the window.
    @MainActor
    private func click(_ control: NSSegmentedControl, at x: CGFloat, releasedAt end: CGFloat? = nil) {
        let window = control.window!
        for (type, x) in [(NSEvent.EventType.leftMouseDown, x), (.leftMouseUp, end ?? x)] {
            window.sendEvent(NSEvent.mouseEvent(
                with: type, location: control.convert(NSPoint(x: x, y: control.bounds.midY), to: nil), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        }
    }

    @MainActor
    private func press(_ keyCode: UInt16, _ character: String, in window: NSWindow) {
        window.sendEvent(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: keyCode)!)
    }

    func testItIsThePlatformsSegmentedControl() {
        onMainActor {
            installHeadlessPlatform()
            let (_, control, target) = makeControl(["Shaded", "Edges", "Wire"])
            XCTAssertEqual(control.segmentCount, 3)
            XCTAssertEqual(control.label(forSegment: 1), "Edges")
            XCTAssertEqual(control.selectedSegment, -1, "none is selected at first")
            XCTAssertEqual(control.segmentDistribution, .fill)
            let element = shown(control)
            XCTAssertEqual(element.controlKind, .segmented)
            XCTAssertEqual(element.items, ["Shaded", "Edges", "Wire"])
            XCTAssertEqual(element.value, -1)

            // What is set in code is shown, and sends nothing.
            control.selectedSegment = 2
            XCTAssertEqual(element.value, 2)
            XCTAssertTrue(control.isSelected(forSegment: 2))
            control.setSelected(false, forSegment: 1)
            XCTAssertEqual(control.selectedSegment, 2)
            control.setSelected(false, forSegment: 2)
            XCTAssertEqual(element.value, -1)
            control.setTag(7, forSegment: 1)
            XCTAssertTrue(control.selectSegment(withTag: 7))
            XCTAssertFalse(control.selectSegment(withTag: 8))
            XCTAssertEqual(control.indexOfSelectedItem, 1)
            control.setLabel("Lines", forSegment: 1)
            XCTAssertEqual(element.items, ["Shaded", "Lines", "Wire"])
            XCTAssertEqual(element.value, 1)
            control.setEnabled(false, forSegment: 0)
            XCTAssertEqual(element.disabledItems, [0])
            control.setLabel("Solid", forSegment: 0)
            XCTAssertEqual(element.disabledItems, [0], "still disabled once the items are new")
            XCTAssertFalse(control.isEnabled(forSegment: 0))
            control.segmentCount = 4
            XCTAssertEqual(element.items, ["Solid", "Lines", "Wire", ""])
            control.segmentCount = 1
            XCTAssertEqual(element.items, ["Solid"])
            XCTAssertEqual(control.selectedSegment, -1, "the selected segment is gone")
            control.isEnabled = false
            XCTAssertFalse(element.isEnabled)
            XCTAssertEqual(target.chosen, [])
        }
    }

    func testTheUsersChoiceIsSelectedBeforeTheActionIsSent() {
        onMainActor {
            installHeadlessPlatform()
            let (_, control, target) = makeControl(["One", "Two", "Three"])
            let element = shown(control)
            XCTAssertTrue(element.userSelects(index: 1))
            XCTAssertEqual(control.selectedSegment, 1)
            XCTAssertEqual(target.chosen, [1])
            control.setEnabled(false, forSegment: 2)
            XCTAssertFalse(element.userSelects(index: 2))
            control.isEnabled = false
            XCTAssertFalse(element.userSelects(index: 0))
            XCTAssertEqual(target.chosen, [1])

            // A momentary control has a selection only while it tells of it.
            control.isEnabled = true
            control.selectedSegment = -1
            control.trackingMode = .momentary
            for _ in 0..<2 { XCTAssertTrue(element.userSelects(index: 0)) }
            XCTAssertEqual(target.chosen, [1, 0, 0])
            XCTAssertEqual(control.selectedSegment, -1)
            XCTAssertEqual(element.value, -1)
        }
    }

    func testTheDistributionAndTheWidthsGivenDecideTheSize() {
        onMainActor {
            installHeadlessPlatform()
            _ = SelectionTarget.register
            let control = NSSegmentedControl(labels: ["Perspective", "Top"], trackingMode: .selectOne, target: nil, action: nil)
            for distribution in [NSSegmentedControl.Distribution.fit, .fill, .fillProportionally] {
                control.segmentDistribution = distribution
                XCTAssertEqual(control.intrinsicContentSize.width, segment(11) + segment(3), accuracy: 1e-6)
                XCTAssertEqual(control.intrinsicContentSize.height, 32)
            }
            control.segmentDistribution = .fillEqually
            XCTAssertEqual(control.intrinsicContentSize.width, 2 * segment(11), accuracy: 1e-6)
            control.sizeToFit()
            XCTAssertEqual(control.frame.width, 2 * segment(11), accuracy: 1e-6)

            control.setWidth(200, forSegment: 1)
            XCTAssertEqual(control.width(forSegment: 1), 200)
            XCTAssertEqual(control.width(forSegment: 0), 0)
            XCTAssertEqual(control.intrinsicContentSize.width, 400, accuracy: 1e-6)
            control.segmentDistribution = .fit
            XCTAssertEqual(control.intrinsicContentSize.width, segment(11) + 200, accuracy: 1e-6)
            control.setWidth(0, forSegment: 1)
            control.setLabel("Bottom", forSegment: 1)
            XCTAssertEqual(control.intrinsicContentSize.width, segment(11) + segment(6), accuracy: 1e-6)
            control.controlSize = .small
            XCTAssertEqual(control.intrinsicContentSize.height, 24)
        }
    }

    func testEventsSentToTheWindowChooseTheSegmentUnderThem() {
        onMainActor {
            installHeadlessPlatform()
            let (_, control, target) = makeControl(["Shaded", "Edges", "Translucent", "Wire"], width: 480)
            control.segmentDistribution = .fillEqually
            for index in [1, 3, 0, 2] { click(control, at: 480 * (CGFloat(index) + 0.5) / 4) }
            XCTAssertEqual(target.chosen, [1, 3, 0, 2])
            XCTAssertEqual(shown(control).value, 2)
            click(control, at: 300)
            XCTAssertEqual(target.chosen.count, 4, "it is the selected one already")
            click(control, at: 60, releasedAt: 180)
            click(control, at: 60, releasedAt: 600)
            control.setEnabled(false, forSegment: 0)
            click(control, at: 60)
            control.isEnabled = false
            click(control, at: 180)
            XCTAssertEqual(target.chosen.count, 4)
        }
    }

    func testTheDistributionDecidesWhereTheSegmentsAre() {
        onMainActor {
            installHeadlessPlatform()
            let labels = ["Perspective", "Top"], first = segment(11), last = segment(3)
            /// Whether the first segment ends where it is said to.
            @MainActor func check(_ distribution: NSSegmentedControl.Distribution, width: CGFloat, end: CGFloat, line: UInt = #line) {
                let (_, control, target) = makeControl(labels, width: width)
                control.segmentDistribution = distribution
                click(control, at: end - 1)
                click(control, at: end + 1)
                XCTAssertEqual(target.chosen, [0, 1], line: line)
            }
            check(.fit, width: 300, end: first)
            check(.fill, width: 300, end: first + (300 - first - last) / 2)
            check(.fillEqually, width: 300, end: 150)
            check(.fillProportionally, width: 300, end: 300 * first / (first + last))
            // Too narrow for equal segments: the longer label stays whole.
            check(.fillEqually, width: 190, end: first)

            // What a fitting control has over is no segment's.
            let (_, control, target) = makeControl(labels, width: 300)
            control.segmentDistribution = .fit
            click(control, at: first + last + 5)
            XCTAssertEqual(target.chosen, [])
        }
    }

    func testTheArrowsChooseTheNextEnabledSegment() {
        onMainActor {
            installHeadlessPlatform()
            let (window, control, target) = makeControl(["One", "Two", "Three"])
            control.setEnabled(false, forSegment: 1)
            XCTAssertTrue(window.makeFirstResponder(control))
            XCTAssertTrue(window.headless.focusedElement === control._shownElement)
            press(124, "\u{F703}", in: window)
            press(124, "\u{F703}", in: window)
            press(124, "\u{F703}", in: window)
            XCTAssertEqual(target.chosen, [0, 2], "past the disabled one, and no further than the last")
            press(123, "\u{F702}", in: window)
            XCTAssertEqual(target.chosen, [0, 2, 0])
            control.isEnabled = false
            XCTAssertFalse(control.acceptsFirstResponder)
        }
    }
}
