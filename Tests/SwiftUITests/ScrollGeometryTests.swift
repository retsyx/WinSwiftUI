import XCTest

@testable import WSUSwiftUI

// Text is 10 points per character and 20 high (see LayoutViewsPlatform).

/// Keeps what a reader's content was given, for the test to use afterwards.
private final class Captured {
    var scrollProxy: ScrollViewProxy?
    var geometry: GeometryProxy?
    var evaluations = 0
}

/// Ten rows of text, 40 wide and 20 high each, identified 0 to 9.
private func rows() -> some View {
    VStack(spacing: 0) { ForEach(0..<10) { index in Text("row\(index)").id(index) } }
}

@MainActor
final class ScrollViewTests: XCTestCase {
    func testVerticalScrollViewTakesTheHeightAndHugsTheWidth() {
        let host = layoutViewsHost(ScrollView { Text("a"); Text("b") })
        // The content is a VStack, 10 by 48. The scroll view is 10 by 300,
        // at (195, 0); the content starts at its top.
        let node = host.layoutNodes(of: _ScrollViewNode<TupleView<(Text, Text)>>.self).first!
        XCTAssertEqual(node.frame, layoutRect(195, 0, 10, 300))
        XCTAssertEqual(node.contentSize, CGSize(width: 10, height: 48))
        XCTAssertEqual(host.layoutFrame(ofText: "a"), layoutRect(195, 0, 10, 20))
        XCTAssertEqual(host.layoutFrame(ofText: "b"), layoutRect(195, 28, 10, 20))
    }

    func testHorizontalScrollViewTakesOnlyItsContentsHeight() {
        let host = layoutViewsHost(VStack(spacing: 0) {
            ScrollView(.horizontal) { Text("abc") }
            Color.red
        }, width: 100, height: 100)
        // The scroll view is 100 wide and as high as its content, 20; the
        // colour takes the remaining 80.
        XCTAssertEqual(host.layoutFrames(named: "ScrollView"), [layoutRect(0, 0, 100, 20)])
        XCTAssertEqual(host.layoutFrame(ofText: "abc"), layoutRect(0, 0, 30, 20))
        XCTAssertEqual(host.layoutFrames(named: "Color"), [layoutRect(0, 20, 100, 80)])
    }

    func testContentOffsetMovesTheContentAndIsClamped() {
        let host = layoutViewsHost(ScrollView { rows() }, width: 100, height: 100)
        let scrollView = host.layoutNodes(of: (any _ScrollableNode).self).first!
        // The content is 40 by 200; the scroll view 40 by 100, at (30, 0).
        XCTAssertEqual(host.layoutFrame(ofText: "row0"), layoutRect(30, 0, 40, 20))
        XCTAssertEqual(scrollView.contentOffset, .zero)

        scrollView.scroll(to: CGPoint(x: 20, y: 50))
        host.update()
        // Only the vertical axis scrolls.
        XCTAssertEqual(scrollView.contentOffset, CGPoint(x: 0, y: 50))
        XCTAssertEqual(host.layoutFrame(ofText: "row0"), layoutRect(30, -50, 40, 20))
        XCTAssertEqual(host.layoutFrame(ofText: "row5"), layoutRect(30, 50, 40, 20))

        scrollView.scroll(to: CGPoint(x: 0, y: 500))
        host.update()
        // At most 200 - 100.
        XCTAssertEqual(scrollView.contentOffset, CGPoint(x: 0, y: 100))
        XCTAssertEqual(host.layoutFrame(ofText: "row9"), layoutRect(30, 80, 40, 20))

        // A taller viewport shows more of the content, and the offset is clamped again.
        host.size = CGSize(width: 100, height: 180)
        host.update()
        XCTAssertEqual(scrollView.contentOffset, CGPoint(x: 0, y: 20))
    }

    func testScrollViewReaderScrollsToAnIdentifiedView() {
        let captured = Captured()
        let host = layoutViewsHost(ScrollViewReader { proxy in
            let _ = (captured.scrollProxy = proxy)
            ScrollView { rows() }
        }, width: 100, height: 100)
        let scrollView = host.layoutNodes(of: (any _ScrollableNode).self).first!

        // Row 3 is 60 into the content: with the top anchor it goes to the top.
        captured.scrollProxy?.scrollTo(3, anchor: .top)
        host.update()
        XCTAssertEqual(scrollView.contentOffset.y, 60)
        XCTAssertEqual(host.layoutFrame(ofText: "row3"), layoutRect(30, 0, 40, 20))

        // With no anchor, a view above the viewport is brought to its top...
        captured.scrollProxy?.scrollTo(0)
        host.update()
        XCTAssertEqual(scrollView.contentOffset.y, 0)
        // ...and a view below it to its bottom: row 6 ends 140 into the content.
        captured.scrollProxy?.scrollTo(6)
        host.update()
        XCTAssertEqual(scrollView.contentOffset.y, 40)
        XCTAssertEqual(host.layoutFrame(ofText: "row6"), layoutRect(30, 80, 40, 20))
        // A view already in view does not move it.
        captured.scrollProxy?.scrollTo(4)
        host.update()
        XCTAssertEqual(scrollView.contentOffset.y, 40)

        // Centring row 5 (centre 110 into the content) on the viewport's centre (50).
        captured.scrollProxy?.scrollTo(5, anchor: .center)
        host.update()
        XCTAssertEqual(scrollView.contentOffset.y, 60)
        // An identifier that is not there changes nothing.
        captured.scrollProxy?.scrollTo("missing", anchor: .top)
        host.update()
        XCTAssertEqual(scrollView.contentOffset.y, 60)
    }

    /// Two candidates of a `ViewThatFits` have rows of the same identifiers:
    /// the one that is shown scrolls.
    func testScrollingFindsTheViewThatIsShown() {
        let captured = Captured()
        let host = layoutViewsHost(ScrollViewReader { proxy in
            let _ = (captured.scrollProxy = proxy)
            ViewThatFits(in: .horizontal) {
                ScrollView { rows() }.frame(width: 300)
                ScrollView { rows() }.frame(width: 80)
            }
        }, width: 100, height: 100)
        let scrollViews = host.layoutNodes(of: (any _ScrollableNode).self)
        XCTAssertEqual(scrollViews.map { $0.isLeftOut }, [true, false])
        captured.scrollProxy?.scrollTo(3, anchor: .top)
        host.update()
        XCTAssertEqual(scrollViews.map { $0.contentOffset.y }, [0, 60])
        host.size = CGSize(width: 320, height: 100)
        host.update()
        captured.scrollProxy?.scrollTo(2, anchor: .top)
        host.update()
        XCTAssertEqual(scrollViews.map { $0.contentOffset.y }, [40, 60])
    }

    func testLazyStackOfIdentifiedRowsScrolledToTheCentre() {
        // As LAD's revision picker builds it.
        let captured = Captured()
        let host = layoutViewsHost(ScrollViewReader { proxy in
            let _ = (captured.scrollProxy = proxy)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(0..<10) { index in Text("row\(index)").id("r\(index)") }
                }
            }
        }, width: 100, height: 100)
        // The lazy stack fills the 100 width: rows 20 high, 22 apart, 218 in all.
        XCTAssertEqual(host.layoutFrame(ofText: "row0"), layoutRect(0, 0, 40, 20))
        // Row 7 is 154 into the content; its centre (164) goes to the viewport's (50).
        captured.scrollProxy?.scrollTo("r7", anchor: .center)
        host.update()
        XCTAssertEqual(host.layoutFrame(ofText: "row7"), layoutRect(0, 40, 40, 20))
    }

    func testViewThatFitsFallsBackToAScrollView() {
        // As LAD's error banner builds it: the text if it fits, else the text in a scroll view.
        let long = String(repeating: "e", count: 30)
        let view = ViewThatFits(in: .vertical) {
            Text(long)
            ScrollView { Text(long) }
        }
        // 30 characters in 100 wrap to three lines, 60 high.
        let roomy = layoutViewsHost(view, width: 100, height: 100)
        XCTAssertEqual(roomy.layoutFrames(named: "Text(\(long))"), [layoutRect(0, 20, 100, 60), .zero])
        let cramped = layoutViewsHost(view, width: 100, height: 40)
        XCTAssertEqual(cramped.layoutFrames(named: "ScrollView"), [layoutRect(0, 0, 100, 40)])
        XCTAssertEqual(cramped.layoutFrames(named: "Text(\(long))"), [.zero, layoutRect(0, 0, 100, 60)])
    }

    func testScrollRequestDoesNotRemakeTheReadersContent() {
        let captured = Captured()
        let host = layoutViewsHost(ScrollViewReader { proxy in
            let _ = (captured.scrollProxy = proxy)
            let _ = (captured.evaluations += 1)
            ScrollView { rows() }
        }, width: 100, height: 100)
        XCTAssertEqual(captured.evaluations, 1)
        captured.scrollProxy?.scrollTo(9, anchor: .bottom)
        host.update()
        XCTAssertEqual(captured.evaluations, 1)
    }
}

@MainActor
final class GeometryReaderTests: XCTestCase {
    func testReaderTakesTheOfferAndGivesItsContentTheSize() {
        let captured = Captured()
        let host = layoutViewsHost(GeometryReader { proxy in
            let _ = (captured.evaluations += 1)
            Text("\(Int(proxy.size.width))x\(Int(proxy.size.height))")
        })
        // The reader fills the host; its content is made once, for that size,
        // and placed at its top-leading corner.
        XCTAssertEqual(host.layoutTexts, ["400x300"])
        XCTAssertEqual(host.layoutFrame(ofText: "400x300"), layoutRect(0, 0, 70, 20))
        XCTAssertEqual(captured.evaluations, 1)

        // A pass that changes nothing makes nothing again.
        host.update()
        XCTAssertEqual(captured.evaluations, 1)

        // A new size makes the content once more, in the same pass.
        host.size = CGSize(width: 200, height: 100)
        host.update()
        XCTAssertEqual(host.layoutTexts, ["200x100"])
        XCTAssertEqual(captured.evaluations, 2)
    }

    func testFramesInGlobalLocalAndNamedSpaces() {
        let captured = Captured()
        let host = layoutViewsHost(VStack(spacing: 0) {
            Text("top")
            GeometryReader { proxy in
                let _ = (captured.geometry = proxy)
                Color.clear
            }
            .frame(width: 50, height: 40)
        }.coordinateSpace(name: "stack"))
        // The stack is 50 by 60, at (175, 120); the reader is under the text.
        let proxy = captured.geometry!
        XCTAssertEqual(proxy.size, CGSize(width: 50, height: 40))
        XCTAssertEqual(proxy.frame(in: CoordinateSpace.local), layoutRect(0, 0, 50, 40))
        XCTAssertEqual(proxy.frame(in: CoordinateSpace.global), layoutRect(175, 140, 50, 40))
        XCTAssertEqual(proxy.frame(in: CoordinateSpace.named("stack")), layoutRect(0, 20, 50, 40))
        XCTAssertEqual(proxy.frame(in: NamedCoordinateSpace.named("stack")), layoutRect(0, 20, 50, 40))
        XCTAssertEqual(proxy.frame(in: CoordinateSpace.named("elsewhere")), layoutRect(175, 140, 50, 40),
                       "a name with no space falls back to the global space")
        XCTAssertEqual(host.layoutFrames(named: "Color"), [layoutRect(175, 140, 50, 40)])
    }

    func testReaderInABackgroundTakesTheContentsSize() {
        let captured = Captured()
        _ = layoutViewsHost(Text("abc").background(GeometryReader { proxy in
            let _ = (captured.geometry = proxy)
            Color.clear
        }))
        XCTAssertEqual(captured.geometry?.size, CGSize(width: 30, height: 20))
        XCTAssertEqual(captured.geometry?.frame(in: CoordinateSpace.global), layoutRect(185, 140, 30, 20))
    }
}
