import XCTest

@testable import WSUSwiftUI

// Text is 10 points per character and 20 per line (see LayoutViewsPlatform).

@MainActor
final class ViewThatFitsTests: XCTestCase {
    private func shownIndex(_ host: _ViewHost) -> Int? {
        host.layoutNodes(of: _ViewThatFitsNode<TupleView<(Text, Text)>>.self).first?.shownIndex
    }

    func testFirstCandidateThatFitsIsShown() {
        let view = ViewThatFits { Text("long text here"); Text("short") }
        // 140 does not fit in 100; 50 does, and is centred: (25, 40).
        let narrow = layoutViewsHost(view, width: 100, height: 100)
        XCTAssertEqual(shownIndex(narrow), 1)
        XCTAssertEqual(narrow.layoutFrame(ofText: "short"), layoutRect(25, 40, 50, 20))
        XCTAssertEqual(narrow.layoutFrame(ofText: "long text here"), .zero, "a candidate not shown is not placed")
        // In 200 the first fits.
        let wide = layoutViewsHost(view, width: 200, height: 100)
        XCTAssertEqual(shownIndex(wide), 0)
        XCTAssertEqual(wide.layoutFrame(ofText: "long text here"), layoutRect(30, 40, 140, 20))
    }

    func testOnlyTheGivenAxesConstrain() {
        let long = String(repeating: "a", count: 30)
        let view = ViewThatFits(in: .vertical) { Text(long); Text("x") }
        // Measured in the offered width of 100, the long text wraps to three
        // lines, 60 high: it fits in 100 but not in 50.
        let tall = layoutViewsHost(view, width: 100, height: 100)
        XCTAssertEqual(shownIndex(tall), 0)
        XCTAssertEqual(tall.layoutFrame(ofText: long), layoutRect(0, 20, 100, 60))
        let short = layoutViewsHost(view, width: 100, height: 50)
        XCTAssertEqual(shownIndex(short), 1)
    }

    func testTheLastIsShownWhenNoneFits() {
        let host = layoutViewsHost(ViewThatFits { Text("abcdef"); Text("abcde") }, width: 30, height: 100)
        XCTAssertEqual(shownIndex(host), 1)
        // The last candidate takes what it is offered: five characters wrap to two lines of three.
        XCTAssertEqual(host.layoutFrame(ofText: "abcde"), layoutRect(0, 30, 30, 40))
    }

    /// A panel whose text scrolls where it has no room, in a column with a
    /// list above it: the list takes all the panel leaves.
    func testAListTakesWhatAPanelWithAScrollingTextLeaves() {
        struct Panel: View {
            let text: String
            var body: some View {
                VStack(alignment: .leading, spacing: 8) {
                    HStack { Text("Title"); Spacer(); Color.red.frame(width: 20, height: 20) }
                    ViewThatFits(in: .vertical) {
                        words.fixedSize(horizontal: false, vertical: true)
                        ScrollView { words }
                    }.frame(maxHeight: 96)
                }.padding(13)
            }
            private var words: some View { Text(text).frame(maxWidth: .infinity, alignment: .leading) }
        }
        func column(_ list: some View) -> _ViewHost {
            layoutViewsHost(VStack(spacing: 0) {
                Text("top")
                list
                Panel(text: "some words")
                Color.blue.frame(height: 100)
            }, width: 300, height: 600)
        }
        // 20 above, 100 below, and the panel's 26 + 20 + 8 + 96.
        let scrolling = column(ScrollView { Text("list").frame(maxWidth: .infinity) })
        XCTAssertEqual(scrolling.layoutFrames(named: "ScrollView").first, layoutRect(0, 20, 300, 330))
        XCTAssertEqual(scrolling.layoutFrames(named: "Color").last, layoutRect(0, 500, 300, 100))
        // A split view takes what it is offered as well.
        let split = column(HSplitView { Text("list"); Text("more") })
        XCTAssertEqual(split.layoutNodes(of: _SplitViewNode.self).first?.frame, layoutRect(0, 20, 300, 330))
    }
}

@MainActor
final class SplitViewTests: XCTestCase {
    func testPanesShareTheSpaceWithADividerBetween() {
        let host = layoutViewsHost(HSplitView { Color.red; Color.blue }, width: 401, height: 100)
        // Each colour's ideal width is 10; the 380 left of 400 is shared equally.
        XCTAssertEqual(host.layoutFrames(named: "Color"), [layoutRect(0, 0, 200, 100), layoutRect(201, 0, 200, 100)])
        let split = host.layoutNodes(of: _SplitViewNode.self).first!
        XCTAssertEqual(split.dividerPositions, [200])
    }

    func testPanesStartAtTheirIdealAndKeepTheirLimits() {
        let host = layoutViewsHost(HSplitView {
            Color.red.frame(minWidth: 100, idealWidth: 250)
            Color.blue.frame(minWidth: 50, idealWidth: 100)
        }, width: 351, height: 100)
        // The ideal widths, 250 and 100, fill the 350 beside the divider.
        XCTAssertEqual(host.layoutFrames(named: "Color"), [layoutRect(0, 0, 250, 100), layoutRect(251, 0, 100, 100)])
        let split = host.layoutNodes(of: _SplitViewNode.self).first!

        split.moveDivider(0, to: 300)
        host.update()
        XCTAssertEqual(split.paneLengths, [300, 50])
        XCTAssertEqual(host.layoutFrames(named: "Color"), [layoutRect(0, 0, 300, 100), layoutRect(301, 0, 50, 100)])

        // The second pane cannot go below 50.
        split.moveDivider(0, to: 320)
        host.update()
        XCTAssertEqual(split.paneLengths, [300, 50])

        // A wider split view shares its extra 100 between the panes.
        host.size = CGSize(width: 451, height: 100)
        host.update()
        XCTAssertEqual(split.paneLengths, [350, 100])
        XCTAssertEqual(split.dividerPositions, [350])
    }

    func testVerticalSplitView() {
        let host = layoutViewsHost(VSplitView { Text("top"); Color.blue.frame(minHeight: 60) }, width: 100, height: 101)
        // Ideal heights 20 and 60. A text is never taller than 20, so the
        // other 20 of the 100 beside the divider all go to the colour.
        XCTAssertEqual(host.layoutFrame(ofText: "top"), layoutRect(35, 0, 30, 20))
        XCTAssertEqual(host.layoutFrames(named: "Color"), [layoutRect(0, 21, 100, 80)])
    }
}
