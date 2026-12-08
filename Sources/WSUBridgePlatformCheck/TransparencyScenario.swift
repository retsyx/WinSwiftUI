import Foundation
import WSUPlatform

// Version 5 of the seam, checked through the protocol on both platforms: a
// window that is not opaque, where it lets the pointer through, and whether
// a click activates it. Both platforms must agree on where a window draws.
// The window is never shown, and no input is played; what the desktop
// composes is the bridge's own tests' (Bridge/tests/TransparencyTests.cpp).

@MainActor
func transparencyScenario(_ h: Harness, _ runner: Runner) async {
    let window = makeStage(h, size: CGSize(width: 200, height: 150))
    h.check(window.isOpaque && window.pointerPassThrough == .none && window.activatesOnClick,
            "a new window is opaque, takes the pointer everywhere, and a click activates it")

    let square = h.platform.makeContainer()
    square.frame = CGRect(x: 20, y: 20, width: 40, height: 40)
    square.background = blue
    window.root.insertChild(square, at: nil)
    let circle = h.platform.makeShape()
    circle.frame = CGRect(x: 80, y: 20, width: 40, height: 40)
    circle.setShape(PlatformPath([.ellipse(in: CGRect(x: 0, y: 0, width: 40, height: 40))]), fill: .color(green),
                    usesEvenOddFill: false, stroke: nil, strokeStyle: StrokeStyle(lineWidth: 1))
    window.root.insertChild(circle, at: nil)
    // A canvas over everything, cleared with a transparent colour, with a red
    // stroke along the bottom.
    let canvas = h.platform.makeCanvas()
    canvas.frame = CGRect(x: 0, y: 0, width: 200, height: 150)
    canvas.draw([
        .fill(PlatformPath([.rect(CGRect(x: 0, y: 0, width: 200, height: 150))]), .color(PlatformColor(red: 1, green: 1, blue: 1, alpha: 0)),
              usesEvenOddRule: false),
        .stroke(PlatformPath([.move(to: CGPoint(x: 10, y: 130)), .line(to: CGPoint(x: 190, y: 130))]), .color(red),
                StrokeStyle(lineWidth: 6)),
    ], size: CGSize(width: 200, height: 150))
    window.root.insertChild(canvas, at: nil)

    struct Spot {
        var point: CGPoint
        var draws: Bool
        var what: String
    }
    let spots = [
        Spot(point: CGPoint(x: 40, y: 40), draws: true, what: "a background"),
        Spot(point: CGPoint(x: 100, y: 40), draws: true, what: "a shape's fill"),
        Spot(point: CGPoint(x: 82, y: 22), draws: false, what: "a shape's frame outside its path"),
        Spot(point: CGPoint(x: 100, y: 132), draws: true, what: "a canvas's stroke"),
        Spot(point: CGPoint(x: 100, y: 100), draws: false, what: "a canvas's clear fill"),
    ]
    func checkSpots(_ setting: String, _ expected: (Spot) -> Bool) {
        for spot in spots {
            let takes = window.takesPointer(at: spot.point)
            h.check(takes == expected(spot), "\(setting): \(spot.what) \(takes ? "takes" : "does not take") the pointer")
        }
    }
    checkSpots("opaque") { _ in true }
    window.pointerPassThrough = .transparent
    checkSpots("opaque, transparent pass-through") { _ in true }
    window.isOpaque = false
    h.check(!window.isOpaque, "the window is not opaque, as set")
    checkSpots("not opaque, transparent pass-through") { $0.draws }
    h.check(!window.takesPointer(at: CGPoint(x: 250, y: 40)), "no window takes the pointer outside its frame")
    h.check(window.takesPointer(at: CGPoint(x: 100, y: -window.contentInsets.top / 2)), "its title bar takes it")
    window.pointerPassThrough = .all
    checkSpots("not opaque, all pass through") { _ in false }
    window.pointerPassThrough = .none
    checkSpots("not opaque, none pass through") { _ in true }

    window.activatesOnClick = false
    h.check(!window.activatesOnClick, "a click does not activate it, as set")
    window.activatesOnClick = true

    window.close()
    await h.turns(1)
    h.check(!window.takesPointer(at: CGPoint(x: 40, y: 40)), "a closed window takes no pointer")
}
