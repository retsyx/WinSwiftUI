@testable import WSUAppKit
import WSUObjectiveC
import WSUPlatform
import XCTest

/// A table's data source and delegate over rows of a name and a size, which
/// records what the table asks and tells it.
@MainActor
private final class Rows: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate, NSMenuDelegate {
    var names: [String]
    var log: [String] = []
    var rowCountCalls = 0
    var cellsMade = 0
    var refusedRows: Set<Int> = []
    var draggable = false
    var dropAnswer: NSDragOperation = []
    /// Where a validated drop is moved to, if anywhere.
    var retarget: (row: Int, operation: NSTableView.DropOperation)?
    var makeRowView: (() -> NSTableRowView)?
    var sortChanges = 0

    init(_ names: [String]) { self.names = names }

    convenience init(count: Int) { self.init((0..<count).map { "Row \($0)" }) }

    func numberOfRows(in tableView: NSTableView) -> Int {
        rowCountCalls += 1
        return names.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn else { return nil }
        let cell: NSTableCellView
        if let reused = tableView.makeView(withIdentifier: tableColumn.identifier, owner: self) as? NSTableCellView {
            cell = reused
        } else {
            cellsMade += 1
            cell = NSTableCellView()
            cell.identifier = tableColumn.identifier
            let field = NSTextField(labelWithString: "")
            field.frame = rect(2, 0, 50, 16)
            field.delegate = self
            cell.addSubview(field)
            cell.textField = field
        }
        cell.textField?.stringValue = tableColumn.identifier.rawValue == "name" ? names[row] : "\(row) KB"
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { makeRowView?() }
    func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) { log.append("add \(row)") }
    func tableView(_ tableView: NSTableView, didRemove rowView: NSTableRowView, forRow row: Int) { log.append("remove \(row)") }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { !refusedRows.contains(row) }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let table = notification.object as! NSTableView
        log.append("selection \(Array(table.selectedRowIndexes))")
    }

    func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? { names[row] }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) { sortChanges += 1 }

    // Dragging.

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        guard draggable else { return nil }
        let item = NSPasteboardItem()
        item.setString(names[row], forType: .string)
        return item
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint,
                   forRowIndexes rowIndexes: IndexSet) {
        log.append("drag \(Array(rowIndexes))")
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint,
                   operation: NSDragOperation) {
        log.append("dragEnded \(operation.rawValue)")
    }

    func tableView(_ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        log.append("validate \(row) \(dropOperation == .on ? "on" : "above")")
        if let retarget { tableView.setDropRow(retarget.row, dropOperation: retarget.operation) }
        return dropAnswer
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        let text = info.draggingPasteboard.string(forType: .string) ?? ""
        let fromTable = (info.draggingSource as? NSTableView) === tableView
        log.append("accept \(row) \(dropOperation == .on ? "on" : "above") \(text)\(fromTable ? " from the table" : "")")
        return true
    }

    // Editing and menus.

    var cancelsWith: (() -> Void)?

    func controlTextDidEndEditing(_ obj: Notification) {
        log.append("endEditing \((obj.object as? NSTextField)?.stringValue ?? "")")
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard commandSelector == Selector("cancelOperation:"), let cancelsWith else { return false }
        cancelsWith()
        return true
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let table = menuTable
        log.append("menu clicked \(table?.clickedRow ?? -99)")
    }

    weak var menuTable: NSTableView?

    func clicked(_ sender: Any?) { log.append("action \((sender as? NSTableView)?.clickedRow ?? -99)") }
    func doubleClicked(_ sender: Any?) { log.append("double \((sender as? NSTableView)?.clickedRow ?? -99)") }

    static let register: Void = {
        _objcRegisterMethod(Rows.self, "clicked:") { o, a in o.clicked(a[0]) }
        _objcRegisterMethod(Rows.self, "doubleClicked:") { o, a in o.doubleClicked(a[0]) }
    }()
}

/// A row view that records when its selection is drawn.
private final class RecordingRowView: NSTableRowView {
    nonisolated(unsafe) static var drawn: [Int] = []

    override func drawSelection(in dirtyRect: NSRect) {
        RecordingRowView.drawn.append(_row)
        NSColor.red.setFill()
        NSBezierPath.fill(bounds)
    }
}

/// A table in a scroll view in a shown window: 300 points wide and 128 high,
/// of which the header takes 28, so 100 points of rows show. The style is
/// plain and rows are 18 points high with 2 of spacing: five rows show, each
/// 20 points down from the last. Two columns, "name" 100 wide and "size" 60.
@MainActor
private final class Scene {
    let platform: HeadlessPlatform
    let window: NSWindow
    let scroll: NSScrollView
    let table: NSTableView
    let rows: Rows

    init(_ rows: Rows, autoresizing: NSTableView.ColumnAutoresizingStyle = .noColumnAutoresizing) {
        _ = Rows.register
        platform = installHeadlessPlatform()
        window = makeShownWindow()
        self.rows = rows
        let table = NSTableView()
        self.table = table
        table.style = .plain
        table.rowHeight = 18
        table.columnAutoresizingStyle = autoresizing
        for (identifier, title, width) in [("name", "Name", 100), ("size", "Size", 60)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier))
            column.title = title
            column.width = CGFloat(width)
            table.addTableColumn(column)
        }
        table.dataSource = rows
        table.delegate = rows
        rows.menuTable = table
        scroll = NSScrollView(frame: rect(0, 0, 300, 128))
        scroll.drawsBackground = false
        scroll.documentView = table
        window.contentView?.addSubview(scroll)
        settle()
    }

    /// Runs the window's layout and display, and what they posted.
    func settle() {
        window.displayIfNeeded()
        platform.runPostedWork()
        window.displayIfNeeded()
    }

    /// A point of the table, as the platform's content coordinates: from
    /// the top left of the window's 400 by 300 content.
    func content(_ point: NSPoint, in view: NSView? = nil) -> CGPoint {
        let inWindow = (view ?? table).convert(point, to: nil)
        return CGPoint(x: inWindow.x, y: 300 - inWindow.y)
    }

    /// The middle of a row, `x` points from the table's leading edge.
    func point(row: Int, x: CGFloat = 30) -> CGPoint {
        content(NSPoint(x: x, y: table.rect(ofRow: row).midY))
    }

    func click(row: Int, modifiers: Modifiers = []) {
        window.headless.userChangesModifiers(to: modifiers)
        window.headless.userClick(at: point(row: row))
        window.headless.userChangesModifiers(to: [])
    }

    var selection: [Int] { Array(table.selectedRowIndexes) }
    var shownRows: [Int] {
        var result: [Int] = []
        table.enumerateAvailableRowViews { _, row in result.append(row) }
        return result
    }
}

final class TableViewTests: XCTestCase {
    // MARK: Geometry

    func testTheTableFillsItsClipViewUnderItsHeader() {
        onMainActor {
            let scene = Scene(Rows(count: 3))
            let (scroll, table) = (scene.scroll, scene.table)
            // The scroll view shows the header above the clip view.
            let header = try! XCTUnwrap(table.headerView)
            XCTAssertTrue(header.superview === scroll)
            XCTAssertEqual(header.frame, rect(0, 100, 300, 28))
            XCTAssertEqual(scroll.contentView.frame, rect(0, 0, 300, 100))
            XCTAssertEqual(scroll.contentSize, NSSize(width: 300, height: 100))
            // Three rows are 60 points; the table is as large as what shows.
            XCTAssertEqual(table.numberOfRows, 3)
            XCTAssertEqual(table.frame, rect(0, 0, 300, 100))
            XCTAssertTrue(table.isFlipped)
            XCTAssertEqual(table.rect(ofRow: 1), rect(0, 20, 300, 20))
            XCTAssertEqual(table.rect(ofRow: 3), .zero)
            // A column's rectangle has the spacing; a cell's frame is inside it.
            XCTAssertEqual(table.rect(ofColumn: 0), rect(0, 0, 103, 100))
            XCTAssertEqual(table.rect(ofColumn: 1), rect(103, 0, 63, 100))
            XCTAssertEqual(table.frameOfCell(atColumn: 1, row: 1), rect(104.5, 21, 60, 18))
            XCTAssertEqual(table.row(at: NSPoint(x: 10, y: 45)), 2)
            XCTAssertEqual(table.row(at: NSPoint(x: 10, y: 70)), -1, "below the last row")
            XCTAssertEqual(table.column(at: NSPoint(x: 104, y: 5)), 1)
            XCTAssertEqual(table.column(at: NSPoint(x: 200, y: 5)), -1, "past the last column")
            XCTAssertEqual(table.rows(in: rect(0, 10, 10, 25)), NSRange(location: 0, length: 2))
            XCTAssertEqual(table.columnIndexes(in: rect(100, 0, 10, 10)), IndexSet([0, 1]))
            XCTAssertEqual(table.column(withIdentifier: NSUserInterfaceItemIdentifier("size")), 1)
            XCTAssertEqual(table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("name"))?.title, "Name")

            // More rows than show: the table is as high as its rows.
            scene.rows.names = (0..<50).map { "Row \($0)" }
            table.reloadData()
            scene.settle()
            XCTAssertEqual(table.frame, rect(0, 0, 300, 1000))
            XCTAssertEqual(table.rows(in: table.visibleRect), NSRange(location: 0, length: 5))

            // A table without a header gives its place to the rows.
            table.headerView = nil
            XCTAssertNil(header.superview)
            XCTAssertEqual(scroll.contentView.frame, rect(0, 0, 300, 128))
        }
    }

    func testColumnsResizeToTheWidthInViewByTheAutoresizingStyle() {
        onMainActor {
            // 300 points for 166 of columns: 134 to share.
            var scene = Scene(Rows(count: 3), autoresizing: .uniformColumnAutoresizingStyle)
            var widths: [CGFloat] { scene.table.tableColumns.map(\.width) }
            XCTAssertEqual(widths, [167, 127])
            XCTAssertEqual(scene.table.frame.width, 300)
            // The scroll view narrows by 100: 50 each.
            scene.scroll.setFrameSize(NSSize(width: 200, height: 128))
            XCTAssertEqual(widths, [117, 77])
            // A column at its least width takes no more; the other takes the rest.
            scene.table.tableColumns[0].minWidth = 110
            scene.scroll.setFrameSize(NSSize(width: 180, height: 128))
            XCTAssertEqual(widths, [110, 64])

            scene = Scene(Rows(count: 3), autoresizing: .lastColumnOnlyAutoresizingStyle)
            XCTAssertEqual(widths, [100, 194])
            scene = Scene(Rows(count: 3), autoresizing: .firstColumnOnlyAutoresizingStyle)
            XCTAssertEqual(widths, [234, 60])
            scene = Scene(Rows(count: 3), autoresizing: .sequentialColumnAutoresizingStyle)
            XCTAssertEqual(widths, [234, 60])
            scene = Scene(Rows(count: 3), autoresizing: .reverseSequentialColumnAutoresizingStyle)
            XCTAssertEqual(widths, [100, 194])

            // Columns narrower than what shows leave the table as wide as it;
            // wider ones make it scroll sideways.
            scene = Scene(Rows(count: 3))
            XCTAssertEqual(widths, [100, 60])
            scene.table.tableColumns[1].width = 400
            scene.settle()
            XCTAssertEqual(scene.table.frame.width, 506)
            // A hidden column takes no room.
            scene.table.tableColumns[0].isHidden = true
            scene.settle()
            XCTAssertEqual(scene.table.rect(ofColumn: 1), rect(0, 0, 403, 100))
            XCTAssertEqual(scene.table.column(at: NSPoint(x: 5, y: 5)), 1)
        }
    }

    func testTheStylesPadTheRows() {
        onMainActor {
            let scene = Scene(Rows(count: 3))
            scene.table.style = .inset
            scene.settle()
            XCTAssertEqual(scene.table.effectiveStyle, .inset)
            XCTAssertEqual(scene.table.rect(ofColumn: 0).minX, 16)
            scene.table.style = .fullWidth
            scene.settle()
            XCTAssertEqual(scene.table.rect(ofColumn: 0).minX, 6)
            // An automatic style is full width in a bordered scroll view.
            scene.table.style = .automatic
            XCTAssertEqual(scene.table.effectiveStyle, .inset)
            scene.scroll.borderType = .lineBorder
            XCTAssertEqual(scene.table.effectiveStyle, .fullWidth)
        }
    }

    func testRowsOfTheirOwnHeights() {
        onMainActor {
            final class TallRows: NSObject, NSTableViewDataSource, NSTableViewDelegate {
                func numberOfRows(in tableView: NSTableView) -> Int { 4 }
                func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { row == 1 ? 38 : 18 }
            }
            let scene = Scene(Rows(count: 0))
            let tall = TallRows()
            scene.table.dataSource = tall
            scene.table.delegate = tall
            scene.settle()
            XCTAssertEqual(scene.table.rect(ofRow: 1), rect(0, 20, 300, 40))
            XCTAssertEqual(scene.table.rect(ofRow: 2), rect(0, 60, 300, 20))
            XCTAssertEqual(scene.table.row(at: NSPoint(x: 5, y: 59)), 1)
            XCTAssertEqual(scene.table.row(at: NSPoint(x: 5, y: 60)), 2)
            XCTAssertEqual(scene.table.row(at: NSPoint(x: 5, y: 100)), -1)
            XCTAssertEqual(scene.table.rows(in: rect(0, 30, 10, 40)), NSRange(location: 1, length: 2))
        }
    }

    // MARK: Rows and their views

    func testRowsAreLoadedWhenTheyAreNeeded() {
        onMainActor {
            let scene = Scene(Rows(count: 5))
            let (table, rows) = (scene.table, scene.rows)
            table.allowsMultipleSelection = true
            table.selectRowIndexes(IndexSet([1, 4]), byExtendingSelection: false)
            rows.log = []
            rows.rowCountCalls = 0

            // Reloading asks nothing; the next question about rows does, once.
            rows.names = ["a", "b", "c"]
            table.reloadData()
            XCTAssertEqual(rows.rowCountCalls, 0)
            XCTAssertEqual(table.numberOfRows, 3)
            XCTAssertEqual(table.numberOfRows, 3)
            XCTAssertEqual(rows.rowCountCalls, 1)
            // The selection keeps the rows that are still there.
            XCTAssertEqual(scene.selection, [1])
            XCTAssertEqual(rows.log.filter { $0.hasPrefix("selection") }, ["selection [1]"])

            // The layout loads them too.
            rows.names = ["a"]
            table.reloadData()
            rows.rowCountCalls = 0
            scene.settle()
            XCTAssertEqual(rows.rowCountCalls, 1)
            XCTAssertEqual(scene.shownRows, [0])
            XCTAssertEqual(scene.selection, [])
        }
    }

    func testOnlyTheRowsInViewHaveViewsAndCellViewsAreUsedAgain() {
        onMainActor {
            let scene = Scene(Rows(count: 1000))
            let (table, rows) = (scene.table, scene.rows)
            // Five rows show; two more are ready below them.
            XCTAssertEqual(scene.shownRows, Array(0...6))
            XCTAssertEqual(rows.cellsMade, 14)
            XCTAssertEqual(rows.log, (0...6).map { "add \($0)" })
            let first = try! XCTUnwrap(table.rowView(atRow: 0, makeIfNecessary: false))
            XCTAssertTrue(first.superview === table)
            XCTAssertEqual(first.frame, rect(0, 0, 300, 20))
            XCTAssertEqual(first.numberOfColumns, 2)
            let cell = try! XCTUnwrap(first.view(atColumn: 1) as? NSTableCellView)
            XCTAssertEqual(cell.frame, rect(104.5, 1, 60, 18))
            XCTAssertEqual(cell.textField?.stringValue, "0 KB")
            XCTAssertTrue(table.view(atColumn: 1, row: 0, makeIfNecessary: false) === cell)
            XCTAssertEqual(table.row(for: try! XCTUnwrap(cell.textField)), 0)
            XCTAssertEqual(table.column(for: try! XCTUnwrap(cell.textField)), 1)
            XCTAssertNil(table.rowView(atRow: 500, makeIfNecessary: false))

            // Scrolling to row 50 lets go of the first rows and makes the
            // ones there, with the cell views the others gave up.
            rows.log = []
            scene.scroll.contentView.scroll(to: NSPoint(x: 0, y: 1000))
            XCTAssertEqual(scene.shownRows, Array(48...56))
            XCTAssertEqual(rows.cellsMade, 18, "seven rows' cells were used again for nine rows")
            XCTAssertEqual(rows.log.filter { $0.hasPrefix("remove") }.count, 7)
            XCTAssertNil(first.superview)
            XCTAssertEqual((table.view(atColumn: 0, row: 50, makeIfNecessary: false) as? NSTableCellView)?.textField?.stringValue, "Row 50")
            XCTAssertEqual(table.subviews.filter { $0 is NSTableRowView }.count, 9)

            // The user scrolling does the same.
            let element = scene.scroll.contentView.headless.children.first { $0 is HeadlessScrollElement } as! HeadlessScrollElement
            XCTAssertTrue(element.userScrolls(by: CGSize(width: 0, height: -100)))
            XCTAssertEqual(scene.shownRows, Array(53...61))

            // A row out of view gets its view when asked to, until the rows
            // in view next change.
            let far = try! XCTUnwrap(table.view(atColumn: 0, row: 500, makeIfNecessary: true) as? NSTableCellView)
            XCTAssertEqual(far.textField?.stringValue, "Row 500")
            XCTAssertNotNil(table.rowView(atRow: 500, makeIfNecessary: false))
            scene.scroll.contentView.scroll(to: .zero)
            XCTAssertNil(table.rowView(atRow: 500, makeIfNecessary: false))
            XCTAssertEqual(scene.shownRows, Array(0...6))

            // Reloading makes the views again, at the next layout.
            rows.names = ["Only"]
            table.reloadData()
            XCTAssertEqual(scene.shownRows, [], "the old rows' views are no longer the table's")
            scene.settle()
            XCTAssertEqual(scene.shownRows, [0])
            XCTAssertEqual(table.subviews.filter { $0 is NSTableRowView }.count, 1)
            XCTAssertEqual((table.view(atColumn: 0, row: 0, makeIfNecessary: false) as? NSTableCellView)?.textField?.stringValue, "Only")
        }
    }

    func testScrollingARowIntoView() {
        onMainActor {
            let scene = Scene(Rows(count: 50))
            let clip = scene.scroll.contentView
            scene.table.scrollRowToVisible(2)
            XCTAssertEqual(clip.bounds.origin, .zero, "a row in view moves nothing")
            scene.table.scrollRowToVisible(10)
            XCTAssertEqual(clip.bounds.origin, NSPoint(x: 0, y: 120), "the least that shows row 10 whole")
            scene.table.scrollRowToVisible(3)
            XCTAssertEqual(clip.bounds.origin, NSPoint(x: 0, y: 60))
            XCTAssertTrue(scene.shownRows.contains(3))
        }
    }

    func testATableWithoutViewsShowsItsObjectValuesAsText() {
        onMainActor {
            final class Values: NSObject, NSTableViewDataSource {
                func numberOfRows(in tableView: NSTableView) -> Int { 2 }
                func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any? {
                    tableColumn?.identifier.rawValue == "name" ? "Item \(row)" : NSNumber(value: row * 10)
                }
            }
            let scene = Scene(Rows(count: 0))
            let values = Values()
            scene.table.delegate = nil
            scene.table.dataSource = values
            scene.settle()
            let name = try! XCTUnwrap(scene.table.view(atColumn: 0, row: 1, makeIfNecessary: false) as? NSTableCellView)
            XCTAssertEqual(name.textField?.stringValue, "Item 1")
            XCTAssertEqual(name.objectValue as? String, "Item 1")
            let size = try! XCTUnwrap(scene.table.view(atColumn: 1, row: 1, makeIfNecessary: false) as? NSTableCellView)
            XCTAssertEqual(size.textField?.stringValue, "10")
        }
    }

    func testReloadingSomeCellsAndGroupRows() {
        onMainActor {
            final class Groups: NSObject, NSTableViewDataSource, NSTableViewDelegate {
                var asked: [String] = []
                func numberOfRows(in tableView: NSTableView) -> Int { 3 }
                func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { row == 0 }
                func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
                    asked.append("\(tableColumn?.identifier.rawValue ?? "group") \(row)")
                    return NSTextField(labelWithString: tableColumn == nil ? "Group" : "Cell")
                }
            }
            let scene = Scene(Rows(count: 0))
            let groups = Groups()
            scene.table.dataSource = groups
            scene.table.delegate = groups
            scene.settle()
            // A group row has one view across the row, asked for with no column.
            XCTAssertEqual(groups.asked.sorted(), ["group 0", "name 1", "name 2", "size 1", "size 2"])
            let group = try! XCTUnwrap(scene.table.rowView(atRow: 0, makeIfNecessary: false))
            XCTAssertTrue(group.isGroupRowStyle)
            XCTAssertEqual((group.view(atColumn: 0) as? NSView)?.frame, rect(0, 1, 300, 18))
            XCTAssertEqual(scene.table.column(for: try! XCTUnwrap(group.view(atColumn: 0) as? NSView)), 0)

            // Reloading a cell asks for that cell's view again, and no other.
            groups.asked = []
            let old = try! XCTUnwrap(scene.table.view(atColumn: 1, row: 2, makeIfNecessary: false))
            scene.table.reloadData(forRowIndexes: IndexSet(integer: 2), columnIndexes: IndexSet(integer: 1))
            XCTAssertEqual(groups.asked, ["size 2"])
            let new = try! XCTUnwrap(scene.table.view(atColumn: 1, row: 2, makeIfNecessary: false))
            XCTAssertFalse(old === new)
            XCTAssertNil(old.superview)
            XCTAssertEqual(new.frame, rect(104.5, 1, 60, 18))
        }
    }

    func testATableOutsideAScrollViewIsAsLargeAsItsRowsAndColumns() {
        onMainActor {
            _ = installHeadlessPlatform()
            let window = makeShownWindow()
            let rows = Rows(count: 4)
            let table = NSTableView(frame: rect(10, 10, 200, 50))
            table.style = .plain
            table.columnAutoresizingStyle = .noColumnAutoresizing
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
            table.addTableColumn(column)
            table.dataSource = rows
            table.delegate = rows
            window.contentView?.addSubview(table)
            window.displayIfNeeded()
            XCTAssertEqual(table.frame.size, NSSize(width: 103, height: 76), "four rows of 17 and 2, a column of 100 and 3")
            XCTAssertEqual(table.subviews.filter { $0 is NSTableRowView }.count, 4)
            XCTAssertNil(table.headerView?.superview, "no scroll view shows the header")
        }
    }

    // MARK: Selection

    func testClicksSelectAsAMacsDo() {
        onMainActor {
            let scene = Scene(Rows(count: 3))
            let (table, rows) = (scene.table, scene.rows)
            table.allowsMultipleSelection = true
            rows.log = []

            scene.click(row: 1)
            XCTAssertEqual(scene.selection, [1])
            XCTAssertTrue(scene.window.firstResponder === table, "a click gives the table the keyboard")
            XCTAssertEqual(table.selectedRow, 1)
            XCTAssertTrue(table.isRowSelected(1))
            // Command adds a row and takes one away; Control is Command here.
            scene.click(row: 2, modifiers: [.control])
            XCTAssertEqual(scene.selection, [1, 2])
            scene.click(row: 1, modifiers: [.control])
            XCTAssertEqual(scene.selection, [2])
            // Shift selects from where the selection started.
            scene.click(row: 0, modifiers: [.shift])
            XCTAssertEqual(scene.selection, [0, 1, 2])
            XCTAssertEqual(rows.log, ["selection [1]", "selection [1, 2]", "selection [2]", "selection [0, 1, 2]"])

            // A press on one of several selected rows waits for the release
            // to select it alone, so that they can be dragged together.
            scene.window.headless.userPointerDown(at: scene.point(row: 1))
            XCTAssertEqual(scene.selection, [0, 1, 2])
            scene.window.headless.userPointerUp(at: scene.point(row: 1))
            XCTAssertEqual(scene.selection, [1])

            // A click below the rows selects nothing.
            scene.window.headless.userClick(at: scene.content(NSPoint(x: 30, y: 80)))
            XCTAssertEqual(scene.selection, [])
            // Unless the table needs a selection.
            scene.click(row: 0)
            table.allowsEmptySelection = false
            scene.window.headless.userClick(at: scene.content(NSPoint(x: 30, y: 80)))
            XCTAssertEqual(scene.selection, [0])
            scene.click(row: 0, modifiers: [.control])
            XCTAssertEqual(scene.selection, [0])

            // The delegate may refuse a row.
            rows.refusedRows = [2]
            scene.click(row: 2)
            XCTAssertEqual(scene.selection, [0])
            // A table that selects one row at a time.
            rows.refusedRows = []
            table.allowsMultipleSelection = false
            scene.click(row: 1, modifiers: [.control])
            XCTAssertEqual(scene.selection, [1])
            scene.click(row: 2, modifiers: [.shift])
            XCTAssertEqual(scene.selection, [2])
        }
    }

    func testAPressThatMovesSelectsTheRowsItPassesOver() {
        onMainActor {
            let scene = Scene(Rows(count: 5))
            scene.table.allowsMultipleSelection = true
            var changing = 0
            let observer = NotificationCenter.default.addObserver(forName: NSTableView.selectionIsChangingNotification,
                                                                  object: scene.table, queue: nil) { _ in
                MainActor.assumeIsolated { changing += 1 }
            }
            defer { NotificationCenter.default.removeObserver(observer) }
            scene.window.headless.userDrags(from: scene.point(row: 1), through: [scene.point(row: 2), scene.point(row: 3)])
            XCTAssertEqual(scene.selection, [1, 2, 3])
            XCTAssertEqual(changing, 2)
            // Back up past where it started.
            scene.window.headless.userDrags(from: scene.point(row: 2), through: [scene.point(row: 0)])
            XCTAssertEqual(scene.selection, [0, 1, 2])
        }
    }

    func testSelectingByProgram() {
        onMainActor {
            let scene = Scene(Rows(count: 5))
            let (table, rows) = (scene.table, scene.rows)
            rows.log = []
            rows.refusedRows = [3]
            // The delegate is not asked; one row at a time takes the last.
            table.selectRowIndexes(IndexSet([1, 3]), byExtendingSelection: false)
            XCTAssertEqual(scene.selection, [3])
            table.allowsMultipleSelection = true
            table.selectRowIndexes(IndexSet([1, 9]), byExtendingSelection: true)
            XCTAssertEqual(scene.selection, [1, 3], "a row the table does not have is left out")
            table.selectRowIndexes(IndexSet([1, 3]), byExtendingSelection: false)
            XCTAssertEqual(rows.log, ["selection [3]", "selection [1, 3]"], "no change, no word of one")
            XCTAssertEqual(table.numberOfSelectedRows, 2)
            XCTAssertEqual(table.selectedRow, 3)
            table.deselectRow(3)
            XCTAssertEqual(scene.selection, [1])
            table.selectAll(nil)
            XCTAssertEqual(scene.selection, [0, 1, 2, 4], "the user's Select All asks the delegate")
            table.deselectAll(nil)
            XCTAssertEqual(scene.selection, [])
            XCTAssertTrue(NSApp.sendAction(Selector("selectAll:"), to: table, from: nil))
            XCTAssertEqual(scene.selection, [0, 1, 2, 4])
            XCTAssertTrue(NSApp.sendAction(Selector("deselectAll:"), to: table, from: nil))
            XCTAssertEqual(scene.selection, [])

            // Rows that come and go carry the selection with them.
            rows.refusedRows = []
            table.selectRowIndexes(IndexSet([1, 3]), byExtendingSelection: false)
            rows.names.insert("New", at: 0)
            table.insertRows(at: IndexSet(integer: 0))
            XCTAssertEqual(table.numberOfRows, 6)
            XCTAssertEqual(scene.selection, [2, 4])
            rows.names.remove(at: 2)
            table.removeRows(at: IndexSet(integer: 2))
            XCTAssertEqual(scene.selection, [3])
            rows.names.swapAt(3, 0)
            table.moveRow(at: 3, to: 0)
            XCTAssertEqual(scene.selection, [0])
        }
    }

    func testTheArrowKeysMoveTheSelection() {
        onMainActor {
            let scene = Scene(Rows(count: 50))
            let (table, headless) = (scene.table, scene.window.headless)
            table.allowsMultipleSelection = true
            scene.window.makeFirstResponder(table)
            // With nothing selected, Down takes the first row and Up the last.
            XCTAssertTrue(headless.userPressesKey(VirtualKey.down))
            XCTAssertEqual(scene.selection, [0])
            headless.userPressesKey(VirtualKey.down)
            headless.userPressesKey(VirtualKey.down)
            XCTAssertEqual(scene.selection, [2])
            // Shift reaches from where the selection started.
            headless.userPressesKey(VirtualKey.down, modifiers: [.shift])
            headless.userPressesKey(VirtualKey.down, modifiers: [.shift])
            XCTAssertEqual(scene.selection, [2, 3, 4])
            headless.userPressesKey(VirtualKey.up, modifiers: [.shift])
            XCTAssertEqual(scene.selection, [2, 3])
            headless.userPressesKey(VirtualKey.up)
            XCTAssertEqual(scene.selection, [2])
            // The selection stays in view.
            for _ in 0..<5 { headless.userPressesKey(VirtualKey.down) }
            XCTAssertEqual(scene.selection, [7])
            XCTAssertEqual(scene.scroll.contentView.bounds.origin.y, 60)
            // A row the delegate refuses is passed over.
            scene.rows.refusedRows = [8]
            headless.userPressesKey(VirtualKey.down)
            XCTAssertEqual(scene.selection, [9])
            // The top row stops Up.
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            headless.userPressesKey(VirtualKey.up)
            XCTAssertEqual(scene.selection, [0])

            // End, Home and the page keys scroll and leave the selection.
            headless.userPressesKey(VirtualKey.end)
            XCTAssertEqual(scene.scroll.contentView.bounds.origin.y, 900)
            headless.userPressesKey(VirtualKey.home)
            XCTAssertEqual(scene.scroll.contentView.bounds.origin.y, 0)
            headless.userPressesKey(0x22)
            XCTAssertEqual(scene.scroll.contentView.bounds.origin.y, 80, "a page less a row")
            headless.userPressesKey(0x21)
            XCTAssertEqual(scene.scroll.contentView.bounds.origin.y, 0)
            XCTAssertEqual(scene.selection, [0])

            // A key the table has no use for goes on up the responder chain.
            XCTAssertFalse(headless.userPressesKey(VirtualKey.escape))
        }
    }

    func testTypingSelectsTheRowThatStartsWithIt() {
        onMainActor {
            let scene = Scene(Rows(["Apple", "Banana", "Cherry", "Blueberry", "Bilberry"]))
            scene.window.makeFirstResponder(scene.table)
            scene.window.headless.userTypes("b")
            XCTAssertEqual(scene.selection, [1])
            // Typed straight after, a letter narrows the search.
            scene.window.headless.userTypes("l")
            XCTAssertEqual(scene.selection, [3])
            scene.table.allowsTypeSelect = false
            XCTAssertFalse(scene.window.headless.userPressesKey(VirtualKey.letter("c"), characters: "c"))
            XCTAssertEqual(scene.selection, [3])
        }
    }

    // MARK: Actions and menus

    func testTheActionsAndTheClickedRow() {
        onMainActor {
            let scene = Scene(Rows(count: 3))
            let (table, rows) = (scene.table, scene.rows)
            table.target = rows
            table.action = Selector("clicked:")
            table.doubleAction = Selector("doubleClicked:")
            rows.log = []
            XCTAssertEqual(table.clickedRow, -1)

            scene.click(row: 1)
            XCTAssertEqual(rows.log, ["selection [1]", "action 1"], "the action follows the release, with the row clicked")
            XCTAssertEqual(table.clickedRow, -1, "the clicked row is the action's to read")
            XCTAssertEqual(table.clickedColumn, -1)

            // A second click soon after is a double click.
            rows.log = []
            scene.window.headless.userClick(at: scene.point(row: 1))
            XCTAssertEqual(rows.log, ["double 1"])
            // A click on no row has no clicked row.
            rows.log = []
            scene.platform.advanceClock(by: 5)
            scene.window.headless.userClick(at: scene.content(NSPoint(x: 30, y: 80)))
            XCTAssertEqual(rows.log, ["selection []", "action -1"])
        }
    }

    func testTheContextMenuIsTheClickedRows() {
        onMainActor {
            let scene = Scene(Rows(count: 3))
            let (table, rows) = (scene.table, scene.rows)
            let menu = NSMenu()
            menu.delegate = rows
            menu.addItem(withTitle: "Open", action: nil, keyEquivalent: "")
            table.menu = menu
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            rows.log = []

            // A secondary click on a row: the delegate fills the menu knowing
            // the row, which is not selected by it.
            scene.platform.queueMenuResponse(.dismiss)
            XCTAssertTrue(scene.window.headless.userClick(at: scene.point(row: 2), button: .secondary))
            XCTAssertEqual(rows.log, ["menu clicked 2"])
            XCTAssertEqual(scene.selection, [0])
            XCTAssertEqual(table.clickedRow, -1, "over with the menu")
            XCTAssertTrue((menu._platformMenu as? HeadlessMenu)?.lastPopUpWasModal == true)

            // Below the rows there is no clicked row; the menu still shows.
            rows.log = []
            scene.platform.queueMenuResponse(.dismiss)
            scene.window.headless.userClick(at: scene.content(NSPoint(x: 30, y: 80)), button: .secondary)
            XCTAssertEqual(rows.log, ["menu clicked -1"])
        }
    }

    // MARK: Row views

    func testASelectedRowDrawsItsSelection() {
        onMainActor {
            let rows = Rows(count: 3)
            rows.makeRowView = { RecordingRowView(frame: .zero) }
            RecordingRowView.drawn = []
            let scene = Scene(rows)
            let table = scene.table
            XCTAssertEqual(RecordingRowView.drawn, [])
            let rowView = try! XCTUnwrap(table.rowView(atRow: 1, makeIfNecessary: false) as? RecordingRowView)
            XCTAssertNil(rowView.headlessCanvas, "a row that draws nothing has no canvas")

            table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
            XCTAssertTrue(rowView.isSelected)
            scene.settle()
            XCTAssertEqual(RecordingRowView.drawn, [1], "the subclass's drawSelection, for the selected row only")
            XCTAssertNotNil(rowView.headlessCanvas)

            // The selection has emphasis while the table has the keyboard in
            // the key window.
            XCTAssertFalse(rowView.isEmphasized)
            scene.window.makeFirstResponder(table)
            XCTAssertTrue(rowView.isEmphasized)
            XCTAssertEqual(rowView.interiorBackgroundStyle, .emphasized)
            XCTAssertEqual((rowView.view(atColumn: 0) as? NSTableCellView)?.backgroundStyle, .emphasized)
            scene.window.makeFirstResponder(nil)
            XCTAssertFalse(rowView.isEmphasized)
            XCTAssertEqual((rowView.view(atColumn: 0) as? NSTableCellView)?.backgroundStyle, .normal)

            // Its neighbours know.
            XCTAssertEqual(table.rowView(atRow: 0, makeIfNecessary: false)?.isNextRowSelected, true)
            XCTAssertEqual(table.rowView(atRow: 2, makeIfNecessary: false)?.isPreviousRowSelected, true)
            table.deselectAll(nil)
            XCTAssertFalse(rowView.isSelected)
        }
    }

    func testACellsLabelShowsTheTextColourOfItsRowAndItsAppearance() {
        onMainActor {
            let scene = Scene(Rows(count: 3))
            let table = scene.table
            let field = try! XCTUnwrap((table.view(atColumn: 0, row: 1, makeIfNecessary: false) as? NSTableCellView)?.textField)
            @MainActor func shown() -> PlatformColor? { (field._shownElement as? HeadlessTextElement)?.runs.first?.color }
            // The system is light; the label's colour is the control text
            // colour, black at 85%.
            XCTAssertEqual(shown(), PlatformColor(red: 0, green: 0, blue: 0, alpha: 0.85))
            // In a dark view it is the dark appearance's.
            scene.scroll.appearance = NSAppearance(named: .darkAqua)
            XCTAssertEqual(shown(), PlatformColor(red: 1, green: 1, blue: 1, alpha: 0.85))
            // On a selected row that has the keyboard it is the colour for
            // text on selected content; without the keyboard, its own again.
            table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
            scene.window.makeFirstResponder(table)
            XCTAssertEqual(shown(), PlatformColor(red: 1, green: 1, blue: 1, alpha: 1))
            scene.window.makeFirstResponder(nil)
            XCTAssertEqual(shown(), PlatformColor(red: 1, green: 1, blue: 1, alpha: 0.85))
            // A colour of the app's own stays.
            scene.window.makeFirstResponder(table)
            field.textColor = .red
            XCTAssertEqual(shown(), PlatformColor(red: 1, green: 0, blue: 0, alpha: 1))
        }
    }

    func testRowViewsAreOnTheWindowsPixels() {
        onMainActor {
            let platform = installHeadlessPlatform()
            platform.screens = [ScreenInfo(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                                           workArea: CGRect(x: 0, y: 0, width: 1920, height: 1040), scale: 1.5, isPrimary: true)]
            let window = makeShownWindow()
            XCTAssertEqual(window.backingScaleFactor, 1.5)
            let rows = Rows(count: 6)
            let table = NSTableView()
            table.style = .plain
            table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name")))
            table.dataSource = rows
            table.delegate = rows
            let scroll = NSScrollView(frame: rect(0, 0, 300, 128))
            scroll.documentView = table
            window.contentView?.addSubview(scroll)
            window.displayIfNeeded()
            // Rows of 17 points and 2 of spacing are 28.5 pixels high: their
            // views are 28 or 29, edge to edge, so that what they draw meets.
            XCTAssertEqual(table.rect(ofRow: 1), rect(0, 19, 300, 19), "the row's own rectangle is in points")
            var edge: CGFloat = 0
            for row in 0..<5 {
                let frame = try! XCTUnwrap(table.rowView(atRow: row, makeIfNecessary: false)).frame
                XCTAssertEqual(frame.minY, edge, accuracy: 0.0001, "row \(row) starts where the one above ends")
                XCTAssertEqual((frame.minY * 1.5).rounded(), frame.minY * 1.5, accuracy: 0.001)
                XCTAssertEqual((frame.maxY * 1.5).rounded(), frame.maxY * 1.5, accuracy: 0.001)
                XCTAssertEqual(frame.height, 19, accuracy: 0.5)
                edge = frame.maxY
            }
        }
    }

    func testTheBackgroundIsDrawnOverWhatIsInView() {
        onMainActor {
            let scene = Scene(Rows(count: 1000))
            let table = scene.table
            table.backgroundColor = .blue
            table.gridStyleMask = [.solidVerticalGridLineMask, .solidHorizontalGridLineMask]
            scene.scroll.contentView.scroll(to: NSPoint(x: 0, y: 400))
            scene.settle()
            XCTAssertNil(table.headlessCanvas, "the table itself draws nothing: no canvas as long as its rows")
            let background = try! XCTUnwrap(table.subviews.first)
            XCTAssertEqual(background.frame, rect(0, 400, 300, 100))
            XCTAssertEqual(background.headlessCanvas?.canvasSize, CGSize(width: 300, height: 100))
            // The row views draw their separators.
            XCTAssertNotNil(table.rowView(atRow: 20, makeIfNecessary: false)?.headlessCanvas)
            // Rows that alternate have the alternate colour on every other.
            table.usesAlternatingRowBackgroundColors = true
            XCTAssertTrue(table.rowView(atRow: 21, makeIfNecessary: false)?.backgroundColor === NSColor.alternatingContentBackgroundColors[1])
            XCTAssertTrue(table.rowView(atRow: 20, makeIfNecessary: false)?.backgroundColor === NSColor.clear)
        }
    }

    // MARK: The header

    private func texts(_ view: NSView) -> [String] {
        MainActor.assumeIsolated {
            (view.headlessCanvas?.commands ?? []).compactMap { command -> String? in
                if case .text(let runs, _, _) = command { return runs.map(\.text).joined() }
                return nil
            }
        }
    }

    func testTheHeaderShowsTheTitlesAndResizesAndMovesColumns() {
        onMainActor {
            let scene = Scene(Rows(count: 3))
            let (table, headless) = (scene.table, scene.window.headless)
            let header = try! XCTUnwrap(table.headerView)
            XCTAssertEqual(texts(header), ["Name", "Size"])
            XCTAssertEqual(header.headerRect(ofColumn: 1), rect(103, 0, 63, 28))
            XCTAssertEqual(header.column(at: NSPoint(x: 110, y: 5)), 1)
            XCTAssertEqual(header.column(at: NSPoint(x: 200, y: 5)), -1)

            // Dragging a column's trailing edge resizes it.
            var resized: [String] = []
            let observer = NotificationCenter.default.addObserver(forName: NSTableView.columnDidResizeNotification, object: table,
                                                                  queue: nil) { note in
                let column = note.userInfo?["NSTableColumn"] as? NSTableColumn
                let old = note.userInfo?["NSOldWidth"] as? CGFloat
                MainActor.assumeIsolated { resized.append("\(column?.identifier.rawValue ?? "?") from \(old ?? -1)") }
            }
            defer { NotificationCenter.default.removeObserver(observer) }
            let edge = scene.content(NSPoint(x: 103, y: 14), in: header)
            headless.userDrags(from: edge, through: [CGPoint(x: edge.x + 20, y: edge.y)])
            XCTAssertEqual(table.tableColumns[0].width, 120)
            XCTAssertEqual(resized, ["name from 100.0"])
            XCTAssertEqual(table.rect(ofColumn: 1).minX, 123)
            scene.settle()
            XCTAssertEqual((table.view(atColumn: 1, row: 0, makeIfNecessary: false))?.frame.minX, 124.5, "the cells follow")
            // No narrower than the column's least width.
            headless.userDrags(from: CGPoint(x: edge.x + 20, y: edge.y), through: [CGPoint(x: edge.x - 200, y: edge.y)])
            XCTAssertEqual(table.tableColumns[0].width, 10)
            table.tableColumns[0].width = 100
            scene.settle()

            // Dragging a header onto another moves the column.
            let name = scene.content(NSPoint(x: 50, y: 14), in: header)
            headless.userDrags(from: name, through: [CGPoint(x: name.x + 30, y: name.y), CGPoint(x: name.x + 90, y: name.y)])
            XCTAssertEqual(table.tableColumns.map(\.identifier.rawValue), ["size", "name"])
            scene.settle()
            XCTAssertEqual(texts(header), ["Size", "Name"])
            XCTAssertEqual((table.view(atColumn: 0, row: 1, makeIfNecessary: false) as? NSTableCellView)?.textField?.stringValue, "1 KB")
            table.moveColumn(1, toColumn: 0)
            table.allowsColumnReordering = false
            headless.userDrags(from: name, through: [CGPoint(x: name.x + 90, y: name.y)])
            XCTAssertEqual(table.tableColumns.map(\.identifier.rawValue), ["name", "size"])
        }
    }

    func testAClickOnAHeaderSortsOrSelectsTheColumn() {
        onMainActor {
            let scene = Scene(Rows(count: 3))
            let (table, rows) = (scene.table, scene.rows)
            let header = try! XCTUnwrap(table.headerView)
            let name = scene.content(NSPoint(x: 50, y: 14), in: header)
            let size = scene.content(NSPoint(x: 120, y: 14), in: header)

            // A column with a prototype sorts: first one way, then the other.
            let prototype = NSSortDescriptor(keyPath: \Rows.rowCountCalls, ascending: true)
            table.tableColumns[0].sortDescriptorPrototype = prototype
            scene.window.headless.userClick(at: name)
            XCTAssertEqual(table.sortDescriptors.count, 1)
            XCTAssertEqual(table.sortDescriptors.first?.ascending, true)
            XCTAssertEqual(rows.sortChanges, 1)
            XCTAssertTrue(table.highlightedTableColumn === table.tableColumns[0])
            scene.window.headless.userClick(at: name)
            XCTAssertEqual(table.sortDescriptors.first?.ascending, false)
            XCTAssertEqual(rows.sortChanges, 2)

            // Without one it selects the column, in a table that allows it.
            scene.window.headless.userClick(at: size)
            XCTAssertEqual(table.selectedColumn, -1)
            table.allowsColumnSelection = true
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            scene.window.headless.userClick(at: size)
            XCTAssertEqual(table.selectedColumnIndexes, IndexSet(integer: 1))
            XCTAssertEqual(scene.selection, [], "rows and columns are not selected together")
            XCTAssertTrue(table.isColumnSelected(1))
            table.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
            XCTAssertEqual(table.numberOfSelectedColumns, 0)
        }
    }

    func testTheHeadersMenuShowsAndHidesTheColumnsTheDelegateAllows() {
        onMainActor {
            final class Chooser: NSObject, NSTableViewDataSource, NSTableViewDelegate {
                var changed: [String] = []
                func numberOfRows(in tableView: NSTableView) -> Int { 1 }
                func tableView(_ tableView: NSTableView, userCanChangeVisibilityOf column: NSTableColumn) -> Bool {
                    column.identifier.rawValue == "size"
                }
                func tableView(_ tableView: NSTableView, userDidChangeVisibilityOf columns: [NSTableColumn]) {
                    changed += columns.map(\.identifier.rawValue)
                }
            }
            let scene = Scene(Rows(count: 1))
            let header = try! XCTUnwrap(scene.table.headerView)
            let click = try! XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                          windowNumber: scene.window.windowNumber, context: nil, eventNumber: 0,
                                                          clickCount: 1, pressure: 1))
            XCTAssertNil(header.menu(for: click), "a delegate that lets no column change has no menu")

            let chooser = Chooser()
            scene.table.dataSource = chooser
            scene.table.delegate = chooser
            let menu = try! XCTUnwrap(header.menu(for: click))
            XCTAssertEqual(menu.items.map(\.title), ["Size"])
            XCTAssertEqual(menu.items[0].state, .on)
            menu.performActionForItem(at: 0)
            XCTAssertTrue(scene.table.tableColumns[1].isHidden)
            XCTAssertEqual(chooser.changed, ["size"])
            XCTAssertEqual(header.menu(for: click)?.items[0].state, .off)
        }
    }

    // MARK: Dragging

    func testDraggingRowsOut() {
        onMainActor {
            let scene = Scene(Rows(["Bracket", "Hinge", "Plate"]))
            let (table, rows, headless) = (scene.table, scene.rows, scene.window.headless)
            table.allowsMultipleSelection = true
            table.setDraggingSourceOperationMask(.copy, forLocal: false)
            table.setDraggingSourceOperationMask(.move, forLocal: true)

            // Rows the data source does not write are not dragged: the press
            // selects by dragging.
            headless.userDrags(from: scene.point(row: 0), through: [scene.point(row: 1)])
            XCTAssertNil(scene.platform.activeDrag)
            XCTAssertEqual(scene.selection, [0, 1])

            // The pressed row drags, with the rest of the selection.
            rows.draggable = true
            rows.log = []
            headless.userPointerDown(at: scene.point(row: 1))
            headless.userPointerMove(to: CGPoint(x: scene.point(row: 1).x + 5, y: scene.point(row: 1).y))
            guard let drag = scene.platform.activeDrag else { return XCTFail("no drag began") }
            XCTAssertEqual(drag.items.map(\.type), ["public.utf8-plain-text"])
            XCTAssertEqual(String(data: drag.items[0].data, encoding: .utf8), "Bracket", "the platform has each type once")
            XCTAssertEqual(NSPasteboard(name: .drag).pasteboardItems?.compactMap { $0.string(forType: .string) }, ["Bracket", "Hinge"])
            XCTAssertEqual(drag.allowed, [.copy, .move])
            XCTAssertTrue(drag.source === table.headless)
            XCTAssertEqual(rows.log, ["drag [0, 1]"])
            XCTAssertEqual(scene.selection, [0, 1], "the drag left the selection alone")
            drag.cancel()
            headless.userPointerUp(at: scene.point(row: 1))
            XCTAssertEqual(rows.log, ["drag [0, 1]", "dragEnded 0"])
            XCTAssertEqual(scene.selection, [0, 1], "no release follows a drag")

            // A row that is not selected drags alone, and is selected.
            headless.userPointerDown(at: scene.point(row: 2))
            headless.userPointerMove(to: CGPoint(x: scene.point(row: 2).x + 5, y: scene.point(row: 2).y))
            XCTAssertEqual(String(data: scene.platform.activeDrag?.items.first?.data ?? Data(), encoding: .utf8), "Plate")
            XCTAssertEqual(scene.selection, [2])
            scene.platform.activeDrag?.cancel()
            headless.userPointerUp(at: scene.point(row: 2))
        }
    }

    func testDropsOnRowsAndBetweenThem() {
        onMainActor {
            let scene = Scene(Rows(["Bracket", "Hinge", "Plate"]))
            let (table, rows) = (scene.table, scene.rows)
            table.registerForDraggedTypes([.string])
            rows.dropAnswer = .copy
            rows.log = []
            let text = DataItem(type: "public.utf8-plain-text", data: Data("Washer".utf8))
            @MainActor func drag(to point: NSPoint) -> HeadlessDragSession {
                scene.window.headless.userBeginsDrag(items: [text], allowed: [.copy], at: scene.content(point))
            }

            // The middle of a row is the row; its edges are the gaps.
            var session = drag(to: NSPoint(x: 30, y: 30))
            XCTAssertEqual(session.operation, [.copy])
            XCTAssertEqual(rows.log, ["validate 1 on"])
            XCTAssertEqual(table.rowView(atRow: 1, makeIfNecessary: false)?.isTargetForDropOperation, true)
            XCTAssertEqual(table.rowView(atRow: 0, makeIfNecessary: false)?.isTargetForDropOperation, false)
            session.move(to: scene.content(NSPoint(x: 30, y: 22)))
            XCTAssertEqual(rows.log.last, "validate 1 above")
            XCTAssertEqual(table.rowView(atRow: 1, makeIfNecessary: false)?.isTargetForDropOperation, false)
            let line = try! XCTUnwrap(table.subviews.last as? _NSTableDropIndicatorView)
            XCTAssertEqual(line.frame, rect(0, 16, 300, 8), "a line between rows 0 and 1")
            session.move(to: scene.content(NSPoint(x: 30, y: 38)))
            XCTAssertEqual(rows.log.last, "validate 2 above")
            session.move(to: scene.content(NSPoint(x: 30, y: 90)))
            XCTAssertEqual(rows.log.last, "validate 3 above", "below the rows: after the last")
            XCTAssertEqual(line.frame, rect(0, 56, 300, 8))
            // The drop goes to the data source with the target.
            XCTAssertEqual(session.drop(at: scene.content(NSPoint(x: 30, y: 30))), [.copy])
            XCTAssertEqual(Array(rows.log.suffix(2)), ["validate 1 on", "accept 1 on Washer"])
            XCTAssertEqual(table.rowView(atRow: 1, makeIfNecessary: false)?.isTargetForDropOperation, false)
            XCTAssertFalse(table.subviews.contains { $0 is _NSTableDropIndicatorView })

            // The data source may move the target: here onto the table.
            rows.retarget = (-1, .on)
            session = drag(to: NSPoint(x: 30, y: 30))
            let outline = try! XCTUnwrap(table.subviews.last as? _NSTableDropIndicatorView)
            XCTAssertTrue(outline.outlinesTable)
            XCTAssertEqual(outline.frame, rect(0, 0, 300, 100))
            XCTAssertEqual(session.drop(), [.copy])
            XCTAssertEqual(rows.log.last, "accept -1 on Washer")

            // A refused drag marks nothing, and leaving unmarks.
            rows.retarget = nil
            rows.dropAnswer = []
            session = drag(to: NSPoint(x: 30, y: 30))
            XCTAssertEqual(session.operation, [])
            XCTAssertEqual(table.rowView(atRow: 1, makeIfNecessary: false)?.isTargetForDropOperation, false)
            rows.dropAnswer = .copy
            session.move(to: scene.content(NSPoint(x: 30, y: 30)))
            XCTAssertEqual(table.rowView(atRow: 1, makeIfNecessary: false)?.isTargetForDropOperation, true)
            session.cancel()
            XCTAssertEqual(table.rowView(atRow: 1, makeIfNecessary: false)?.isTargetForDropOperation, false)
        }
    }

    func testADragFromTheTableDropsOnItWithTheTableAsItsSource() {
        onMainActor {
            let scene = Scene(Rows(["Bracket", "Hinge", "Plate"]))
            let (table, rows, headless) = (scene.table, scene.rows, scene.window.headless)
            table.registerForDraggedTypes([.string])
            rows.draggable = true
            rows.dropAnswer = .move
            headless.userPointerDown(at: scene.point(row: 0))
            headless.userPointerMove(to: CGPoint(x: scene.point(row: 0).x + 5, y: scene.point(row: 0).y))
            guard let drag = scene.platform.activeDrag else { return XCTFail("no drag began") }
            rows.log = []
            XCTAssertEqual(drag.drop(at: scene.point(row: 2)), [.move])
            XCTAssertEqual(rows.log, ["validate 2 on", "accept 2 on Bracket from the table", "dragEnded \(NSDragOperation.move.rawValue)"])
            headless.userPointerUp(at: scene.point(row: 2))
        }
    }

    // MARK: Editing

    func testEditingACellsTextField() {
        onMainActor {
            let scene = Scene(Rows(["Bracket", "Hinge", "Plate"]))
            let (table, rows, window) = (scene.table, scene.rows, scene.window)
            window.makeFirstResponder(table)
            table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
            let field = try! XCTUnwrap((table.view(atColumn: 0, row: 1, makeIfNecessary: true) as? NSTableCellView)?.textField)
            XCTAssertEqual(table.editedRow, -1)

            // A label is not the click's: the row is. Made editable and
            // first responder, the field is edited by its field editor.
            XCTAssertFalse(table.validateProposedFirstResponder(field, for: nil))
            field.isEditable = true
            XCTAssertTrue(table.validateProposedFirstResponder(field, for: nil))
            field.isSelectable = true
            XCTAssertTrue(window.makeFirstResponder(field))
            let editor = try! XCTUnwrap(field.currentEditor())
            XCTAssertTrue(window.firstResponder === editor)
            editor.selectedRange = NSRange(location: 0, length: 2)
            XCTAssertEqual(table.editedRow, 1)
            XCTAssertEqual(table.editedColumn, 0)
            XCTAssertTrue(table.rowView(atRow: 1, makeIfNecessary: false)?.isEmphasized == true, "the table's own field has the keyboard")

            // Return ends the editing, and the table takes the keyboard back.
            let platformField = try! XCTUnwrap(field._field as? HeadlessField)
            platformField.userTypes("Latch")
            rows.log = []
            platformField.userPressesKey(VirtualKey.enter, characters: "\r")
            XCTAssertEqual(rows.log, ["endEditing Latchnge"])
            XCTAssertTrue(window.firstResponder === table)
            XCTAssertEqual(table.editedRow, -1)

            // Escape, when the delegate answers it by handing the keyboard
            // to the table, ends it too.
            XCTAssertTrue(window.makeFirstResponder(field))
            rows.cancelsWith = { window.makeFirstResponder(table) }
            rows.log = []
            (field._field as? HeadlessField)?.userPressesKey(VirtualKey.escape)
            XCTAssertEqual(rows.log, ["endEditing Latchnge"])
            XCTAssertTrue(window.firstResponder === table)

            // A click on another row ends it, and selects the row.
            XCTAssertTrue(window.makeFirstResponder(field))
            rows.log = []
            scene.click(row: 2)
            XCTAssertEqual(rows.log, ["endEditing Latchnge", "selection [2]"])
            XCTAssertTrue(window.firstResponder === table)

            // Reloading under the editing ends it: the table has the keyboard.
            XCTAssertTrue(window.makeFirstResponder(field))
            rows.log = []
            table.reloadData()
            XCTAssertEqual(rows.log.first, "endEditing Latchnge")
            XCTAssertTrue(window.firstResponder === table)

            // editColumn starts it by program.
            scene.settle()
            let again = try! XCTUnwrap((table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? NSTableCellView)?.textField)
            again.isEditable = true
            table.editColumn(0, row: 0, with: nil, select: true)
            XCTAssertEqual(table.editedRow, 0)
            XCTAssertEqual(again.currentEditor()?.selectedRange, NSRange(location: 0, length: 7))
        }
    }

    // MARK: Accessibility

    func testTheTableIsAListOfRowsToAssistiveTechnology() {
        onMainActor {
            let scene = Scene(Rows(["Bracket", "Hinge", "Plate"]))
            let table = scene.table
            table.setAccessibilityLabel("Parts")
            XCTAssertEqual(table.accessibilityRole(), .table)
            XCTAssertEqual(table.headless.accessibility.role, .list)
            XCTAssertEqual(table.headless.accessibility.label, "Parts")
            XCTAssertEqual(table.accessibilityRowCount(), 3)
            XCTAssertEqual(table.accessibilityColumns().map(\.title), ["Name", "Size"])

            let rows = table.accessibilityRows()
            XCTAssertEqual(rows.count, 3)
            let row = rows[1]
            XCTAssertEqual(row.accessibilityRole(), .row)
            XCTAssertEqual(row.accessibilityIndex(), 1)
            XCTAssertEqual(row.accessibilityLabel(), "Hinge, 1 KB")
            XCTAssertEqual((row.view(atColumn: 0) as? NSTableCellView)?.accessibilityRole(), .cell)
            XCTAssertEqual(row.headless.accessibility.role, .listItem)
            XCTAssertEqual(row.headless.accessibility.label, "Hinge, 1 KB")
            XCTAssertFalse(row.headless.accessibility.isSelected)
            XCTAssertTrue(row.headless.accessibility.hasAction)

            // Its action selects the row.
            XCTAssertTrue(row.headless.userActivatesAccessibility())
            XCTAssertEqual(scene.selection, [1])
            XCTAssertTrue(row.isAccessibilitySelected())
            XCTAssertTrue(row.headless.accessibility.isSelected)
            XCTAssertEqual(table.accessibilitySelectedRows().map { $0.accessibilityIndex() }, [1])
            table.setAccessibilitySelectedRows([rows[2]])
            XCTAssertEqual(scene.selection, [2])
            XCTAssertFalse(row.headless.accessibility.isSelected)
        }
    }

    // MARK: Keys

    func testTheFunctionKeyConstants() {
        XCTAssertEqual(NSUpArrowFunctionKey, 0xF700)
        XCTAssertEqual(NSDownArrowFunctionKey, 0xF701)
        XCTAssertEqual(NSF1FunctionKey, 0xF704)
        XCTAssertEqual(NSF35FunctionKey, 0xF726)
        XCTAssertEqual(NSDeleteFunctionKey, 0xF728)
        XCTAssertEqual(NSPageDownFunctionKey, 0xF72D)
        XCTAssertEqual(NSModeSwitchFunctionKey, 0xF747)
        XCTAssertEqual(String(UnicodeScalar(NSDownArrowFunctionKey)!), "\u{F701}")
        let down = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                    characters: "\u{F701}", charactersIgnoringModifiers: "\u{F701}", isARepeat: false, keyCode: 125)
        XCTAssertEqual(down?.specialKey, .downArrow)
        let letter = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                      characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0)
        XCTAssertNil(letter?.specialKey)
        XCTAssertEqual(NSEvent.SpecialKey.carriageReturn.rawValue, 13)
    }
}
