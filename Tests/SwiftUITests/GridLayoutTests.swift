import XCTest

@testable import WSUSwiftUI

// Text is 10 points per character and 20 high (see LayoutViewsPlatform).
// Every host is 400 by 300 unless a test says otherwise, and centres the root.

@MainActor
final class GridLayoutTests: XCTestCase {
    func testColumnsTakeTheirWidestCellAndRowsTheirTallest() {
        let host = layoutViewsHost(Grid(horizontalSpacing: 10, verticalSpacing: 5) {
            GridRow { Text("a"); Text("bbb") }
            GridRow { Text("cc"); Text("d") }
        })
        // Columns 20 ("cc") and 30 ("bbb") with 10 between: 60 wide. Rows 20
        // and 20 with 5 between: 45 high. Centred: origin (170, 127.5).
        // Cells are centred in their column: "a" at 170 + (20 - 10) / 2.
        XCTAssertEqual(host.layoutFrame(ofText: "a"), layoutRect(175, 127.5, 10, 20))
        XCTAssertEqual(host.layoutFrame(ofText: "bbb"), layoutRect(200, 127.5, 30, 20))
        XCTAssertEqual(host.layoutFrame(ofText: "cc"), layoutRect(170, 152.5, 20, 20))
        XCTAssertEqual(host.layoutFrame(ofText: "d"), layoutRect(210, 152.5, 10, 20))
    }

    func testDefaultSpacing() {
        let host = layoutViewsHost(Grid {
            GridRow { Text("a"); Text("b") }
            GridRow { Text("c"); Text("d") }
        })
        let a = host.layoutFrame(ofText: "a")!, b = host.layoutFrame(ofText: "b")!, c = host.layoutFrame(ofText: "c")!
        XCTAssertEqual(b.minX - a.maxX, 8)
        XCTAssertEqual(c.minY - a.maxY, 8)
    }

    func testAViewOutsideARowSpansEveryColumnAndWidensThem() {
        let host = layoutViewsHost(Grid(horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow { Text("a"); Text("b") }
            Text("cccccc")
        })
        // The columns would be 10 each; the 60-wide text across both widens
        // each by 20. The grid is 60 by 40, at (170, 130).
        XCTAssertEqual(host.layoutFrame(ofText: "a"), layoutRect(180, 130, 10, 20))
        XCTAssertEqual(host.layoutFrame(ofText: "b"), layoutRect(210, 130, 10, 20))
        XCTAssertEqual(host.layoutFrame(ofText: "cccccc"), layoutRect(170, 150, 60, 20))
    }

    func testAFlexibleViewAcrossTheGridFillsTheOfferUnlessUnsized() {
        let flexible = layoutViewsHost(Grid(horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow { Text("a"); Text("b") }
            Divider()
        })
        // The divider is offered the whole 400 and takes it: each column
        // becomes 200. Rows 20 and 1: the grid is 400 by 21, at (0, 139.5).
        XCTAssertEqual(flexible.layoutFrame(ofText: "a"), layoutRect(95, 139.5, 10, 20))
        XCTAssertEqual(flexible.layoutFrame(ofText: "b"), layoutRect(295, 139.5, 10, 20))
        XCTAssertEqual(flexible.layoutFrames(named: "_DividerNode"), [layoutRect(0, 159.5, 400, 1)])

        let unsized = layoutViewsHost(Grid(horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow { Text("a"); Text("b") }
            Divider().layoutValue(key: _GridCellUnsizedAxesKey.self, value: .horizontal)
        })
        // Now the divider takes the width the texts make: 20. The grid is
        // 20 by 21, at (190, 139.5).
        XCTAssertEqual(unsized.layoutFrame(ofText: "a"), layoutRect(190, 139.5, 10, 20))
        XCTAssertEqual(unsized.layoutFrame(ofText: "b"), layoutRect(200, 139.5, 10, 20))
        XCTAssertEqual(unsized.layoutFrames(named: "_DividerNode"), [layoutRect(190, 159.5, 20, 1)])
    }

    func testCellSpanningColumnsAndColumnAlignment() {
        let host = layoutViewsHost(Grid(horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow { Text("aaaa"); Text("b"); Text("c") }
            GridRow { Text("dd").layoutValue(key: _GridCellColumnsKey.self, value: 2); Text("e") }
            GridRow { Text("f").layoutValue(key: _GridColumnAlignmentKey.self, value: .trailing); Text("g") }
        })
        // Columns 40, 10, 10: the grid is 60 by 60, at (170, 120).
        XCTAssertEqual(host.layoutFrame(ofText: "aaaa"), layoutRect(170, 120, 40, 20))
        XCTAssertEqual(host.layoutFrame(ofText: "b"), layoutRect(210, 120, 10, 20))
        XCTAssertEqual(host.layoutFrame(ofText: "c"), layoutRect(220, 120, 10, 20))
        // "dd" spans the first two columns, 50 wide, and is centred in them.
        XCTAssertEqual(host.layoutFrame(ofText: "dd"), layoutRect(185, 140, 20, 20))
        // "e" follows the span, in the third column.
        XCTAssertEqual(host.layoutFrame(ofText: "e"), layoutRect(220, 140, 10, 20))
        // The first column is aligned to its trailing edge, set by "f".
        XCTAssertEqual(host.layoutFrame(ofText: "f"), layoutRect(200, 160, 10, 20))
        XCTAssertEqual(host.layoutFrame(ofText: "g"), layoutRect(210, 160, 10, 20))
    }

    func testCellAnchorAndRowAlignment() {
        let host = layoutViewsHost(Grid(horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow { Color.red.frame(width: 40, height: 40); Text("g").layoutValue(key: _GridCellAnchorKey.self, value: .bottomTrailing) }
            GridRow(alignment: .bottom) { Color.blue.frame(width: 10, height: 30); Text("iiii") }
        })
        // Columns 40 and 40, rows 40 and 30: the grid is 80 by 70, at (160, 115).
        XCTAssertEqual(host.layoutFrames(named: "Color"), [layoutRect(160, 115, 40, 40), layoutRect(175, 155, 10, 30)])
        // "g" is pinned to the bottom trailing corner of its 40 by 40 cell.
        XCTAssertEqual(host.layoutFrame(ofText: "g"), layoutRect(230, 135, 10, 20))
        // The second row aligns its cells' bottoms: "iiii" is 10 below the row's top.
        XCTAssertEqual(host.layoutFrame(ofText: "iiii"), layoutRect(200, 165, 40, 20))
    }

    func testGridAlignment() {
        let host = layoutViewsHost(Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow { Text("a"); Color.red.frame(width: 30, height: 40) }
            GridRow { Text("bbb"); Text("c") }
        })
        // Columns 30 and 30, rows 40 and 20: the grid is 60 by 60, at (170, 120).
        XCTAssertEqual(host.layoutFrame(ofText: "a"), layoutRect(170, 120, 10, 20))
        XCTAssertEqual(host.layoutFrame(ofText: "c"), layoutRect(200, 160, 10, 20))
    }

    func testRowsFromForEachAndGroupsOfCells() {
        let host = layoutViewsHost(Grid(horizontalSpacing: 0, verticalSpacing: 0) {
            ForEach(0..<2) { index in
                GridRow {
                    Text("r\(index)")
                    Group { Text("x\(index)"); Text("y\(index)") }
                }
            }
        })
        // Two rows of three 20-wide cells: 60 by 40, at (170, 130).
        XCTAssertEqual(host.layoutFrame(ofText: "r0"), layoutRect(170, 130, 20, 20))
        XCTAssertEqual(host.layoutFrame(ofText: "y0"), layoutRect(210, 130, 20, 20))
        XCTAssertEqual(host.layoutFrame(ofText: "x1"), layoutRect(190, 150, 20, 20))
    }

    func testFlexibleCellsShareTheOfferedSpace() {
        let host = layoutViewsHost(Grid(horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow { Text("ab"); Color.red }
        }, width: 100, height: 50)
        // The text column is served first and takes 20; the colour takes the
        // remaining 80 and the whole height.
        XCTAssertEqual(host.layoutFrame(ofText: "ab"), layoutRect(0, 15, 20, 20))
        XCTAssertEqual(host.layoutFrames(named: "Color"), [layoutRect(20, 0, 80, 50)])
    }

    func testGridLayoutUsedDirectly() {
        let host = layoutViewsHost(GridLayout(horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow { Text("a"); Text("bb") }
            GridRow { Text("ccc"); Text("d") }
        })
        // Columns 30 and 20: 50 by 40 at (175, 130).
        XCTAssertEqual(host.layoutFrame(ofText: "a"), layoutRect(185, 130, 10, 20))
        XCTAssertEqual(host.layoutFrame(ofText: "d"), layoutRect(210, 150, 10, 20))
    }

    func testGridRowOutsideAGridIsAGroup() {
        let host = layoutViewsHost(HStack(spacing: 0) { GridRow { Text("a"); Text("b") } }, width: 20, height: 20)
        XCTAssertEqual(host.layoutFrame(ofText: "a"), layoutRect(0, 0, 10, 20))
        XCTAssertEqual(host.layoutFrame(ofText: "b"), layoutRect(10, 0, 10, 20))
    }
}
