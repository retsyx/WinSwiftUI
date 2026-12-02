@testable import WSUAppKit
import Synchronization
import WSUPlatform
import XCTest

/// A clip view that records the document frame changes it is told of.
private final class RecordingClipView: NSClipView {
    var frameChanges: [NSView] = []

    override func viewFrameChanged(_ notification: Notification) {
        if let view = notification.object as? NSView { frameChanges.append(view) }
        super.viewFrameChanged(notification)
    }
}

/// The clip view keeps its bounds inside its document, as AppKit's does,
/// whenever its own frame or the document's frame changes.
final class ClipViewTests: XCTestCase {
    /// A 200 by 100 scroll view at (0, 0) whose flipped document is 200 by
    /// 1000, in a shown window when `shown`.
    @MainActor
    private func makeScrollView(shown: Bool = true, flipped: Bool = true) -> (NSScrollView, TestView) {
        let scroll = NSScrollView(frame: rect(0, 0, 200, 100))
        scroll.drawsBackground = false
        let document = TestView(frame: rect(0, 0, 200, 1000))
        document.flipped = flipped
        scroll.documentView = document
        if shown { makeShownWindow().contentView?.addSubview(scroll) }
        return (scroll, document)
    }

    /// Records the clip view's bounds-change notifications, by bounds origin.
    @MainActor
    private func observeBounds(of clip: NSClipView, into origins: @escaping (NSPoint) -> Void) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: nil) { _ in
            MainActor.assumeIsolated { origins(clip.bounds.origin) }
        }
    }

    @MainActor
    private func scrollElement(of scroll: NSScrollView) -> HeadlessScrollElement {
        scroll.contentView.headless.children.first { $0 is HeadlessScrollElement } as! HeadlessScrollElement
    }

    /// The design's probe P2, turned round: a viewport grown past the end of
    /// the document, then a document shrunk under it.
    func testTheBoundsStayInsideTheDocumentWhenTheViewportGrows() {
        onMainActor {
            installHeadlessPlatform()
            let (scroll, document) = makeScrollView()
            let clip = scroll.contentView
            clip.scroll(to: NSPoint(x: 0, y: 900))
            XCTAssertEqual(clip.bounds.origin.y, 900)
            var posted: [CGFloat] = []
            let observer = observeBounds(of: clip) { posted.append($0.y) }
            defer { NotificationCenter.default.removeObserver(observer) }

            scroll.frame = rect(0, 0, 200, 250)
            XCTAssertEqual(clip.bounds, rect(0, 750, 200, 250), "the end of the document is at the end of the viewport")
            XCTAssertEqual(scroll.documentVisibleRect, rect(0, 750, 200, 250))
            XCTAssertEqual(posted, [750], "the change is announced")
            XCTAssertEqual(scrollElement(of: scroll).offset, CGPoint(x: 0, y: 750), "and shown")

            document.setFrameSize(NSSize(width: 200, height: 500))
            XCTAssertEqual(clip.bounds.origin.y, 250)
            XCTAssertEqual(posted, [750, 250])
            XCTAssertEqual(scrollElement(of: scroll).offset, CGPoint(x: 0, y: 250))

            // A frame change that leaves the bounds where they may be posts
            // nothing.
            document.setFrameSize(NSSize(width: 200, height: 600))
            scroll.frame = rect(0, 0, 200, 200)
            XCTAssertEqual(clip.bounds.origin.y, 250)
            XCTAssertEqual(posted, [750, 250])
        }
    }

    func testADocumentSmallerThanTheViewportStartsAtItsTop() {
        onMainActor {
            installHeadlessPlatform()
            let (scroll, document) = makeScrollView()
            let clip = scroll.contentView
            clip.scroll(to: NSPoint(x: 0, y: 400))
            document.setFrameSize(NSSize(width: 150, height: 60))
            XCTAssertEqual(clip.bounds.origin, .zero)
            // The document rectangle is the document's frame, made as large
            // as the clip view along each axis where the document is smaller.
            XCTAssertEqual(clip.documentRect, rect(0, 0, 200, 100))
            document.setFrameSize(NSSize(width: 300, height: 60))
            XCTAssertEqual(clip.documentRect, rect(0, 0, 300, 100))
            document.setFrameSize(NSSize(width: 300, height: 700))
            XCTAssertEqual(clip.documentRect, rect(0, 0, 300, 700))
        }
    }

    func testAnUnflippedDocumentKeepsItsTopInViewWhenTheViewportGrows() {
        onMainActor {
            installHeadlessPlatform()
            let (scroll, document) = makeScrollView(flipped: false)
            document.setFrameSize(NSSize(width: 200, height: 300))
            let clip = scroll.contentView
            // The top of an unflipped document is its maximum y.
            clip.scroll(to: NSPoint(x: 0, y: 200))
            XCTAssertEqual(scrollElement(of: scroll).offset, .zero)
            scroll.frame = rect(0, 0, 200, 150)
            XCTAssertEqual(clip.bounds.origin.y, 150)
            XCTAssertEqual(scrollElement(of: scroll).offset, .zero, "still the top")
        }
    }

    func testOutsideAWindowToo() {
        onMainActor {
            let (scroll, document) = makeScrollView(shown: false)
            let clip = scroll.contentView
            clip.scroll(to: NSPoint(x: 0, y: 900))
            scroll.setFrameSize(NSSize(width: 200, height: 400))
            XCTAssertEqual(clip.bounds.origin.y, 600)
            // A document that posts no frame notifications is followed all the same.
            document.postsFrameChangedNotifications = false
            document.setFrameSize(NSSize(width: 200, height: 450))
            XCTAssertEqual(clip.bounds.origin.y, 50)
        }
    }

    func testTheClipViewIsToldOfTheDocumentsFrameChanges() {
        onMainActor {
            let scroll = NSScrollView(frame: rect(0, 0, 200, 100))
            let clip = RecordingClipView(frame: rect(0, 0, 200, 100))
            scroll.contentView = clip
            let document = TestView(frame: rect(0, 0, 200, 1000))
            scroll.documentView = document
            let other = NSView(frame: rect(0, 0, 10, 10))
            clip.addSubview(other)

            document.setFrameSize(NSSize(width: 200, height: 900))
            document.setFrameOrigin(NSPoint(x: 0, y: 10))
            other.setFrameSize(NSSize(width: 20, height: 20))
            XCTAssertEqual(clip.frameChanges.count, 2, "the document's changes, and no other subview's")
            XCTAssertTrue(clip.frameChanges.allSatisfy { $0 === document })
            document.frame = document.frame
            XCTAssertEqual(clip.frameChanges.count, 2, "a frame set to itself is no change")
        }
    }

    /// LAD's scroll anchor answers the clip view's notifications by scrolling
    /// back to the position it wants, from inside them. The two settle.
    func testAnObserverThatScrollsInsideTheNotificationsSettles() {
        onMainActor {
            installHeadlessPlatform()
            let (scroll, _) = makeScrollView()
            let clip = scroll.contentView
            clip.scroll(to: NSPoint(x: 0, y: 900))
            let requested = NSPoint(x: 0, y: 900)
            let calls = Mutex(0)
            let handler: @Sendable (Notification) -> Void = { _ in
                MainActor.assumeIsolated {
                    let count = calls.withLock { $0 += 1; return $0 }
                    guard count < 20 else { return }
                    let wanted = clip.constrainBoundsRect(NSRect(origin: requested, size: clip.bounds.size)).origin
                    if clip.bounds.origin != wanted {
                        clip.scroll(to: wanted)
                        scroll.reflectScrolledClipView(clip)
                    }
                }
            }
            let center = NotificationCenter.default
            let observers = [
                center.addObserver(forName: NSView.frameDidChangeNotification, object: clip, queue: .main, using: handler),
                center.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main, using: handler),
            ]
            defer { observers.forEach(center.removeObserver) }

            // The viewport grows for a moment, then comes back.
            scroll.setFrameSize(NSSize(width: 200, height: 300))
            XCTAssertEqual(clip.bounds.origin.y, 700)
            scroll.setFrameSize(NSSize(width: 200, height: 100))
            XCTAssertEqual(clip.bounds.origin.y, 900, "the requested position comes back")
            XCTAssertLessThan(calls.withLock { $0 }, 20)
        }
    }

    /// A wheel event an app sends through AppKit scrolls the scroll view;
    /// one from the platform, which scrolls the view itself, does not.
    func testAWheelEventSentThroughAppKitScrolls() {
        onMainActor {
            installHeadlessPlatform()
            let (scroll, _) = makeScrollView()
            let clip = scroll.contentView
            func wheel(_ dy: CGFloat, precise: Bool, fromPlatform: Bool = false) -> NSEvent {
                var record = NSEvent._Record()
                record.type = .scrollWheel
                record.scrollingDeltaY = dy
                record.deltaY = dy
                record.hasPreciseScrollingDeltas = precise
                record.isFromPlatform = fromPlatform
                return NSEvent(_record: record, window: scroll.window)
            }
            scroll.scrollWheel(with: wheel(-30, precise: true))
            XCTAssertEqual(clip.bounds.origin.y, 30, "a negative delta moves toward the document's end")
            scroll.scrollWheel(with: wheel(-2, precise: false))
            XCTAssertEqual(clip.bounds.origin.y, 30 + 2 * scroll.verticalLineScroll, "lines of verticalLineScroll")
            scroll.scrollWheel(with: wheel(1000, precise: true))
            XCTAssertEqual(clip.bounds.origin.y, 0, "kept inside the document")
            XCTAssertEqual(scrollElement(of: scroll).offset.y, 0, "and the platform shows it")
            scroll.scrollWheel(with: wheel(-30, precise: true, fromPlatform: true))
            XCTAssertEqual(clip.bounds.origin.y, 0, "the platform's own wheel is the platform's to scroll")
        }
    }
}
