@testable import WSUAppKit
import Synchronization
import WSUPlatform
import XCTest

final class ScrollViewTests: XCTestCase {
    /// A 200 by 100 scroll view at (0, 0) of a shown window, drawing no
    /// background, with a 400 by 300 document view.
    @MainActor
    private func makeScrollView(flippedDocument: Bool) -> (NSWindow, NSScrollView, TestView) {
        let window = makeShownWindow()
        let scroll = NSScrollView(frame: rect(0, 0, 200, 100))
        scroll.drawsBackground = false
        let document = TestView(frame: rect(0, 0, 400, 300))
        document.flipped = flippedDocument
        scroll.documentView = document
        window.contentView?.addSubview(scroll)
        return (window, scroll, document)
    }

    @MainActor
    private func scrollElement(of scroll: NSScrollView) -> HeadlessScrollElement {
        scroll.contentView.headless.children.first { $0 is HeadlessScrollElement } as! HeadlessScrollElement
    }

    func testTheDocumentIsTheScrollElementsContent() {
        onMainActor {
            installHeadlessPlatform()
            let (_, scroll, document) = makeScrollView(flippedDocument: true)
            let element = scrollElement(of: scroll)
            XCTAssertEqual(element.frame, CGRect(x: 0, y: 0, width: 200, height: 100), "it fills the clip view")
            XCTAssertTrue(document.headless.parent === element)
            XCTAssertEqual(document.headless.frame, CGRect(x: 0, y: 0, width: 400, height: 300))
            XCTAssertEqual(element.offset, .zero)
            XCTAssertFalse(element.showsIndicators)
            scroll.hasVerticalScroller = true
            XCTAssertTrue(element.showsIndicators)

            // Scrolling by program moves the element, within the document.
            scroll.contentView.scroll(to: NSPoint(x: 50, y: 60))
            XCTAssertEqual(scroll.contentView.bounds.origin, NSPoint(x: 50, y: 60))
            XCTAssertEqual(element.offset, CGPoint(x: 50, y: 60))
            scroll.contentView.scroll(to: NSPoint(x: 1000, y: 1000))
            XCTAssertEqual(scroll.contentView.bounds.origin, NSPoint(x: 200, y: 200))
            XCTAssertEqual(scroll.documentVisibleRect, rect(200, 200, 200, 100))
            document.scroll(NSPoint(x: 10, y: 20))
            XCTAssertEqual(element.offset, CGPoint(x: 10, y: 20))

            // The document grows: so does the extent.
            document.setFrameSize(NSSize(width: 400, height: 500))
            XCTAssertEqual(document.headless.frame.size, CGSize(width: 400, height: 500))
        }
    }

    func testTheUserScrolls() {
        onMainActor {
            installHeadlessPlatform()
            let (window, scroll, _) = makeScrollView(flippedDocument: true)
            let posted = Mutex<[String]>([])
            let names: [(NSNotification.Name, String)] = [
                (NSScrollView.willStartLiveScrollNotification, "willStart"),
                (NSScrollView.didLiveScrollNotification, "live"),
                (NSScrollView.didEndLiveScrollNotification, "didEnd"),
                (NSView.boundsDidChangeNotification, "bounds"),
            ]
            let observers = names.map { name, label in
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { note in
                    MainActor.assumeIsolated {
                        if note.object as AnyObject === scroll || note.object as AnyObject === scroll.contentView {
                            posted.withLock { $0.append(label) }
                        }
                    }
                }
            }
            defer { observers.forEach(NotificationCenter.default.removeObserver) }

            // A wheel over the scroll view: the content moves up by 30.
            XCTAssertTrue(window.headless.userScroll(at: CGPoint(x: 50, y: 250), delta: CGSize(width: 0, height: -30)))
            XCTAssertEqual(scroll.contentView.bounds.origin, NSPoint(x: 0, y: 30))
            XCTAssertEqual(posted.withLock { $0 }, ["willStart", "bounds", "live", "didEnd"])
        }
    }

    func testAnUnflippedDocumentShowsItsBottomFirst() {
        onMainActor {
            installHeadlessPlatform()
            let (_, scroll, _) = makeScrollView(flippedDocument: false)
            let element = scrollElement(of: scroll)
            // The bounds start at the document's origin, its bottom-left
            // corner: 200 points below its top.
            XCTAssertEqual(element.offset, CGPoint(x: 0, y: 200))
            element.setOffset(CGPoint(x: 0, y: 0), animated: false)
            XCTAssertEqual(scroll.contentView.bounds.origin, NSPoint(x: 0, y: 200), "the top shows")
        }
    }

    func testATextViewScrollsItself() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            let scroll = NSScrollView(frame: rect(0, 0, 200, 100))
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            let text = NSTextView(frame: rect(0, 0, 400, 160))
            text.drawsBackground = false
            scroll.documentView = text
            XCTAssertEqual(text.frame, rect(0, 0, 200, 100), "the clip view's size")
            window.contentView?.addSubview(scroll)
            XCTAssertFalse(scroll.contentView.headless.children.contains { $0 is HeadlessScrollElement })
            let editor = text.headless.children.first { $0 is HeadlessField } as! HeadlessField
            XCTAssertEqual(editor.frame, CGRect(x: 0, y: 0, width: 200, height: 100))

            scroll.setFrameSize(NSSize(width: 300, height: 150))
            XCTAssertEqual(text.frame, rect(0, 0, 300, 150))
            XCTAssertEqual(editor.frame, CGRect(x: 0, y: 0, width: 300, height: 150))
            text.string = "long text"
            text.sizeToFit()
            XCTAssertEqual(text.frame, rect(0, 0, 300, 150), "the editor scrolls; the view keeps the clip view's size")

            // A border insets the content.
            scroll.borderType = .lineBorder
            XCTAssertEqual(scroll.contentView.frame, rect(1, 1, 298, 148))
            XCTAssertEqual(text.frame, rect(0, 0, 298, 148))
            // (A border is drawn in a system colour, which this test does not resolve.)
            scroll.borderType = .noBorder
        }
    }
}
