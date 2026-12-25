@testable import WSUAppKit
import WSUObjectiveC
import WSUPlatform
import XCTest

/// Records a switch's state when its action arrives.
private final class SwitchTarget: NSObject {
    var states: [NSControl.StateValue] = []

    func flipped(_ sender: Any?) { states.append((sender as? NSSwitch)?.state ?? .mixed) }

    static let register: Void = {
        _objcRegisterMethod(SwitchTarget.self, "flipped:") { o, a in o.flipped(a[0]) }
    }()
}

final class SwitchTests: XCTestCase {
    @MainActor
    private func makeSwitch() -> (NSWindow, NSSwitch, SwitchTarget) {
        _ = SwitchTarget.register
        let target = SwitchTarget(), window = makeShownWindow(), control = NSSwitch(frame: rect(20, 30, 40, 32))
        control.target = target
        control.action = "flipped:"
        window.contentView?.addSubview(control)
        return (window, control, target)
    }

    @MainActor
    private func shown(_ control: NSSwitch) -> HeadlessControl { control._shownElement as! HeadlessControl }

    func testItIsThePlatformsSwitch() {
        onMainActor {
            installHeadlessPlatform()
            let (_, control, target) = makeSwitch()
            XCTAssertEqual(shown(control).controlKind, .toggle)
            XCTAssertEqual(control.state, .off)
            control.state = .on
            XCTAssertEqual(shown(control).value, 1)
            control.state = .off
            XCTAssertEqual(shown(control).value, 0)
            control.state = .mixed
            XCTAssertEqual(control.state, .on, "any value but off is on")
            XCTAssertEqual(target.states, [], "setting the state sends nothing")

            shown(control).performPress()
            XCTAssertEqual(target.states, [.off])
            XCTAssertEqual(control.state, .off)
            XCTAssertEqual(control.integerValue, 0)

            control.controlSize = .mini
            XCTAssertEqual(shown(control).controlSize, .mini)
            XCTAssertEqual(control.intrinsicContentSize, shown(control).measure(CGSize(width: CGFloat.infinity, height: .infinity)))
            control.cell = NSCell()
            XCTAssertNil(control.cell, "a switch has no cell")
        }
    }

    func testAClickAnAppSends() {
        onMainActor {
            installHeadlessPlatform()
            let (window, control, target) = makeSwitch()
            control.performClick(nil)
            XCTAssertEqual(target.states, [.on])
            XCTAssertEqual(shown(control).value, 1)
            func send(_ type: NSEvent.EventType, at x: CGFloat) {
                window.sendEvent(NSEvent.mouseEvent(
                    with: type, location: control.convert(NSPoint(x: x, y: 10), to: nil), modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
            }
            send(.leftMouseDown, at: 10)
            send(.leftMouseUp, at: 10)
            XCTAssertEqual(target.states, [.on, .off])
            send(.leftMouseDown, at: 10)
            send(.leftMouseUp, at: 200)
            XCTAssertEqual(target.states.count, 2, "released outside")
            control.isEnabled = false
            control.performClick(nil)
            send(.leftMouseDown, at: 10)
            send(.leftMouseUp, at: 10)
            XCTAssertEqual(target.states.count, 2)
            XCTAssertFalse(shown(control).isEnabled)
        }
    }
}

final class ProgressIndicatorTests: XCTestCase {
    @MainActor
    private func makeIndicator() -> (NSProgressIndicator, HeadlessControl) {
        let window = makeShownWindow(), indicator = NSProgressIndicator(frame: rect(20, 30, 200, 20))
        window.contentView?.addSubview(indicator)
        return (indicator, indicator._shownControl as! HeadlessControl)
    }

    func testItShowsHowMuchIsDone() {
        onMainActor {
            installHeadlessPlatform()
            let (indicator, control) = makeIndicator()
            XCTAssertEqual(control.controlKind, .progress)
            XCTAssertEqual(control.frame.size, CGSize(width: 200, height: 20))
            XCTAssertTrue(indicator.isIndeterminate)
            XCTAssertEqual([indicator.minValue, indicator.maxValue, indicator.doubleValue], [0, 100, 0])

            indicator.isIndeterminate = false
            indicator.doubleValue = 25
            indicator.increment(by: 5)
            XCTAssertEqual(indicator.doubleValue, 30)
            XCTAssertEqual(control.value, 30)
            XCTAssertFalse(control.isIndeterminate)
            indicator.minValue = 200
            indicator.maxValue = 300
            indicator.doubleValue = 250
            XCTAssertEqual([control.minimum, control.maximum, control.value], [200, 300, 250])
        }
    }

    func testAnIndeterminateOneMovesWhileItIsAnimated() {
        onMainActor {
            installHeadlessPlatform()
            let (indicator, control) = makeIndicator()
            XCTAssertFalse(control.isIndeterminate, "the platform's would move")
            indicator.startAnimation(nil)
            XCTAssertTrue(control.isIndeterminate)
            XCTAssertFalse(control.isCircular)
            indicator.style = .spinning
            XCTAssertTrue(control.isCircular)
            indicator.stopAnimation(nil)
            XCTAssertFalse(control.isIndeterminate)
            XCTAssertFalse(control.isHidden)

            indicator.isDisplayedWhenStopped = false
            XCTAssertTrue(control.isHidden)
            XCTAssertFalse(indicator.isHidden, "the view itself is not")
            indicator.startAnimation(nil)
            XCTAssertFalse(control.isHidden)
        }
    }

    func testItsSizeFollowsItsStyle() {
        onMainActor {
            installHeadlessPlatform()
            let (indicator, control) = makeIndicator()
            XCTAssertEqual(indicator.intrinsicContentSize, NSSize(width: NSView.noIntrinsicMetric, height: 4))
            indicator.sizeToFit()
            XCTAssertEqual(indicator.frame.size, NSSize(width: 200, height: 4))
            indicator.style = .spinning
            indicator.controlSize = .small
            XCTAssertEqual(control.controlSize, .small)
            let size = indicator.intrinsicContentSize
            XCTAssertEqual(size.width, size.height)
            indicator.sizeToFit()
            XCTAssertEqual(indicator.frame.size, size)
            // Out of a window it is measured the same.
            let apart = NSProgressIndicator()
            apart.style = .spinning
            apart.controlSize = .small
            XCTAssertEqual(apart.intrinsicContentSize, size)

            indicator.removeFromSuperview()
            XCTAssertNil(indicator._shownControl)
        }
    }
}
