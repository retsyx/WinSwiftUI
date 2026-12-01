import Foundation
import WSUPlatform

// The amendment to version 2 of the seam (work package 3.18C), checked
// through the protocol on both platforms: `PlatformWindow.element(at:)`
// answers the press hit test with the Swift objects the elements already
// have, the window's root included, and calls no handler. The window is
// never shown, and no input is played.

@MainActor
func elementAtScenario(_ h: Harness, _ runner: Runner) async {
    let window = makeStage(h, size: CGSize(width: 200, height: 150))
    let log = EventLog()
    func pressable(_ name: String, _ frame: CGRect, in parent: any PlatformElement) -> any PlatformElement {
        let element = h.platform.makeContainer()
        element.frame = frame
        element.input.pointerDown = { _ in log.add("\(name) down"); return true }
        element.input.pointerUp = { _ in log.add("\(name) up"); return true }
        parent.insertChild(element, at: nil)
        return element
    }

    h.check(window.element(at: CGPoint(x: 10, y: 10)) == nil, "over an empty root with no handlers: nil")
    let back = pressable("back", CGRect(x: 0, y: 0, width: 120, height: 100), in: window.root)
    let inner = pressable("inner", CGRect(x: 20, y: 20, width: 40, height: 40), in: back)
    h.check(same(window.element(at: CGPoint(x: 10, y: 10)), back),
            "an element with press handlers, as the same object the caller made")
    h.check(same(window.element(at: CGPoint(x: 30, y: 30)), inner), "the deepest element that takes presses")

    let hover = h.platform.makeContainer()
    hover.frame = CGRect(x: 0, y: 0, width: 120, height: 100)
    hover.tracksPointer = true
    hover.input.pointerEntered = { _ in log.add("hover enter") }
    hover.input.pointerExited = { _ in log.add("hover exit") }
    window.root.insertChild(hover, at: nil)
    h.check(same(window.element(at: CGPoint(x: 30, y: 30)), inner),
            "a hover-only element in front is transparent to presses")

    let box = h.platform.makeControl(.checkBox)
    box.frame = CGRect(x: 130, y: 10, width: 40, height: 30)
    window.root.insertChild(box, at: nil)
    let found = window.element(at: CGPoint(x: 140, y: 20))
    h.check(same(found, box) && found is any PlatformControl, "a control, as its control object")

    let hidden = pressable("hidden", CGRect(x: 0, y: 0, width: 120, height: 100), in: window.root)
    hidden.isHidden = true
    h.check(same(window.element(at: CGPoint(x: 30, y: 30)), inner), "a hidden element is passed over")
    hidden.removeFromParent()

    h.check(window.element(at: CGPoint(x: 180, y: 140)) == nil, "where nothing takes presses: nil")
    window.root.input.pointerDown = { _ in log.add("root down"); return false }
    h.check(same(window.element(at: CGPoint(x: 180, y: 140)), window.root),
            "the root, once it has a press handler, as the window's root object")
    window.root.input = InputHandlers()

    h.check(log.entries.isEmpty, "asking called no handler (\(log.entries))")
    window.close()
    await h.turns(1)
    h.check(window.element(at: CGPoint(x: 30, y: 30)) == nil, "a closed window answers nil")
}
