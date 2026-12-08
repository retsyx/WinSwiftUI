import Foundation
import WSUPlatform

/// What AppKit's layer drawing (Runtime/LayerTree.swift) asks of the bridge to
/// show a layer's shadow alone: an element whose own content is clipped away
/// by an empty clip still casts its shadow, which is outside its clip, and the
/// shadow is the shape of a canvas's drawing, or of an empty container's clip.
@MainActor
func shadowCasterScenario(_ h: Harness, _ runner: Runner) async {
    let stage = makeStage(h)
    let board = h.platform.makeContainer()
    board.frame = CGRect(x: 0, y: 0, width: 120, height: 80)
    board.background = .white
    stage.root.insertChild(board, at: nil)

    // A canvas drawing a 20-point square at its top left, clipped away
    // entirely, its unblurred red shadow 20 points down and right.
    let canvas = h.platform.makeCanvas()
    canvas.frame = CGRect(x: 10, y: 10, width: 40, height: 40)
    canvas.clip = PlatformPath()
    canvas.draw([.fill(.rect(CGRect(x: 0, y: 0, width: 20, height: 20)), .color(.black), usesEvenOddRule: false)],
                size: CGSize(width: 40, height: 40))
    canvas.shadow = PlatformShadow(color: red, radius: 0, offset: CGSize(width: 20, height: 20))
    board.insertChild(canvas, at: nil)

    // An empty container clipped to a 20-point square: its blue shadow
    // likewise.
    let container = h.platform.makeContainer()
    container.frame = CGRect(x: 60, y: 10, width: 50, height: 50)
    container.clip = .rect(CGRect(x: 0, y: 0, width: 20, height: 20))
    container.shadow = PlatformShadow(color: blue, radius: 0, offset: CGSize(width: 20, height: 20))
    board.insertChild(container, at: nil)

    h.check(canvas.clip == PlatformPath() && canvas.shadow?.color == red, "the canvas's clip and shadow read back")
    guard let bitmap = await h.render(board) else {
        if h.isHeadless { h.skip("pixels: the headless platform renders nothing") } else { h.check(false, "render gave pixels") }
        return
    }
    let checks: [(String, CGPoint, (Int, Int, Int))] = [
        ("the canvas's drawing is clipped away", CGPoint(x: 20, y: 20), (255, 255, 255)),
        ("the canvas's drawing casts its shadow", CGPoint(x: 40, y: 40), (255, 0, 0)),
        ("beside the shadow", CGPoint(x: 55, y: 40), (255, 255, 255)),
        ("the empty container shows nothing", CGPoint(x: 70, y: 20), (255, 255, 255)),
        ("the container's clip casts its shadow", CGPoint(x: 90, y: 40), (0, 0, 255)),
    ]
    for (what, point, (r, g, b)) in checks {
        let color = bitmap.color(at: point)
        h.check(color.isClose(to: r, g, b), "\(what) at \(point): \(color)")
    }
    stage.close()
}
