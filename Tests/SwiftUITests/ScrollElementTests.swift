import WSUPlatform
import XCTest

@testable import WSUSwiftUI

// Scroll views on the headless platform. The rows are text 40 wide and 20
// high (four characters at 10 points each), identified 0 to 9: the content
// is 40 by 200. Hosts are 100 by 100, so a vertical scroll view is 40 by 100
// at (30, 0) and can scroll 100 points.

private final class Captured {
    var proxy: ScrollViewProxy?
    var geometry: GeometryProxy?
}

@MainActor
private func rows(capturing captured: Captured? = nil) -> some View {
    VStack(spacing: 0) {
        ForEach(0..<10) { index in
            Text("row\(index)").id(index)
                .background {
                    if index == 3, let captured {
                        GeometryReader { proxy in
                            let _ = (captured.geometry = proxy)
                            Color.clear
                        }
                    }
                }
        }
    }
}

@MainActor
final class ScrollElementTests: XCTestCase {
    private func scroll(in shown: ElementsShown) throws -> HeadlessScrollElement {
        try XCTUnwrap(shown.first(HeadlessScrollElement.self), shown.root.describe())
    }

    func testAScrollViewIsAScrollElementHoldingTheContentsContainer() throws {
        let shown = elementsShow(ScrollView { rows() }, width: 100, height: 100)
        let scroll = try scroll(in: shown)
        XCTAssertEqual(shown.root.children.count, 1)
        XCTAssertTrue(shown.root.children.first === scroll)
        XCTAssertEqual(scroll.frame, elementRect(30, 0, 40, 100))
        XCTAssertTrue(scroll.scrollsVertically)
        XCTAssertFalse(scroll.scrollsHorizontally)
        XCTAssertTrue(scroll.showsIndicators)
        // One container, the content's size, at the scroll element's origin.
        XCTAssertEqual(scroll.children.count, 1)
        let container = try XCTUnwrap(scroll.children.first)
        XCTAssertEqual(container.kind, .container)
        XCTAssertEqual(container.frame, elementRect(0, 0, 40, 200))
        // The rows are placed relative to the content's origin.
        XCTAssertEqual(container.children.map(describeElement), (0..<10).map { "text(row\($0))" })
        XCTAssertEqual(container.children.map(\.frame), (0..<10).map { elementRect(0, CGFloat($0) * 20, 40, 20) })
        XCTAssertEqual(scroll.maximumOffset, CGPoint(x: 0, y: 100))
    }

    func testAxesAndIndicatorsReachTheElement() throws {
        let shown = elementsShow(ScrollView(.horizontal, showsIndicators: false) { Text("abcdefghijklmno") },
                                 width: 100, height: 100)
        let scroll = try scroll(in: shown)
        XCTAssertTrue(scroll.scrollsHorizontally)
        XCTAssertFalse(scroll.scrollsVertically)
        XCTAssertFalse(scroll.showsIndicators)
        // As wide as offered and as high as its content.
        XCTAssertEqual(scroll.frame, elementRect(0, 40, 100, 20))
        XCTAssertEqual(scroll.children.first?.frame, elementRect(0, 0, 150, 20))
        XCTAssertFalse(scroll.showsHorizontalIndicator || scroll.showsVerticalIndicator)
    }

    func testScrollIndicatorsAreHiddenPerAxis() throws {
        let both: Axis.Set = [.horizontal, .vertical]
        let vertical = elementsShow(ScrollView(both) { rows() }.scrollIndicators(.hidden, axes: .vertical),
                                    width: 100, height: 100)
        var scroll = try scroll(in: vertical)
        XCTAssertTrue(scroll.showsHorizontalIndicator)
        XCTAssertFalse(scroll.showsVerticalIndicator)

        let never = elementsShow(ScrollView(both) { rows() }.scrollIndicators(.never), width: 100, height: 100)
        scroll = try self.scroll(in: never)
        XCTAssertFalse(scroll.showsHorizontalIndicator || scroll.showsVerticalIndicator)

        // Visible does not override the view's own choice to hide them.
        let visible = elementsShow(ScrollView(showsIndicators: false) { rows() }.scrollIndicators(.visible),
                                   width: 100, height: 100)
        scroll = try self.scroll(in: visible)
        XCTAssertFalse(scroll.showsIndicators)

        // The environment reaches scroll views further in, and changes follow it.
        struct Toggling: View {
            @State var hides = false
            let capture: ControlCapture<Bool>
            var body: some View {
                capture.binding = $hides
                return VStack { ScrollView { rows() } }
                    .scrollIndicators(hides ? .hidden : .automatic, axes: .vertical)
            }
        }
        let capture = ControlCapture<Bool>()
        let toggling = elementsShow(Toggling(capture: capture), width: 100, height: 100)
        scroll = try self.scroll(in: toggling)
        XCTAssertTrue(scroll.showsVerticalIndicator)
        capture.binding?.wrappedValue = true
        toggling.host.update()
        XCTAssertFalse(scroll.showsVerticalIndicator)
        XCTAssertTrue(scroll.showsHorizontalIndicator)
    }

    func testTheUserScrollingMovesTheGeometryAndReplacesNothing() throws {
        let captured = Captured()
        let shown = elementsShow(ScrollView { rows(capturing: captured) }.coordinateSpace(name: "outer"),
                                 width: 100, height: 100, inWindow: true)
        let scroll = try scroll(in: shown)
        let container = try XCTUnwrap(scroll.children.first)
        let geometry = try XCTUnwrap(captured.geometry)
        XCTAssertEqual(geometry.frame(in: CoordinateSpace.global), elementRect(30, 60, 40, 20))
        XCTAssertEqual(geometry.frame(in: CoordinateSpace.named("outer")), elementRect(0, 60, 40, 20))
        let row = try XCTUnwrap(shown.text("row3"))
        XCTAssertEqual(row.frame, elementRect(0, 60, 40, 20))

        // Wheeling down by 50 moves the offset to 50.
        XCTAssertTrue(scroll.userScrolls(by: CGSize(width: 0, height: -50)))
        XCTAssertEqual(scroll.offset, CGPoint(x: 0, y: 50))
        shown.host.update()
        let node = try XCTUnwrap(shown.host.layoutNodes(of: (any _ScrollableNode).self).first)
        XCTAssertEqual(node.contentOffset, CGPoint(x: 0, y: 50))
        XCTAssertEqual(geometry.frame(in: CoordinateSpace.global), elementRect(30, 10, 40, 20))
        XCTAssertEqual(geometry.frame(in: CoordinateSpace.named("outer")), elementRect(0, 10, 40, 20))
        // The content's elements stay where they were; the scroll element
        // moves its view of them, and its offset is the user's.
        XCTAssertTrue(shown.text("row3") === row)
        XCTAssertEqual(row.frame, elementRect(0, 60, 40, 20))
        XCTAssertEqual(container.frame, elementRect(0, 0, 40, 200))
        XCTAssertEqual(scroll.offset, CGPoint(x: 0, y: 50))
        // What the user now sees at the top of the viewport is row 2's lower half.
        XCTAssertTrue(shown.window?.hitTest(CGPoint(x: 50, y: 5)) === scroll)
        XCTAssertEqual(row.convertToWindow(.zero), CGPoint(x: 30, y: 10))
    }

    func testTheAppScrollingSetsThePlatformsOffsetWithoutAnEcho() throws {
        let captured = Captured()
        let shown = elementsShow(ScrollViewReader { proxy in
            let _ = (captured.proxy = proxy)
            ScrollView { rows() }
        }, width: 100, height: 100, inWindow: true)
        let scroll = try scroll(in: shown)
        var reports: [CGPoint] = []
        let installed = scroll.offsetChanged
        scroll.offsetChanged = { offset in
            reports.append(offset)
            installed?(offset)
        }

        // Row 3 is 60 into the content: with the top anchor it goes to the top.
        captured.proxy?.scrollTo(3, anchor: .top)
        shown.host.update()
        XCTAssertEqual(scroll.offset, CGPoint(x: 0, y: 60))
        XCTAssertFalse(scroll.lastOffsetWasAnimated)
        XCTAssertEqual(reports, [CGPoint(x: 0, y: 60)], "the platform reports the move once")
        let node = try XCTUnwrap(shown.host.layoutNodes(of: (any _ScrollableNode).self).first)
        XCTAssertEqual(node.contentOffset, CGPoint(x: 0, y: 60))

        // The platform's report of the node's own move does not come back as
        // the user's: another pass moves nothing.
        shown.host.update()
        XCTAssertEqual(reports.count, 1)

        // The user scrolls back 20; the node follows and does not push it back.
        scroll.userScrolls(by: CGSize(width: 0, height: 20))
        shown.host.update()
        XCTAssertEqual(node.contentOffset, CGPoint(x: 0, y: 40))
        XCTAssertEqual(scroll.offset, CGPoint(x: 0, y: 40))
        XCTAssertEqual(reports, [CGPoint(x: 0, y: 60), CGPoint(x: 0, y: 40)])
    }

    private struct ScrolledOnAppear: View {
        var body: some View {
            ScrollViewReader { proxy in
                ScrollView { rows() }
                    .onAppear { proxy.scrollTo(5, anchor: .top) }
            }
        }
    }

    func testAnOffsetAskedForBeforeTheFirstCommitReachesThePlatform() throws {
        // As LAD's revision picker does: scroll as the view appears.
        let shown = elementsShow(ScrolledOnAppear(), width: 100, height: 100)
        let scroll = try scroll(in: shown)
        XCTAssertEqual(scroll.offset, CGPoint(x: 0, y: 100))
        XCTAssertEqual(shown.text("row5")?.frame, elementRect(0, 100, 40, 20))
    }

    func testAScrollViewInsideAnEffectIsPlacedInItsContainer() throws {
        let shown = elementsShow(ScrollView { rows() }.opacity(0.5), width: 100, height: 100)
        XCTAssertEqual(shown.summary.count, 1)
        let effect = try XCTUnwrap(shown.root.children.first)
        XCTAssertEqual(effect.frame, elementRect(30, 0, 40, 100))
        XCTAssertEqual(effect.children.first?.frame, elementRect(0, 0, 40, 100))
        XCTAssertTrue(effect.children.first is HeadlessScrollElement)
    }
}
