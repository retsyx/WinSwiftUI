import Foundation
import WSUPlatform

// Version 6 of the seam, checked through the protocol on both platforms:
// hiding the pointer, and hiding it until it moves. The moves are the
// driver's, in a window shown without activation; the real pointer is not
// moved.
// What Windows does with the display count is the bridge's own tests'
// (Bridge/tests/PointerVisibilityTests.cpp).

@MainActor
func pointerHidingScenario(_ h: Harness, _ runner: Runner) async {
    let platform = h.platform
    let window = makeStage(h)
    window.show(activating: false)
    await h.turns(1)
    h.check(!platform.isPointerHidden, "the pointer starts shown")

    platform.setPointerHidden(true)
    h.check(platform.isPointerHidden, "hidden")
    h.driver.move(window, to: CGPoint(x: 20, y: 20))
    h.driver.move(window, to: CGPoint(x: 60, y: 40))
    h.check(platform.isPointerHidden, "moves do not show a pointer hidden that way")
    platform.setPointerHidden(false)
    h.check(!platform.isPointerHidden, "shown again")

    // No turn of the loop comes between hiding and the moves, so the real
    // pointer's moving cannot show it first. Two moves to different points:
    // at least one is somewhere other than where the pointer was hidden.
    platform.setPointerHiddenUntilMoved(true)
    h.check(platform.isPointerHidden, "hidden until it moves")
    h.driver.move(window, to: CGPoint(x: 30, y: 30))
    h.driver.move(window, to: CGPoint(x: 70, y: 50))
    h.check(!platform.isPointerHidden, "a move shows it")
    platform.setPointerHiddenUntilMoved(true)
    platform.setPointerHiddenUntilMoved(false)
    h.check(!platform.isPointerHidden, "false shows it")

    platform.setPointerHidden(true)
    platform.setPointerHiddenUntilMoved(true)
    h.driver.move(window, to: CGPoint(x: 40, y: 40))
    h.driver.move(window, to: CGPoint(x: 80, y: 60))
    h.check(platform.isPointerHidden, "hidden both ways, a move leaves it hidden")
    platform.setPointerHidden(false)
    h.check(!platform.isPointerHidden, "and showing it after the move shows it")

    platform.setPointerHidden(true)
    platform.setPointerHiddenUntilMoved(true)
    platform.setPointerHidden(false)
    h.check(platform.isPointerHidden, "shown while hidden until it moves: still hidden")
    platform.setPointerHiddenUntilMoved(false)
    h.check(!platform.isPointerHidden, "until that ends")
    window.close()
}
