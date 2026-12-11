import ShimSupport

// The data source and delegate of a table view.
//
// Every requirement is optional in Apple's protocols and has a default
// here, which does what the table does when the method is absent. The table
// messages them as a window messages its delegate
// (Runtime/DelegateMessages.swift), so an object's `responds(to:)` and
// `forwardingTarget(for:)` count. Where the table works differently when a
// method is absent (rows all of one height, a row view of the table's own
// making), it asks the Objective-C runtime first whether the object is
// known not to have the method (`_objcOptional`).

/// Supplies a table view's rows, takes the user's edits and sorting, and
/// decides what the rows carry when dragged and what may be dropped on them.
@preconcurrency @MainActor public protocol NSTableViewDataSource: NSObjectProtocol {
    func numberOfRows(in tableView: NSTableView) -> Int
    func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any?
    func tableView(_ tableView: NSTableView, setObjectValue object: Any?, for tableColumn: NSTableColumn?, row: Int)
    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor])
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)?
    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint,
                   forRowIndexes rowIndexes: IndexSet)
    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint,
                   operation: NSDragOperation)
    func tableView(_ tableView: NSTableView, updateDraggingItemsForDrag draggingInfo: any NSDraggingInfo)
    func tableView(_ tableView: NSTableView, writeRowsWith rowIndexes: IndexSet, to pboard: NSPasteboard) -> Bool
    func tableView(_ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation
    func tableView(_ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool
}

extension NSTableViewDataSource {
    public func numberOfRows(in tableView: NSTableView) -> Int { 0 }
    public func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any? { nil }
    public func tableView(_ tableView: NSTableView, setObjectValue object: Any?, for tableColumn: NSTableColumn?, row: Int) {}
    public func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {}
    public func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? { nil }
    public func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint,
                          forRowIndexes rowIndexes: IndexSet) {}
    public func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint,
                          operation: NSDragOperation) {}
    public func tableView(_ tableView: NSTableView, updateDraggingItemsForDrag draggingInfo: any NSDraggingInfo) {}
    public func tableView(_ tableView: NSTableView, writeRowsWith rowIndexes: IndexSet, to pboard: NSPasteboard) -> Bool { false }
    public func tableView(_ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int,
                          proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation { [] }
    public func tableView(_ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int,
                          dropOperation: NSTableView.DropOperation) -> Bool { false }
}

/// Supplies a table view's cell and row views, decides what may be selected
/// and how high rows are, and hears of what the user does.
@preconcurrency @MainActor public protocol NSTableViewDelegate: NSControlTextEditingDelegate {
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView?
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView?
    func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int)
    func tableView(_ tableView: NSTableView, didRemove rowView: NSTableRowView, forRow row: Int)
    func tableView(_ tableView: NSTableView, willDisplayCell cell: Any, for tableColumn: NSTableColumn?, row: Int)
    func tableView(_ tableView: NSTableView, shouldEdit tableColumn: NSTableColumn?, row: Int) -> Bool
    func tableView(_ tableView: NSTableView, toolTipFor cell: NSCell, rect: NSRectPointer, tableColumn: NSTableColumn?,
                   row: Int, mouseLocation: NSPoint) -> String
    func tableView(_ tableView: NSTableView, shouldShowCellExpansionFor tableColumn: NSTableColumn?, row: Int) -> Bool
    func tableView(_ tableView: NSTableView, shouldTrackCell cell: NSCell, for tableColumn: NSTableColumn?, row: Int) -> Bool
    func tableView(_ tableView: NSTableView, dataCellFor tableColumn: NSTableColumn?, row: Int) -> NSCell?
    func selectionShouldChange(in tableView: NSTableView) -> Bool
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool
    func tableView(_ tableView: NSTableView, selectionIndexesForProposedSelection proposedSelectionIndexes: IndexSet) -> IndexSet
    func tableView(_ tableView: NSTableView, shouldSelect tableColumn: NSTableColumn?) -> Bool
    func tableView(_ tableView: NSTableView, mouseDownInHeaderOf tableColumn: NSTableColumn)
    func tableView(_ tableView: NSTableView, didClick tableColumn: NSTableColumn)
    func tableView(_ tableView: NSTableView, didDrag tableColumn: NSTableColumn)
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat
    func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String?
    func tableView(_ tableView: NSTableView, nextTypeSelectMatchFromRow startRow: Int, toRow endRow: Int,
                   for searchString: String) -> Int
    func tableView(_ tableView: NSTableView, shouldTypeSelectFor event: NSEvent, withCurrentSearch searchString: String?) -> Bool
    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool
    func tableView(_ tableView: NSTableView, sizeToFitWidthOfColumn column: Int) -> CGFloat
    func tableView(_ tableView: NSTableView, shouldReorderColumn columnIndex: Int, toColumn newColumnIndex: Int) -> Bool
    func tableView(_ tableView: NSTableView, rowActionsForRow row: Int, edge: NSTableView.RowActionEdge) -> [NSTableViewRowAction]
    func tableView(_ tableView: NSTableView, userCanChangeVisibilityOf column: NSTableColumn) -> Bool
    func tableView(_ tableView: NSTableView, userDidChangeVisibilityOf columns: [NSTableColumn])
    func tableViewSelectionDidChange(_ notification: Notification)
    func tableViewColumnDidMove(_ notification: Notification)
    func tableViewColumnDidResize(_ notification: Notification)
    func tableViewSelectionIsChanging(_ notification: Notification)
}

extension NSTableViewDelegate {
    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? { nil }
    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { nil }
    public func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {}
    public func tableView(_ tableView: NSTableView, didRemove rowView: NSTableRowView, forRow row: Int) {}
    public func tableView(_ tableView: NSTableView, willDisplayCell cell: Any, for tableColumn: NSTableColumn?, row: Int) {}
    public func tableView(_ tableView: NSTableView, shouldEdit tableColumn: NSTableColumn?, row: Int) -> Bool { true }
    public func tableView(_ tableView: NSTableView, toolTipFor cell: NSCell, rect: NSRectPointer, tableColumn: NSTableColumn?,
                          row: Int, mouseLocation: NSPoint) -> String { "" }
    public func tableView(_ tableView: NSTableView, shouldShowCellExpansionFor tableColumn: NSTableColumn?, row: Int) -> Bool { false }
    public func tableView(_ tableView: NSTableView, shouldTrackCell cell: NSCell, for tableColumn: NSTableColumn?, row: Int) -> Bool { true }
    public func tableView(_ tableView: NSTableView, dataCellFor tableColumn: NSTableColumn?, row: Int) -> NSCell? { nil }
    public func selectionShouldChange(in tableView: NSTableView) -> Bool { true }
    public func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { true }
    public func tableView(_ tableView: NSTableView, selectionIndexesForProposedSelection proposedSelectionIndexes: IndexSet) -> IndexSet {
        proposedSelectionIndexes
    }
    public func tableView(_ tableView: NSTableView, shouldSelect tableColumn: NSTableColumn?) -> Bool { true }
    public func tableView(_ tableView: NSTableView, mouseDownInHeaderOf tableColumn: NSTableColumn) {}
    public func tableView(_ tableView: NSTableView, didClick tableColumn: NSTableColumn) {}
    public func tableView(_ tableView: NSTableView, didDrag tableColumn: NSTableColumn) {}
    public func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { tableView.rowHeight }
    public func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
        tableView._defaultTypeSelectString(column: tableColumn, row: row)
    }
    public func tableView(_ tableView: NSTableView, nextTypeSelectMatchFromRow startRow: Int, toRow endRow: Int,
                          for searchString: String) -> Int {
        tableView._defaultTypeSelectMatch(from: startRow, to: endRow, for: searchString)
    }
    public func tableView(_ tableView: NSTableView, shouldTypeSelectFor event: NSEvent, withCurrentSearch searchString: String?) -> Bool { true }
    public func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { false }
    public func tableView(_ tableView: NSTableView, sizeToFitWidthOfColumn column: Int) -> CGFloat {
        tableView._defaultFittingWidth(ofColumn: column)
    }
    public func tableView(_ tableView: NSTableView, shouldReorderColumn columnIndex: Int, toColumn newColumnIndex: Int) -> Bool { true }
    public func tableView(_ tableView: NSTableView, rowActionsForRow row: Int, edge: NSTableView.RowActionEdge) -> [NSTableViewRowAction] { [] }
    public func tableView(_ tableView: NSTableView, userCanChangeVisibilityOf column: NSTableColumn) -> Bool { false }
    public func tableView(_ tableView: NSTableView, userDidChangeVisibilityOf columns: [NSTableColumn]) {}
    public func tableViewSelectionDidChange(_ notification: Notification) {}
    public func tableViewColumnDidMove(_ notification: Notification) {}
    public func tableViewColumnDidResize(_ notification: Notification) {}
    public func tableViewSelectionIsChanging(_ notification: Notification) {}
}

/// An action a row offers when the user swipes it sideways. The platform has
/// no such swipe, so a table never shows one; the type is here for the
/// delegate method that returns them.
@preconcurrency @MainActor open class NSTableViewRowAction: NSObject {
    public enum Style: Int, Sendable {
        case regular = 0
        case destructive = 1
    }

    public convenience init(style: Style, title: String, handler: @escaping (NSTableViewRowAction, Int) -> Void) {
        self.init()
        self.style = style
        self.title = title
        _handler = handler
    }

    open private(set) var style: Style = .regular
    open var title: String = ""
    open var backgroundColor: NSColor?
    open var image: NSImage?
    var _handler: ((NSTableViewRowAction, Int) -> Void)?
}

/// The selectors the table's messages to its data source and delegate are
/// sent under, as `objc-lower` derives them from the Swift names.
enum _NSTableSelector {
    static let numberOfRows: Selector = "numberOfRowsIn:"
    static let objectValue: Selector = "tableView:objectValueFor:row:"
    static let sortDescriptorsDidChange: Selector = "tableView:sortDescriptorsDidChange:"
    static let pasteboardWriter: Selector = "tableView:pasteboardWriterForRow:"
    static let sessionWillBegin: Selector = "tableView:draggingSession:willBeginAt:forRowIndexes:"
    static let sessionEnded: Selector = "tableView:draggingSession:endedAt:operation:"
    static let updateDraggingItems: Selector = "tableView:updateDraggingItemsForDrag:"
    static let validateDrop: Selector = "tableView:validateDrop:proposedRow:proposedDropOperation:"
    static let acceptDrop: Selector = "tableView:acceptDrop:row:dropOperation:"

    static let viewFor: Selector = "tableView:viewFor:row:"
    static let rowViewForRow: Selector = "tableView:rowViewForRow:"
    static let didAdd: Selector = "tableView:didAdd:forRow:"
    static let didRemove: Selector = "tableView:didRemove:forRow:"
    static let selectionShouldChange: Selector = "selectionShouldChangeIn:"
    static let shouldSelectRow: Selector = "tableView:shouldSelectRow:"
    static let selectionIndexes: Selector = "tableView:selectionIndexesForProposedSelection:"
    static let shouldSelectColumn: Selector = "tableView:shouldSelect:"
    static let mouseDownInHeader: Selector = "tableView:mouseDownInHeaderOf:"
    static let didClick: Selector = "tableView:didClick:"
    static let didDrag: Selector = "tableView:didDrag:"
    static let heightOfRow: Selector = "tableView:heightOfRow:"
    static let typeSelectString: Selector = "tableView:typeSelectStringFor:row:"
    static let nextTypeSelectMatch: Selector = "tableView:nextTypeSelectMatchFromRow:toRow:for:"
    static let shouldTypeSelect: Selector = "tableView:shouldTypeSelectFor:withCurrentSearch:"
    static let isGroupRow: Selector = "tableView:isGroupRow:"
    static let sizeToFitWidth: Selector = "tableView:sizeToFitWidthOfColumn:"
    static let shouldReorderColumn: Selector = "tableView:shouldReorderColumn:toColumn:"
    static let userCanChangeVisibility: Selector = "tableView:userCanChangeVisibilityOf:"
    static let userDidChangeVisibility: Selector = "tableView:userDidChangeVisibilityOf:"
}
