import XCTest

@testable import WSUSwiftUI

// Text is 10 points per character and 20 high (see LayoutViewsPlatform).

@MainActor
final class LazyLayoutTests: XCTestCase {
    func testLazyVStackStacksLikeAVStackAndFillsTheWidth() {
        let host = layoutViewsHost(LazyVStack(alignment: .leading, spacing: 5) { Text("a"); Text("bbb") })
        // 400 by 45, at (0, 127.5); the children at its leading edge.
        XCTAssertEqual(host.layoutFrame(ofText: "a"), layoutRect(0, 127.5, 10, 20))
        XCTAssertEqual(host.layoutFrame(ofText: "bbb"), layoutRect(0, 152.5, 30, 20))
        let filled = layoutViewsHost(LazyVStack(alignment: .leading) { Text("a") }.background { Color.red })
        XCTAssertEqual(filled.layoutFrames(named: "Color"), [layoutRect(0, 140, 400, 20)],
                       "a lazy stack takes the whole width, where a VStack would be 10 wide")
    }

    func testLazyVStackCentresItsChildrenInTheWidth() {
        let host = layoutViewsHost(LazyVStack { Text("a"); Text("bbb") })
        // 400 by 48 (default spacing 8), at (0, 126). Each child is centred in 400.
        XCTAssertEqual(host.layoutFrame(ofText: "a"), layoutRect(195, 126, 10, 20))
        XCTAssertEqual(host.layoutFrame(ofText: "bbb"), layoutRect(185, 154, 30, 20))
    }

    func testLazyHStack() {
        let host = layoutViewsHost(LazyHStack(alignment: .top, spacing: 0) { Text("a"); Text("bb") }, width: 100, height: 50)
        // 30 by 50 (the whole height), at (35, 0); children at its top.
        XCTAssertEqual(host.layoutFrame(ofText: "a"), layoutRect(35, 0, 10, 20))
        XCTAssertEqual(host.layoutFrame(ofText: "bb"), layoutRect(45, 0, 20, 20))
    }

    func testLazyVGridWithFixedAndFlexibleColumns() {
        let host = layoutViewsHost(LazyVGrid(columns: [GridItem(.fixed(50)), GridItem(.flexible())], spacing: 10) {
            ForEach(0..<3) { Text("c\($0)") }
        })
        // Columns: 50, then 8 of spacing, then the flexible column takes the
        // remaining 342. Two lines of 20 with 10 between: the grid is 400 by
        // 50, at (0, 125). Cells are centred in their columns.
        XCTAssertEqual(host.layoutFrame(ofText: "c0"), layoutRect(15, 125, 20, 20))
        XCTAssertEqual(host.layoutFrame(ofText: "c1"), layoutRect(219, 125, 20, 20))
        XCTAssertEqual(host.layoutFrame(ofText: "c2"), layoutRect(15, 155, 20, 20))
    }

    func testLazyVGridAlignsItsColumnsInTheWidth() {
        // As LAD's colour picker builds it: fixed columns, leading.
        let host = layoutViewsHost(LazyVGrid(columns: Array(repeating: GridItem(.fixed(36), spacing: 10), count: 3),
                                             alignment: .leading, spacing: 10) {
            ForEach(0..<4) { Text("\($0)") }
        })
        // Columns at 0, 46 and 92; lines of 20 with 10 between: 400 by 50 at (0, 125).
        XCTAssertEqual(host.layoutFrame(ofText: "0"), layoutRect(13, 125, 10, 20))
        XCTAssertEqual(host.layoutFrame(ofText: "1"), layoutRect(59, 125, 10, 20))
        XCTAssertEqual(host.layoutFrame(ofText: "2"), layoutRect(105, 125, 10, 20))
        XCTAssertEqual(host.layoutFrame(ofText: "3"), layoutRect(13, 155, 10, 20))
    }

    func testLazyVGridAdaptiveColumns() {
        let host = layoutViewsHost(LazyVGrid(columns: [GridItem(.adaptive(minimum: 50), spacing: 0)], spacing: 0) {
            ForEach(0..<5) { Text("\($0)") }
        }, width: 150, height: 100)
        // Three columns of 50 fit in 150. Two lines: 150 by 40, at (0, 30).
        XCTAssertEqual(host.layoutFrame(ofText: "0"), layoutRect(20, 30, 10, 20))
        XCTAssertEqual(host.layoutFrame(ofText: "1"), layoutRect(70, 30, 10, 20))
        XCTAssertEqual(host.layoutFrame(ofText: "2"), layoutRect(120, 30, 10, 20))
        XCTAssertEqual(host.layoutFrame(ofText: "3"), layoutRect(20, 50, 10, 20))
        XCTAssertEqual(host.layoutFrame(ofText: "4"), layoutRect(70, 50, 10, 20))
    }

    func testLazyHGrid() {
        let host = layoutViewsHost(LazyHGrid(rows: [GridItem(.fixed(30)), GridItem(.fixed(30))], spacing: 5) {
            Text("a"); Text("b"); Text("c")
        })
        // Rows of 30 with 8 between, 68 in all, centred in the 300 the grid
        // takes: from y = 116. Lines 10 wide with 5 between: the grid is 25 by
        // 300, at (187.5, 0).
        XCTAssertEqual(host.layoutFrame(ofText: "a"), layoutRect(187.5, 121, 10, 20))
        XCTAssertEqual(host.layoutFrame(ofText: "b"), layoutRect(187.5, 159, 10, 20))
        XCTAssertEqual(host.layoutFrame(ofText: "c"), layoutRect(202.5, 121, 10, 20))
    }
}
