@testable import WSUAppKit
import Synchronization
import WSUPlatform
import XCTest

/// A split view whose dividers draw in a plain colour, so that drawing them
/// needs no system colour.
private class PlainSplitView: NSSplitView {
    override var dividerColor: NSColor { NSColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1) }
}

/// Records what a split view tells its delegate, and constrains drags as
/// LAD's sidebar does.
private final class SplitRecorder: NSObject, NSSplitViewDelegate {
    var log: [String] = []
    var minimum: CGFloat?
    var maximum: CGFloat?
    var collapsible: Set<ObjectIdentifier> = []
    var resizesItself = false

    func splitViewWillResizeSubviews(_ notification: Notification) {
        log.append("will\(Self.divider(notification))")
    }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        log.append("did\(Self.divider(notification))")
    }

    func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) {
        log.append("resize(\(Int(oldSize.width))x\(Int(oldSize.height)))")
        if !resizesItself { splitView.adjustSubviews() }
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        log.append("min(\(proposedMinimumPosition))")
        return minimum.map { max($0, proposedMinimumPosition) } ?? proposedMinimumPosition
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        log.append("max(\(proposedMaximumPosition))")
        return maximum.map { min($0, proposedMaximumPosition) } ?? proposedMaximumPosition
    }

    func splitView(_ splitView: NSSplitView, canCollapseSubview subview: NSView) -> Bool {
        collapsible.contains(ObjectIdentifier(subview))
    }

    private static func divider(_ notification: Notification) -> String {
        (notification.userInfo?["NSSplitViewDividerIndex"] as? Int).map { "(\($0))" } ?? ""
    }
}

final class SplitViewTests: XCTestCase {
    /// A thin horizontal split view, 400 by 300, filling a shown window's
    /// content view, with two empty panes.
    @MainActor
    private func makeSplit(in window: NSWindow? = nil) -> (PlainSplitView, NSView, NSView) {
        let split = PlainSplitView(frame: rect(0, 0, 400, 300))
        split.dividerStyle = .thin
        let a = NSView(), b = NSView()
        split.addArrangedSubview(a)
        split.addArrangedSubview(b)
        split.adjustSubviews()
        window?.contentView?.addSubview(split)
        return (split, a, b)
    }

    func testAdjustSubviewsFillsTheSplitViewInProportion() {
        onMainActor {
            installHeadlessPlatform()
            let (split, a, b) = makeSplit()
            XCTAssertTrue(split.isFlipped)
            XCTAssertEqual(split.dividerThickness, 1)
            XCTAssertTrue(split.arrangedSubviews.elementsEqual([a, b], by: ===))

            // Empty panes share the room evenly: (300 - 1) / 2 each.
            XCTAssertEqual(a.frame, rect(0, 0, 400, 149.5))
            XCTAssertEqual(b.frame, rect(0, 150.5, 400, 149.5))

            // Panes that have sizes keep their proportions: 100 and 199 of 299
            // become 100/299 and 199/299 of 599.
            split.setPosition(100, ofDividerAt: 0)
            split.setFrameSize(NSSize(width: 200, height: 600))
            XCTAssertEqual(a.frame.height, 100 * 599 / 299, accuracy: 1e-9)
            XCTAssertEqual(b.frame.maxY, 600, accuracy: 1e-9)
            XCTAssertEqual(b.frame.minY - a.frame.maxY, 1, accuracy: 1e-9)
            XCTAssertEqual(a.frame.width, 200, "the panes fill the split view across its axis")

            // Side by side, with thick dividers.
            split.isVertical = true
            split.dividerStyle = .thick
            XCTAssertEqual(split.dividerThickness, 9)
            split.setFrameSize(NSSize(width: 409, height: 100))
            a.frame = rect(0, 0, 100, 100)
            b.frame = rect(109, 0, 300, 100)
            split.adjustSubviews()
            XCTAssertEqual(a.frame, rect(0, 0, 100, 100))
            XCTAssertEqual(b.frame, rect(109, 0, 300, 100))
            split.setFrameSize(NSSize(width: 809, height: 50))
            XCTAssertEqual(a.frame, rect(0, 0, 200, 50))
            XCTAssertEqual(b.frame, rect(209, 0, 600, 50))
        }
    }

    func testHoldingPrioritiesDecideWhichPaneTakesTheChange() {
        onMainActor {
            installHeadlessPlatform()
            let (split, a, b) = makeSplit()
            split.setPosition(100, ofDividerAt: 0)
            XCTAssertEqual(a.frame.height, 100)

            // The sidebar holds; the other pane takes the growth and the loss.
            split.setHoldingPriority(.defaultHigh, forSubviewAt: 0)
            split.setFrameSize(NSSize(width: 400, height: 500))
            XCTAssertEqual(a.frame, rect(0, 0, 400, 100))
            XCTAssertEqual(b.frame, rect(0, 101, 400, 399))
            // Shrunk past what the other pane has, the holding pane gives the rest.
            split.setFrameSize(NSSize(width: 400, height: 51))
            XCTAssertEqual(b.frame.height, 0)
            XCTAssertEqual(a.frame, rect(0, 0, 400, 50))
            XCTAssertEqual(b.frame.minY, 51)
        }
    }

    func testDelegateAndNotificationsOfAResize() {
        onMainActor {
            installHeadlessPlatform()
            let (split, a, b) = makeSplit()
            a.frame = .zero
            b.frame = .zero
            let recorder = SplitRecorder()
            split.delegate = recorder
            let posted = Mutex<[String]>([])
            let observers = [NSSplitView.willResizeSubviewsNotification, NSSplitView.didResizeSubviewsNotification].map { name in
                NotificationCenter.default.addObserver(forName: name, object: split, queue: nil) { note in
                    posted.withLock { $0.append(note.name == NSSplitView.willResizeSubviewsNotification ? "will" : "did") }
                }
            }
            defer { observers.forEach(NotificationCenter.default.removeObserver) }

            // A resize asks the delegate, which adjusts: announced once.
            split.setFrameSize(NSSize(width: 400, height: 299))
            XCTAssertEqual(recorder.log, ["will", "resize(400x300)", "did"])
            XCTAssertEqual(posted.withLock { $0 }, ["will", "did"])
            XCTAssertEqual(a.frame, rect(0, 0, 400, 149))
            XCTAssertEqual(b.frame, rect(0, 150, 400, 149))

            // A programmatic divider move says which divider, and asks no
            // constraints of the delegate.
            recorder.log = []
            split.setPosition(-20, ofDividerAt: 0)
            XCTAssertEqual(recorder.log, ["will(0)", "did(0)"])
            XCTAssertEqual(a.frame.height, 0, "kept to the smallest possible position")
            XCTAssertEqual(split.minPossiblePositionOfDivider(at: 0), 0)
            XCTAssertEqual(split.maxPossiblePositionOfDivider(at: 0), 298)

            // A delegate that places the panes itself is left to do so.
            recorder.log = []
            recorder.resizesItself = true
            split.setFrameSize(NSSize(width: 400, height: 400))
            XCTAssertEqual(recorder.log, ["will", "resize(400x299)", "did"])
            XCTAssertEqual(a.frame, rect(0, 0, 400, 0))
        }
    }

    func testTheUserDragsADivider() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            let (split, a, b) = makeSplit(in: window)
            let recorder = SplitRecorder()
            recorder.minimum = 50
            recorder.maximum = 200
            split.delegate = recorder
            split.setPosition(100, ofDividerAt: 0)
            recorder.log = []
            let headless = window.headless

            // The split view fills the content area, so content coordinates
            // are the flipped split view's. The divider is at y = 100; a
            // press half a point into it takes hold there.
            headless.userDrags(from: CGPoint(x: 200, y: 100.5), through: [CGPoint(x: 210, y: 150.5)])
            XCTAssertEqual(a.frame, rect(0, 0, 400, 150))
            XCTAssertEqual(b.frame, rect(0, 151, 400, 149))
            XCTAssertEqual(recorder.log, ["min(0.0)", "max(299.0)", "will(0)", "did(0)"])

            // The thin divider can be taken two points off its edge, over a
            // pane, and the delegate's limits hold.
            recorder.log = []
            headless.userDrags(from: CGPoint(x: 20, y: 152.5), through: [CGPoint(x: 20, y: 290)])
            XCTAssertEqual(a.frame.height, 200)
            headless.userDrags(from: CGPoint(x: 20, y: 199), through: [CGPoint(x: 20, y: 0)])
            XCTAssertEqual(a.frame.height, 50)

            // Past half the way to the edge, a pane the delegate lets
            // collapse collapses; dragged back, it opens.
            recorder.collapsible = [ObjectIdentifier(a)]
            headless.userDrags(from: CGPoint(x: 20, y: 50), through: [CGPoint(x: 20, y: 10)])
            XCTAssertTrue(split.isSubviewCollapsed(a))
            XCTAssertEqual(a.frame.height, 0)
            XCTAssertEqual(b.frame, rect(0, 1, 400, 299))
            headless.userDrags(from: CGPoint(x: 20, y: 0.5), through: [CGPoint(x: 20, y: 80.5)])
            XCTAssertFalse(split.isSubviewCollapsed(a))
            XCTAssertEqual(a.frame.height, 80)

            // A press on a pane is not a drag.
            let before = a.frame
            headless.userDrags(from: CGPoint(x: 20, y: 30), through: [CGPoint(x: 20, y: 60)])
            XCTAssertEqual(a.frame, before)
        }
    }

    func testDividersHitTestCursorAndDrawing() {
        onMainActor {
            let platform = installHeadlessPlatform()
            let window = makeShownWindow()
            let (split, a, _) = makeSplit(in: window)
            split.setPosition(100, ofDividerAt: 0)

            // Over a pane but within two points of the divider: the split view.
            XCTAssertTrue(split.hitTest(NSPoint(x: 10, y: 300 - 98.5)) === split, "the content view is not flipped")
            XCTAssertTrue(split.hitTest(NSPoint(x: 10, y: 300 - 50)) === a)

            // A resize cursor over the divider.
            window.headless.userPointerMove(to: CGPoint(x: 200, y: 100.5))
            XCTAssertEqual(window.headless.rootElement.cursor, .resizeUpDown)
            window.headless.userPointerMove(to: CGPoint(x: 200, y: 40))
            XCTAssertEqual(window.headless.rootElement.cursor, .arrow)

            // The divider is drawn where it is.
            platform.runPostedWork()
            guard let canvas = split.headlessCanvas else { return XCTFail("the divider was not drawn") }
            XCTAssertEqual(canvas.commands.count, 1)
            guard case .fill(let path, let paint, _)? = canvas.commands.first else { return XCTFail("\(canvas.commands)") }
            XCTAssertEqual(path, NSBezierPath(rect: rect(0, 100, 400, 1))._platformPath)
            XCTAssertEqual(paint, .color(PlatformColor(red: 0.5, green: 0.5, blue: 0.5)))
        }
    }

    func testPanesThatDoNotTileAreAdjustedWhenLaidOut() {
        onMainActor {
            let platform = installHeadlessPlatform()
            let window = makeShownWindow()
            let (split, a, b) = makeSplit(in: window)
            platform.runPostedWork()
            XCTAssertEqual(a.frame, rect(0, 0, 400, 149.5))
            XCTAssertEqual(b.frame, rect(0, 150.5, 400, 149.5))

            // A third pane, added later, gets room at the next layout.
            let c = NSView()
            split.addArrangedSubview(c)
            platform.runPostedWork()
            XCTAssertEqual(c.frame.maxY, 300, accuracy: 1e-9)
            XCTAssertEqual(split.arrangedSubviews.count, 3)

            // Removing an arranged subview removes the pane.
            split.removeArrangedSubview(c)
            XCTAssertNil(c.superview)
            platform.runPostedWork()
            XCTAssertEqual(b.frame.maxY, 300, accuracy: 1e-9)
        }
    }
}
