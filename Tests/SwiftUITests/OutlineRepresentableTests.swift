import WSUPlatform
import XCTest

@testable import WSUAppKit
@testable import WSUSwiftUI

// An outline view in a scroll view that a representable hands SwiftUI, as a
// Mac app's document browser is built: the outline is laid out to the size
// SwiftUI gives the scroll view, its cells are laid out by their own
// constraints, and clicks reach its rows through the hosting view.

private final class Item: NSObject {
    let name: String
    let children: [Item]
    init(_ name: String, _ children: [Item] = []) {
        self.name = name
        self.children = children
    }
}

private final class OutlineLog {
    var outline: NSOutlineView?
    var selected: [String] = []
}

private struct Browser: NSViewRepresentable {
    let log: OutlineLog

    func makeCoordinator() -> Coordinator { Coordinator(log: log) }

    func makeNSView(context: Context) -> NSScrollView {
        let outline = NSOutlineView()
        for (identifier, width) in [("name", 200), ("size", 60)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier))
            column.title = identifier.capitalized
            column.width = CGFloat(width)
            column.minWidth = 40
            outline.addTableColumn(column)
        }
        outline.outlineTableColumn = outline.tableColumns[0]
        outline.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        outline.style = .fullWidth
        outline.rowHeight = 22
        outline.autoresizesOutlineColumn = false
        outline.dataSource = context.coordinator
        outline.delegate = context.coordinator
        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        log.outline = outline
        return scroll
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
        let log: OutlineLog
        let top = [Item("Datasheets", [Item("Motor.pdf")]), Item("Notes.md")]

        init(log: OutlineLog) { self.log = log }

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            ((item as? Item)?.children ?? top).count
        }

        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            ((item as? Item)?.children ?? top)[index]
        }

        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { !((item as? Item)?.children.isEmpty ?? true) }

        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            guard let tableColumn, let item = item as? Item else { return nil }
            let cell = NSTableCellView()
            cell.identifier = tableColumn.identifier
            let text = NSTextField(labelWithString: tableColumn.identifier.rawValue == "name" ? item.name : "--")
            text.translatesAutoresizingMaskIntoConstraints = false
            text.font = .systemFont(ofSize: 10)
            cell.addSubview(text)
            cell.textField = text
            var leading = text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2)
            if tableColumn.identifier.rawValue == "name" {
                let image = NSImageView()
                image.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(image)
                cell.imageView = image
                NSLayoutConstraint.activate([
                    image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                    image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    image.widthAnchor.constraint(equalToConstant: 16), image.heightAnchor.constraint(equalToConstant: 16),
                ])
                leading = text.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 5)
            }
            NSLayoutConstraint.activate([leading, text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
                                         text.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
            return cell
        }

        func outlineViewSelectionDidChange(_ notification: Notification) {
            guard let outline = notification.object as? NSOutlineView else { return }
            log.selected = outline.selectedRowIndexes.compactMap { (outline.item(atRow: $0) as? Item)?.name }
        }
    }
}

@MainActor
final class OutlineRepresentableTests: XCTestCase {
    func testAnOutlineInARepresentableIsLaidOutAndClicked() throws {
        let application = NSApplication.shared
        application._resetRuntimeState()
        application.delegate = nil
        let platform = HeadlessPlatform()
        platform.characterWidthFactor = 1
        platform.lineHeightFactor = 2
        Platform.install(platform)

        let log = OutlineLog()
        let window = NSWindow(contentRect: NSRect(x: 100, y: 200, width: 400, height: 300),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        let hosting = NSHostingView(rootView: VStack(spacing: 0) {
            Text("Library").frame(height: 40)
            Browser(log: log)
                .overlay { Text("No documents").allowsHitTesting(false) }
        }.font(.system(size: 10)))
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        hosting.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        platform.runPostedWork()
        window.displayIfNeeded()

        // SwiftUI gave the scroll view what the title left; the header is
        // above the clip view, and the outline fills the clip view.
        let outline = try XCTUnwrap(log.outline)
        let scroll = try XCTUnwrap(outline.enclosingScrollView)
        XCTAssertTrue(scroll.superview === hosting)
        XCTAssertEqual(scroll.frame.size, NSSize(width: 400, height: 260))
        XCTAssertEqual(outline.headerView?.frame, NSRect(x: 0, y: 232, width: 400, height: 28))
        XCTAssertEqual(scroll.contentView.frame, NSRect(x: 0, y: 0, width: 400, height: 232))
        XCTAssertEqual(outline.frame, NSRect(x: 0, y: 0, width: 400, height: 232))
        XCTAssertEqual(outline.numberOfRows, 2)
        // The first column takes the width the others leave: 400 less the
        // style's 6 at each end, the other column's 60 and two spacings of 3.
        XCTAssertEqual(outline.tableColumns.map(\.width), [322, 60])

        // The cells are laid out by their constraints: the name after its
        // icon, in the middle of the row, to 2 points short of the cell's end.
        let cell = try XCTUnwrap(outline.view(atColumn: 0, row: 0, makeIfNecessary: false) as? NSTableCellView)
        XCTAssertEqual(cell.frame, NSRect(x: 23.5, y: 1, width: 306, height: 22), "after the disclosure button's 16 points")
        XCTAssertEqual(cell.imageView?.frame, NSRect(x: 2, y: 3, width: 16, height: 16))
        XCTAssertEqual(cell.textField?.frame, NSRect(x: 23, y: 1, width: 281, height: 20))
        XCTAssertEqual(cell.textField?.stringValue, "Datasheets")

        // An overlay that takes no hits lets a click through to the row.
        let headless = window._platformWindow as! HeadlessWindow
        let inWindow = outline.convert(NSPoint(x: 200, y: outline.rect(ofRow: 1).midY), to: nil)
        let hit = try XCTUnwrap(hosting.hitTest(inWindow))
        XCTAssertTrue(hit.isDescendant(of: scroll), "\(hit)")
        headless.userClick(at: CGPoint(x: inWindow.x, y: 300 - inWindow.y))
        XCTAssertEqual(log.selected, ["Notes.md"])
        XCTAssertTrue(window.firstResponder === outline)

        // The window grows: so do the scroll view, the outline and its
        // first column.
        XCTAssertTrue(headless.userResizes(to: CGSize(width: 500, height: 300)))
        window.displayIfNeeded()
        platform.runPostedWork()
        XCTAssertEqual(scroll.frame.width, 500)
        XCTAssertEqual(outline.frame.width, 500)
        XCTAssertEqual(outline.tableColumns.map(\.width), [422, 60])
        XCTAssertEqual(outline.view(atColumn: 0, row: 0, makeIfNecessary: false)?.frame.width, 406)
    }
}
