@testable import WSUAppKit
import WSUObjectiveC
import WSUPlatform
import XCTest

/// An outline's item: an object, known by identity.
private final class Node: NSObject {
    let name: String
    var children: [Node]
    let isFolder: Bool

    init(_ name: String, _ children: [Node]? = nil) {
        self.name = name
        self.children = children ?? []
        isFolder = children != nil
    }
}

/// An outline's data source and delegate over a tree of nodes, which records
/// what the outline asks and tells it.
///
///     Datasheets
///         Motors
///             Stepper.pdf
///         Driver.pdf
///     Notes.md
///     Parts
///         Bolt.step
@MainActor
private final class Tree: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
    let stepper = Node("Stepper.pdf")
    let driver = Node("Driver.pdf")
    let notes = Node("Notes.md")
    let bolt = Node("Bolt.step")
    lazy var motors = Node("Motors", [stepper])
    lazy var datasheets = Node("Datasheets", [motors, driver])
    lazy var parts = Node("Parts", [bolt])
    lazy var top: [Node] = [datasheets, notes, parts]

    var log: [String] = []
    var childCountCalls = 0
    var refusesToExpand: Set<String> = []
    var draggable = false
    var dropAnswer: NSDragOperation = []
    /// Where a validated drop is moved to, if anywhere.
    var retarget: (item: Node?, index: Int)?
    weak var outline: NSOutlineView?

    private func children(of item: Any?) -> [Node] { (item as? Node)?.children ?? top }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        childCountCalls += 1
        return children(of: item).count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { children(of: item)[index] }
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { (item as? Node)?.isFolder == true }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let tableColumn, let node = item as? Node else { return nil }
        let cell = outlineView.makeView(withIdentifier: tableColumn.identifier, owner: self) as? NSTableCellView ?? {
            let cell = NSTableCellView()
            cell.identifier = tableColumn.identifier
            let field = NSTextField(labelWithString: "")
            cell.addSubview(field)
            cell.textField = field
            return cell
        }()
        cell.textField?.stringValue = tableColumn.identifier.rawValue == "name" ? node.name : "--"
        return cell
    }

    func outlineView(_ outlineView: NSOutlineView, shouldExpandItem item: Any) -> Bool {
        !refusesToExpand.contains((item as? Node)?.name ?? "")
    }

    private func note(_ what: String, _ notification: Notification) {
        let node = notification.userInfo?["NSObject"] as? Node
        log.append("\(what) \(node?.name ?? "?") rows \(outline?.numberOfRows ?? -1)")
    }

    func outlineViewItemWillExpand(_ notification: Notification) { note("willExpand", notification) }
    func outlineViewItemDidExpand(_ notification: Notification) { note("didExpand", notification) }
    func outlineViewItemWillCollapse(_ notification: Notification) { note("willCollapse", notification) }
    func outlineViewItemDidCollapse(_ notification: Notification) { note("didCollapse", notification) }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        let outline = notification.object as! NSOutlineView
        log.append("selection \(outline.selectedRowIndexes.map { (outline.item(atRow: $0) as? Node)?.name ?? "?" })")
    }

    // Dragging.

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
        guard draggable, let node = item as? Node else { return nil }
        let written = NSPasteboardItem()
        written.setString(node.name, forType: .string)
        return written
    }

    func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint,
                     forItems draggedItems: [Any]) {
        log.append("drag \(draggedItems.compactMap { ($0 as? Node)?.name })")
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: any NSDraggingInfo, proposedItem item: Any?,
                     proposedChildIndex index: Int) -> NSDragOperation {
        log.append("validate \((item as? Node)?.name ?? "nil") \(index)")
        if let retarget { outlineView.setDropItem(retarget.item, dropChildIndex: retarget.index) }
        return dropAnswer
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: any NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        let fromOutline = (info.draggingSource as? NSOutlineView) === outlineView
        let text = info.draggingPasteboard.string(forType: .string) ?? ""
        log.append("accept \((item as? Node)?.name ?? "nil") \(index) \(text)\(fromOutline ? " from the outline" : "")")
        return true
    }
}

/// An outline in a scroll view in a shown window, laid out as the table
/// tests' table is: 100 points of rows show, each row 20 points down from
/// the last; the style is plain. Two columns, "name" 150 wide, which is the
/// outline column, and "size" 60.
@MainActor
private final class OutlineScene {
    let platform: HeadlessPlatform
    let window: NSWindow
    let scroll: NSScrollView
    let outline: NSOutlineView
    let tree = Tree()

    init() {
        platform = installHeadlessPlatform()
        window = makeShownWindow()
        outline = NSOutlineView()
        outline.style = .plain
        outline.rowHeight = 18
        outline.columnAutoresizingStyle = .noColumnAutoresizing
        outline.autoresizesOutlineColumn = false
        for (identifier, width) in [("name", 150), ("size", 60)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier))
            column.title = identifier.capitalized
            column.width = CGFloat(width)
            outline.addTableColumn(column)
        }
        outline.outlineTableColumn = outline.tableColumns[0]
        tree.outline = outline
        outline.dataSource = tree
        outline.delegate = tree
        scroll = NSScrollView(frame: rect(0, 0, 300, 128))
        scroll.drawsBackground = false
        scroll.documentView = outline
        window.contentView?.addSubview(scroll)
        settle()
    }

    func settle() {
        window.displayIfNeeded()
        platform.runPostedWork()
        window.displayIfNeeded()
    }

    /// A point of the outline in the platform's content coordinates.
    func content(_ point: NSPoint) -> CGPoint {
        let inWindow = outline.convert(point, to: nil)
        return CGPoint(x: inWindow.x, y: 300 - inWindow.y)
    }

    func point(row: Int, x: CGFloat = 100) -> CGPoint {
        content(NSPoint(x: x, y: outline.rect(ofRow: row).midY))
    }

    /// The names of the rows, top to bottom.
    var names: [String] {
        (0..<outline.numberOfRows).map { (outline.item(atRow: $0) as? Node)?.name ?? "?" }
    }

    var selected: [String] {
        outline.selectedRowIndexes.map { (outline.item(atRow: $0) as? Node)?.name ?? "?" }
    }
}

final class OutlineViewTests: XCTestCase {
    // MARK: Items

    func testItemsAreLoadedLazilyAndKnownByIdentity() {
        onMainActor {
            installHeadlessPlatform()
            let outline = NSOutlineView()
            let tree = Tree()
            outline.dataSource = tree
            outline.reloadData()
            XCTAssertEqual(tree.childCountCalls, 0, "nothing is asked until rows are needed")

            // The top level is loaded when rows are asked about, and only it.
            XCTAssertEqual(outline.numberOfRows, 3)
            XCTAssertEqual(tree.childCountCalls, 1)
            XCTAssertTrue(outline.item(atRow: 0) as AnyObject === tree.datasheets)
            XCTAssertEqual(outline.row(forItem: tree.parts), 2)
            XCTAssertEqual(outline.row(forItem: tree.motors), -1, "inside an item that is not expanded")
            XCTAssertEqual(outline.row(forItem: nil), -1)
            XCTAssertNil(outline.item(atRow: 3))
            XCTAssertTrue(outline.isExpandable(tree.datasheets))
            XCTAssertFalse(outline.isExpandable(tree.notes))
            XCTAssertFalse(outline.isItemExpanded(tree.datasheets))

            // An item the outline has not been given cannot expand.
            outline.expandItem(tree.motors)
            XCTAssertFalse(outline.isItemExpanded(tree.motors))
            XCTAssertEqual(outline.numberOfRows, 3)
            // Nor can one with no children to show.
            outline.expandItem(tree.notes)
            XCTAssertFalse(outline.isItemExpanded(tree.notes))

            // Expanding asks for the children, level by level.
            outline.expandItem(tree.datasheets)
            XCTAssertTrue(outline.isItemExpanded(tree.datasheets))
            XCTAssertEqual(outline.numberOfRows, 5)
            XCTAssertEqual(outline.row(forItem: tree.motors), 1)
            XCTAssertEqual(outline.row(forItem: tree.notes), 3)
            outline.expandItem(tree.motors)
            XCTAssertEqual(outline.numberOfRows, 6)
            XCTAssertEqual((0..<6).map { outline.level(forRow: $0) }, [0, 1, 2, 1, 0, 0])
            XCTAssertEqual(outline.level(forItem: tree.stepper), 2)
            XCTAssertEqual(outline.level(forRow: 6), -1)
            XCTAssertTrue(outline.parent(forItem: tree.stepper) as AnyObject === tree.motors)
            XCTAssertNil(outline.parent(forItem: tree.datasheets))
            XCTAssertEqual(outline.childIndex(forItem: tree.driver), 1)
            XCTAssertEqual(outline.numberOfChildren(ofItem: nil), 3)
            XCTAssertEqual(outline.numberOfChildren(ofItem: tree.datasheets), 2)
            XCTAssertTrue(outline.child(1, ofItem: tree.datasheets) as AnyObject === tree.driver)

            // A collapsed item's children leave; what was expanded inside it
            // is expanded again when it is.
            outline.collapseItem(tree.datasheets)
            XCTAssertEqual(outline.numberOfRows, 3)
            XCTAssertEqual(outline.row(forItem: tree.stepper), -1)
            XCTAssertTrue(outline.isItemExpanded(tree.motors))
            outline.expandItem(tree.datasheets)
            XCTAssertEqual(outline.numberOfRows, 6)
            // Collapsing with the children collapses them first.
            outline.collapseItem(tree.datasheets, collapseChildren: true)
            XCTAssertFalse(outline.isItemExpanded(tree.motors))
            // And expanding with them expands all.
            outline.expandItem(nil, expandChildren: true)
            XCTAssertEqual(outline.numberOfRows, 7)

            // Reloading keeps what is expanded, by item.
            tree.datasheets.children.removeLast()
            outline.reloadData()
            XCTAssertEqual(outline.numberOfRows, 6)
            XCTAssertTrue(outline.isItemExpanded(tree.motors))
            XCTAssertEqual(outline.row(forItem: tree.driver), -1)
        }
    }

    func testAFolderIsRevealedAfterReloadingAsLADDoes() {
        onMainActor {
            installHeadlessPlatform()
            let outline = NSOutlineView()
            let tree = Tree()
            outline.dataSource = tree
            outline.reloadData()
            // "The outline loads its rows lazily; a folder it has not loaded
            // yet cannot expand."
            _ = outline.numberOfRows
            for folder in [tree.datasheets, tree.motors] { outline.expandItem(folder) }
            let row = outline.row(forItem: tree.stepper)
            XCTAssertEqual(row, 2)
            outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            outline.scrollRowToVisible(row)
            XCTAssertEqual(outline.selectedRowIndexes, IndexSet(integer: 2))

            // What is expanded and selected is put back after a reload, as
            // LAD's pane does on every change of its library.
            let expanded = [tree.datasheets, tree.motors, tree.parts].filter { outline.isItemExpanded($0) }
            XCTAssertEqual(expanded.map(\.name), ["Datasheets", "Motors"])
            outline.reloadData()
            for folder in expanded { outline.expandItem(folder) }
            XCTAssertEqual(outline.numberOfRows, 6)
            XCTAssertEqual(outline.selectedRowIndexes, IndexSet(integer: 2), "the selection followed its item")
        }
    }

    func testTheSelectionFollowsItsItems() {
        onMainActor {
            let scene = OutlineScene()
            let (outline, tree) = (scene.outline, scene.tree)
            outline.allowsMultipleSelection = true
            outline.expandItem(nil, expandChildren: true)
            XCTAssertEqual(scene.names, ["Datasheets", "Motors", "Stepper.pdf", "Driver.pdf", "Notes.md", "Parts", "Bolt.step"])
            outline.selectRowIndexes(IndexSet([4, 6]), byExtendingSelection: false)
            tree.log = []

            // Rows move; the items stay selected, with no word of a change.
            outline.collapseItem(tree.motors)
            XCTAssertEqual(scene.selected, ["Notes.md", "Bolt.step"])
            XCTAssertEqual(outline.selectedRowIndexes, IndexSet([3, 5]))
            XCTAssertEqual(tree.log.filter { $0.hasPrefix("selection") }, [])
            // Collapsing over a selected item selects the collapsed one.
            outline.collapseItem(tree.parts)
            XCTAssertEqual(scene.selected, ["Notes.md", "Parts"])
            XCTAssertEqual(tree.log.filter { $0.hasPrefix("selection") }, ["selection [\"Notes.md\", \"Parts\"]"])

            // Across a reload too, wherever the items land.
            tree.top.insert(Node("Archive", []), at: 0)
            outline.reloadData()
            XCTAssertEqual(scene.selected, ["Notes.md", "Parts"])
            XCTAssertEqual(outline.selectedRowIndexes, IndexSet([4, 5]))
            XCTAssertEqual(tree.log.filter { $0.hasPrefix("selection") }.count, 1, "the same items: no word of a change")
            // An item that is gone is no longer selected.
            tree.top.removeAll { $0 === tree.notes }
            outline.reloadData()
            XCTAssertEqual(scene.selected, ["Parts"])

            // The outline's own notification, and its delegate's method.
            var posted = 0
            let observer = NotificationCenter.default.addObserver(forName: NSOutlineView.selectionDidChangeNotification,
                                                                  object: outline, queue: nil) { _ in
                MainActor.assumeIsolated { posted += 1 }
            }
            defer { NotificationCenter.default.removeObserver(observer) }
            outline.deselectAll(nil)
            XCTAssertEqual(posted, 1)
            XCTAssertEqual(tree.log.last, "selection []")
        }
    }

    func testTheDataSourceTellsOfItemsThatComeGoAndMove() {
        onMainActor {
            let scene = OutlineScene()
            let (outline, tree) = (scene.outline, scene.tree)
            outline.expandItem(tree.datasheets)
            outline.selectRowIndexes(IndexSet(integer: outline.row(forItem: tree.driver)), byExtendingSelection: false)

            let sheet = Node("Sheet.pdf")
            tree.datasheets.children.insert(sheet, at: 0)
            outline.insertItems(at: IndexSet(integer: 0), inParent: tree.datasheets)
            XCTAssertEqual(scene.names, ["Datasheets", "Sheet.pdf", "Motors", "Driver.pdf", "Notes.md", "Parts"])
            XCTAssertEqual(scene.selected, ["Driver.pdf"])

            tree.datasheets.children.remove(at: 1)
            outline.removeItems(at: IndexSet(integer: 1), inParent: tree.datasheets)
            XCTAssertEqual(scene.names, ["Datasheets", "Sheet.pdf", "Driver.pdf", "Notes.md", "Parts"])

            // To another parent, which is not expanded: it leaves the view.
            tree.datasheets.children.removeAll { $0 === tree.driver }
            tree.parts.children.append(tree.driver)
            outline.moveItem(at: 1, inParent: tree.datasheets, to: 1, inParent: tree.parts)
            XCTAssertEqual(scene.names, ["Datasheets", "Sheet.pdf", "Notes.md", "Parts"])
            XCTAssertEqual(scene.selected, [])
            outline.expandItem(tree.parts)
            XCTAssertEqual(scene.names, ["Datasheets", "Sheet.pdf", "Notes.md", "Parts", "Bolt.step", "Driver.pdf"])

            // Among the top level.
            tree.top.swapAt(0, 2)
            outline.moveItem(at: 0, inParent: nil, to: 2, inParent: nil)
            XCTAssertEqual(scene.names, ["Parts", "Bolt.step", "Driver.pdf", "Notes.md", "Datasheets", "Sheet.pdf"])

            // An item that stops being a folder is reloaded as one that is not.
            tree.parts.children = []
            outline.reloadItem(tree.parts, reloadChildren: true)
            XCTAssertEqual(scene.names, ["Parts", "Notes.md", "Datasheets", "Sheet.pdf"])
        }
    }

    func testTheDelegateIsAskedAndTold() {
        onMainActor {
            let scene = OutlineScene()
            let (outline, tree) = (scene.outline, scene.tree)
            var posted: [String] = []
            let names = [NSOutlineView.itemWillExpandNotification, NSOutlineView.itemDidExpandNotification,
                         NSOutlineView.itemWillCollapseNotification, NSOutlineView.itemDidCollapseNotification]
            let observers = names.map { name in
                NotificationCenter.default.addObserver(forName: name, object: outline, queue: nil) { note in
                    let text = note.name.rawValue
                    MainActor.assumeIsolated { posted.append(text) }
                }
            }
            defer { observers.forEach { NotificationCenter.default.removeObserver($0) } }

            tree.log = []
            outline.expandItem(tree.datasheets)
            XCTAssertEqual(tree.log, ["willExpand Datasheets rows 3", "didExpand Datasheets rows 5"])
            outline.collapseItem(tree.datasheets)
            XCTAssertEqual(Array(tree.log.suffix(2)), ["willCollapse Datasheets rows 5", "didCollapse Datasheets rows 3"])
            XCTAssertEqual(posted, ["NSOutlineViewItemWillExpandNotification", "NSOutlineViewItemDidExpandNotification",
                                    "NSOutlineViewItemWillCollapseNotification", "NSOutlineViewItemDidCollapseNotification"])

            // The delegate may refuse.
            tree.refusesToExpand = ["Parts"]
            tree.log = []
            outline.expandItem(tree.parts)
            XCTAssertFalse(outline.isItemExpanded(tree.parts))
            XCTAssertEqual(tree.log, [])
            // Collapsing what is not expanded does nothing.
            outline.collapseItem(tree.parts)
            XCTAssertEqual(tree.log, [])
        }
    }

    // MARK: Rows

    func testRowsAreIndentedAndFoldersHaveDisclosureButtons() {
        onMainActor {
            let scene = OutlineScene()
            let (outline, tree, headless) = (scene.outline, scene.tree, scene.window.headless)
            // The outline column's cells start after a disclosure button's
            // place, whether or not the row has one.
            XCTAssertEqual(outline.frameOfOutlineCell(atRow: 0), rect(1.5, 0, 16, 20))
            XCTAssertEqual(outline.frameOfOutlineCell(atRow: 1), .zero, "a note cannot be expanded")
            XCTAssertEqual(outline.frameOfCell(atColumn: 0, row: 0), rect(17.5, 1, 134, 18))
            XCTAssertEqual(outline.frameOfCell(atColumn: 0, row: 1), rect(17.5, 21, 134, 18))
            XCTAssertEqual(outline.frameOfCell(atColumn: 1, row: 0), rect(154.5, 1, 60, 18), "other columns are a table's")
            let folderRow = try! XCTUnwrap(outline.rowView(atRow: 0, makeIfNecessary: false))
            let button = try! XCTUnwrap(folderRow.subviews.first { $0 is NSButton } as? NSButton)
            XCTAssertEqual(button.frame, rect(1.5, 0, 16, 20))
            XCTAssertEqual(button.state, .off)
            XCTAssertFalse(outline.rowView(atRow: 1, makeIfNecessary: false)!.subviews.contains { $0 is NSButton })
            XCTAssertEqual((folderRow.view(atColumn: 0) as? NSTableCellView)?.textField?.stringValue, "Datasheets")

            // A click on the button opens the folder and selects nothing.
            headless.userClick(at: scene.point(row: 0, x: 9))
            XCTAssertEqual(scene.names, ["Datasheets", "Motors", "Driver.pdf", "Notes.md", "Parts"])
            XCTAssertEqual(scene.selected, [])
            scene.settle()
            let opened = try! XCTUnwrap(outline.rowView(atRow: 0, makeIfNecessary: false))
            XCTAssertEqual((opened.subviews.first { $0 is NSButton } as? NSButton)?.state, .on)
            // A level down, a level's indentation further.
            XCTAssertEqual(outline.frameOfOutlineCell(atRow: 1), rect(17.5, 20, 16, 20))
            XCTAssertEqual(outline.frameOfCell(atColumn: 0, row: 1), rect(33.5, 21, 118, 18))
            XCTAssertEqual(outline.view(atColumn: 0, row: 1, makeIfNecessary: false)?.frame, rect(33.5, 1, 118, 18))
            outline.indentationPerLevel = 10
            XCTAssertEqual(outline.frameOfCell(atColumn: 0, row: 1).minX, 27.5)
            outline.indentationPerLevel = 16

            // Another click closes it; with Option everything below opens too.
            headless.userClick(at: scene.point(row: 0, x: 9))
            XCTAssertEqual(scene.names, ["Datasheets", "Notes.md", "Parts"])
            scene.settle()
            headless.userChangesModifiers(to: [.alt])
            headless.userClick(at: scene.point(row: 0, x: 9))
            headless.userChangesModifiers(to: [])
            XCTAssertEqual(scene.names, ["Datasheets", "Motors", "Stepper.pdf", "Driver.pdf", "Notes.md", "Parts"])

            // A click beside the button is the row's.
            scene.settle()
            headless.userClick(at: scene.point(row: 1, x: 100))
            XCTAssertEqual(scene.selected, ["Motors"])
            // The button of a folder the delegate keeps shut stays as it was.
            tree.refusesToExpand = ["Parts"]
            headless.userClick(at: scene.point(row: 5, x: 9))
            XCTAssertFalse(outline.isItemExpanded(tree.parts))
            XCTAssertEqual((outline.rowView(atRow: 5, makeIfNecessary: false)?.subviews.first { $0 is NSButton } as? NSButton)?.state, .off)
        }
    }

    func testTheOutlineColumnGrowsToFitWhatAnExpansionUncovers() {
        onMainActor {
            final class Wide: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
                let child = Node("A name that is much longer than its column")
                lazy var folder = Node("Folder", [child])
                func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { 1 }
                func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { item == nil ? folder : child }
                func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { (item as? Node)?.isFolder == true }
                func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
                    guard tableColumn?.identifier.rawValue == "name" else { return nil }
                    let cell = NSTableCellView()
                    let text = NSTextField(labelWithString: (item as? Node)?.name ?? "")
                    text.translatesAutoresizingMaskIntoConstraints = false
                    cell.addSubview(text)
                    cell.textField = text
                    NSLayoutConstraint.activate([text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                                                 text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
                                                 text.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
                    return cell
                }
            }
            let scene = OutlineScene()
            let wide = Wide()
            scene.outline.dataSource = wide
            scene.outline.delegate = wide
            scene.settle()
            XCTAssertEqual(scene.outline.tableColumns[0].width, 150)
            // An outline that does not resize its column leaves it.
            scene.outline.expandItem(wide.folder)
            scene.settle()
            XCTAssertEqual(scene.outline.tableColumns[0].width, 150)
            scene.outline.collapseItem(wide.folder)
            // One that does makes room for the child's name at its level.
            scene.outline.autoresizesOutlineColumn = true
            scene.outline.expandItem(wide.folder)
            scene.settle()
            let text = try! XCTUnwrap((scene.outline.view(atColumn: 0, row: 1, makeIfNecessary: false) as? NSTableCellView)?.textField)
            XCTAssertGreaterThan(scene.outline.tableColumns[0].width, 150)
            XCTAssertGreaterThanOrEqual(text.frame.width, text.intrinsicContentSize.width, "the name shows whole")
        }
    }

    func testTheArrowKeysOpenAndCloseItems() {
        onMainActor {
            let scene = OutlineScene()
            let (outline, headless) = (scene.outline, scene.window.headless)
            scene.window.makeFirstResponder(outline)
            outline.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            // Right opens; right again goes to the first child.
            XCTAssertTrue(headless.userPressesKey(VirtualKey.right))
            XCTAssertEqual(scene.names.count, 5)
            XCTAssertEqual(scene.selected, ["Datasheets"])
            headless.userPressesKey(VirtualKey.right)
            XCTAssertEqual(scene.selected, ["Motors"])
            // Left on an item that is not open goes to its parent; left
            // again closes that.
            headless.userPressesKey(VirtualKey.left)
            XCTAssertEqual(scene.selected, ["Datasheets"])
            headless.userPressesKey(VirtualKey.left)
            XCTAssertEqual(scene.names.count, 3)
            // With Option everything below opens.
            headless.userPressesKey(VirtualKey.right, modifiers: [.alt])
            XCTAssertEqual(scene.names.count, 6)
            // Down and Up are a table's.
            headless.userPressesKey(VirtualKey.down)
            XCTAssertEqual(scene.selected, ["Motors"])
        }
    }

    // MARK: Dragging

    func testDropsOnItemsAndAmongThem() {
        onMainActor {
            let scene = OutlineScene()
            let (outline, tree) = (scene.outline, scene.tree)
            outline.registerForDraggedTypes([.string])
            tree.dropAnswer = .copy
            tree.log = []
            let text = DataItem(type: "public.utf8-plain-text", data: Data("Washer".utf8))
            let session = scene.window.headless.userBeginsDrag(items: [text], allowed: [.copy], at: scene.content(NSPoint(x: 100, y: 10)))

            // The middle of a row is its item; the edges are places among
            // its parent's children.
            XCTAssertEqual(tree.log, ["validate Datasheets -1"])
            XCTAssertEqual(outline.rowView(atRow: 0, makeIfNecessary: false)?.isTargetForDropOperation, true)
            session.move(to: scene.content(NSPoint(x: 100, y: 22)))
            XCTAssertEqual(tree.log.last, "validate nil 1", "before the second top-level item")
            session.move(to: scene.content(NSPoint(x: 100, y: 58)))
            XCTAssertEqual(tree.log.last, "validate nil 3", "after the last")
            session.move(to: scene.content(NSPoint(x: 100, y: 90)))
            XCTAssertEqual(tree.log.last, "validate nil 3", "below the rows")
            let line = try! XCTUnwrap(outline.subviews.last as? _NSTableDropIndicatorView)
            XCTAssertEqual(line.frame, rect(16, 56, 284, 8), "below the last row, at the top level's indentation")

            // Under an expanded item's row is before its first child.
            outline.expandItem(tree.datasheets)
            scene.settle()
            session.move(to: scene.content(NSPoint(x: 100, y: 18)))
            XCTAssertEqual(tree.log.last, "validate Datasheets 0")
            XCTAssertEqual(line.frame, rect(32, 16, 268, 8), "indented to the children's level")

            // The data source moves the target, as a pane that drops into
            // folders does: onto the folder, or onto the outline as a whole.
            tree.retarget = (tree.datasheets, NSOutlineViewDropOnItemIndex)
            session.move(to: scene.content(NSPoint(x: 100, y: 50)))
            XCTAssertEqual(tree.log.last, "validate Driver.pdf -1")
            XCTAssertEqual(outline.rowView(atRow: 0, makeIfNecessary: false)?.isTargetForDropOperation, true)
            XCTAssertEqual(outline.rowView(atRow: 2, makeIfNecessary: false)?.isTargetForDropOperation, false)
            tree.retarget = (nil, NSOutlineViewDropOnItemIndex)
            session.move(to: scene.content(NSPoint(x: 100, y: 70)))
            let around = try! XCTUnwrap(outline.subviews.last as? _NSTableDropIndicatorView)
            XCTAssertTrue(around.outlinesTable)
            XCTAssertEqual(around.frame, rect(0, 0, 300, 100))
            tree.retarget = (tree.datasheets, 1)
            session.move(to: scene.content(NSPoint(x: 100, y: 50)))
            XCTAssertEqual(around.frame, rect(32, 36, 268, 8), "before Datasheets' second child")

            // The drop reaches the data source with the target it settled on.
            XCTAssertEqual(session.drop(at: scene.content(NSPoint(x: 100, y: 50))), [.copy])
            XCTAssertEqual(tree.log.last, "accept Datasheets 1 Washer")
            XCTAssertFalse(outline.subviews.contains { $0 is _NSTableDropIndicatorView })
        }
    }

    func testDraggingItemsOutAndBackIn() {
        onMainActor {
            let scene = OutlineScene()
            let (outline, tree, headless) = (scene.outline, scene.tree, scene.window.headless)
            outline.registerForDraggedTypes([.string])
            outline.setDraggingSourceOperationMask(.move, forLocal: true)
            outline.setDraggingSourceOperationMask(.copy, forLocal: false)
            tree.draggable = true
            tree.dropAnswer = .move
            tree.log = []

            headless.userPointerDown(at: scene.point(row: 1))
            headless.userPointerMove(to: CGPoint(x: scene.point(row: 1).x, y: scene.point(row: 1).y + 6))
            guard let drag = scene.platform.activeDrag else { return XCTFail("no drag began") }
            XCTAssertEqual(String(data: drag.items[0].data, encoding: .utf8), "Notes.md")
            XCTAssertEqual(drag.allowed, [.copy, .move])
            XCTAssertEqual(tree.log, ["selection [\"Notes.md\"]", "drag [\"Notes.md\"]"])
            // Dropped on a folder of the same outline, the outline is the
            // drag's source.
            XCTAssertEqual(drag.drop(at: scene.point(row: 2)), [.move])
            XCTAssertEqual(tree.log.last, "accept Parts -1 Notes.md from the outline")
            headless.userPointerUp(at: scene.point(row: 2))
        }
    }

    // MARK: Accessibility

    func testTheOutlineIsAListOfRowsThatOpenToAssistiveTechnology() {
        onMainActor {
            let scene = OutlineScene()
            let (outline, tree) = (scene.outline, scene.tree)
            outline.setAccessibilityLabel("Library documents")
            XCTAssertEqual(outline.accessibilityRole(), .outline)
            XCTAssertEqual(outline.headless.accessibility.role, .list)
            XCTAssertEqual(outline.headless.accessibility.label, "Library documents")

            var row = try! XCTUnwrap(outline.rowView(atRow: 0, makeIfNecessary: false))
            XCTAssertEqual(row.accessibilityRole(), .row)
            XCTAssertEqual(row.accessibilityLabel(), "Datasheets, --")
            XCTAssertEqual(row.accessibilityDisclosureLevel(), 0)
            XCTAssertFalse(row.isAccessibilityDisclosed())
            XCTAssertEqual(row.headless.accessibility.role, .listItem)
            XCTAssertEqual(row.headless.accessibility.customActions, ["Expand"])
            XCTAssertEqual(row.headless.accessibility.value, "Level 1")
            XCTAssertEqual(outline.rowView(atRow: 1, makeIfNecessary: false)?.headless.accessibility.customActions, [])

            // The row's disclosure button is a button that opens it.
            let button = try! XCTUnwrap(row.subviews.first { $0 is NSButton })
            XCTAssertEqual(button.headless.accessibility.role, .button)
            XCTAssertEqual(button.headless.accessibility.label, "Expand")
            XCTAssertTrue(button.headless.userActivatesAccessibility())
            XCTAssertTrue(outline.isItemExpanded(tree.datasheets))
            outline.collapseItem(tree.datasheets)
            scene.settle()
            row = try! XCTUnwrap(outline.rowView(atRow: 0, makeIfNecessary: false))

            // The named action opens the row; the row then offers to close.
            XCTAssertTrue(row.headless.userPerformsAccessibilityAction(named: "Expand"))
            XCTAssertTrue(outline.isItemExpanded(tree.datasheets))
            scene.settle()
            row = try! XCTUnwrap(outline.rowView(atRow: 0, makeIfNecessary: false))
            XCTAssertTrue(row.isAccessibilityDisclosed())
            XCTAssertEqual(row.headless.accessibility.customActions, ["Collapse"])
            let child = try! XCTUnwrap(outline.rowView(atRow: 1, makeIfNecessary: false))
            XCTAssertEqual(child.accessibilityDisclosureLevel(), 1)
            XCTAssertEqual(child.headless.accessibility.value, "Level 2")
            // The default action selects.
            XCTAssertTrue(child.headless.userActivatesAccessibility())
            XCTAssertEqual(scene.selected, ["Motors"])
            XCTAssertTrue(child.headless.accessibility.isSelected)
            row.setAccessibilityDisclosed(false)
            XCTAssertFalse(outline.isItemExpanded(tree.datasheets))
        }
    }
}
