import ShimSupport

// The data source and delegate of an outline view. As with a table's
// (NSTableViewProtocols.swift), every requirement is optional in Apple's
// protocols and has a default here.

/// The child index that means a drop on an item itself, not among its
/// children.
public let NSOutlineViewDropOnItemIndex = -1

/// Supplies an outline view's items, level by level, and decides what the
/// items carry when dragged and what may be dropped among them.
@preconcurrency @MainActor public protocol NSOutlineViewDataSource: NSObjectProtocol {
    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int
    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool
    func outlineView(_ outlineView: NSOutlineView, objectValueFor tableColumn: NSTableColumn?, byItem item: Any?) -> Any?
    func outlineView(_ outlineView: NSOutlineView, setObjectValue object: Any?, for tableColumn: NSTableColumn?, byItem item: Any?)
    func outlineView(_ outlineView: NSOutlineView, itemForPersistentObject object: Any) -> Any?
    func outlineView(_ outlineView: NSOutlineView, persistentObjectForItem item: Any?) -> Any?
    func outlineView(_ outlineView: NSOutlineView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor])
    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)?
    func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint,
                     forItems draggedItems: [Any])
    func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint,
                     operation: NSDragOperation)
    func outlineView(_ outlineView: NSOutlineView, writeItems items: [Any], to pasteboard: NSPasteboard) -> Bool
    func outlineView(_ outlineView: NSOutlineView, updateDraggingItemsForDrag draggingInfo: any NSDraggingInfo)
    func outlineView(_ outlineView: NSOutlineView, validateDrop info: any NSDraggingInfo, proposedItem item: Any?,
                     proposedChildIndex index: Int) -> NSDragOperation
    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: any NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool
}

extension NSOutlineViewDataSource {
    public func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { 0 }
    public func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        fatalError("WinSwiftUI: an outline view's data source says an item has children but has no outlineView(_:child:ofItem:)")
    }
    public func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { false }
    public func outlineView(_ outlineView: NSOutlineView, objectValueFor tableColumn: NSTableColumn?, byItem item: Any?) -> Any? { nil }
    public func outlineView(_ outlineView: NSOutlineView, setObjectValue object: Any?, for tableColumn: NSTableColumn?, byItem item: Any?) {}
    public func outlineView(_ outlineView: NSOutlineView, itemForPersistentObject object: Any) -> Any? { nil }
    public func outlineView(_ outlineView: NSOutlineView, persistentObjectForItem item: Any?) -> Any? { nil }
    public func outlineView(_ outlineView: NSOutlineView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {}
    public func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? { nil }
    public func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint,
                            forItems draggedItems: [Any]) {}
    public func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint,
                            operation: NSDragOperation) {}
    public func outlineView(_ outlineView: NSOutlineView, writeItems items: [Any], to pasteboard: NSPasteboard) -> Bool { false }
    public func outlineView(_ outlineView: NSOutlineView, updateDraggingItemsForDrag draggingInfo: any NSDraggingInfo) {}
    public func outlineView(_ outlineView: NSOutlineView, validateDrop info: any NSDraggingInfo, proposedItem item: Any?,
                            proposedChildIndex index: Int) -> NSDragOperation { [] }
    public func outlineView(_ outlineView: NSOutlineView, acceptDrop info: any NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool { false }
}

/// Supplies an outline view's cell and row views, decides what may be
/// selected, expanded and collapsed, and hears of what the user does.
@preconcurrency @MainActor public protocol NSOutlineViewDelegate: NSControlTextEditingDelegate {
    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView?
    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView?
    func outlineView(_ outlineView: NSOutlineView, didAdd rowView: NSTableRowView, forRow row: Int)
    func outlineView(_ outlineView: NSOutlineView, didRemove rowView: NSTableRowView, forRow row: Int)
    func outlineView(_ outlineView: NSOutlineView, willDisplayCell cell: Any, for tableColumn: NSTableColumn?, item: Any)
    func outlineView(_ outlineView: NSOutlineView, shouldEdit tableColumn: NSTableColumn?, item: Any) -> Bool
    func selectionShouldChange(in outlineView: NSOutlineView) -> Bool
    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool
    func outlineView(_ outlineView: NSOutlineView, selectionIndexesForProposedSelection proposedSelectionIndexes: IndexSet) -> IndexSet
    func outlineView(_ outlineView: NSOutlineView, shouldSelect tableColumn: NSTableColumn?) -> Bool
    func outlineView(_ outlineView: NSOutlineView, mouseDownInHeaderOf tableColumn: NSTableColumn)
    func outlineView(_ outlineView: NSOutlineView, didClick tableColumn: NSTableColumn)
    func outlineView(_ outlineView: NSOutlineView, didDrag tableColumn: NSTableColumn)
    func outlineView(_ outlineView: NSOutlineView, toolTipFor cell: NSCell, rect: NSRectPointer, tableColumn: NSTableColumn?,
                     item: Any, mouseLocation: NSPoint) -> String
    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat
    func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any) -> String?
    func outlineView(_ outlineView: NSOutlineView, nextTypeSelectMatchFromItem startItem: Any, toItem endItem: Any,
                     for searchString: String) -> Any?
    func outlineView(_ outlineView: NSOutlineView, shouldTypeSelectFor event: NSEvent, withCurrentSearch searchString: String?) -> Bool
    func outlineView(_ outlineView: NSOutlineView, shouldShowCellExpansionFor tableColumn: NSTableColumn?, item: Any) -> Bool
    func outlineView(_ outlineView: NSOutlineView, shouldTrackCell cell: NSCell, for tableColumn: NSTableColumn?, item: Any) -> Bool
    func outlineView(_ outlineView: NSOutlineView, dataCellFor tableColumn: NSTableColumn?, item: Any) -> NSCell?
    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool
    func outlineView(_ outlineView: NSOutlineView, shouldExpandItem item: Any) -> Bool
    func outlineView(_ outlineView: NSOutlineView, shouldCollapseItem item: Any) -> Bool
    func outlineView(_ outlineView: NSOutlineView, willDisplayOutlineCell cell: Any, for tableColumn: NSTableColumn?, item: Any)
    func outlineView(_ outlineView: NSOutlineView, sizeToFitWidthOfColumn column: Int) -> CGFloat
    func outlineView(_ outlineView: NSOutlineView, shouldReorderColumn columnIndex: Int, toColumn newColumnIndex: Int) -> Bool
    func outlineView(_ outlineView: NSOutlineView, shouldShowOutlineCellForItem item: Any) -> Bool
    func outlineView(_ outlineView: NSOutlineView, userCanChangeVisibilityOf column: NSTableColumn) -> Bool
    func outlineView(_ outlineView: NSOutlineView, userDidChangeVisibilityOf columns: [NSTableColumn])
    func outlineViewSelectionDidChange(_ notification: Notification)
    func outlineViewColumnDidMove(_ notification: Notification)
    func outlineViewColumnDidResize(_ notification: Notification)
    func outlineViewSelectionIsChanging(_ notification: Notification)
    func outlineViewItemWillExpand(_ notification: Notification)
    func outlineViewItemDidExpand(_ notification: Notification)
    func outlineViewItemWillCollapse(_ notification: Notification)
    func outlineViewItemDidCollapse(_ notification: Notification)
}

extension NSOutlineViewDelegate {
    public func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? { nil }
    public func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? { nil }
    public func outlineView(_ outlineView: NSOutlineView, didAdd rowView: NSTableRowView, forRow row: Int) {}
    public func outlineView(_ outlineView: NSOutlineView, didRemove rowView: NSTableRowView, forRow row: Int) {}
    public func outlineView(_ outlineView: NSOutlineView, willDisplayCell cell: Any, for tableColumn: NSTableColumn?, item: Any) {}
    public func outlineView(_ outlineView: NSOutlineView, shouldEdit tableColumn: NSTableColumn?, item: Any) -> Bool { true }
    public func selectionShouldChange(in outlineView: NSOutlineView) -> Bool { true }
    public func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool { true }
    public func outlineView(_ outlineView: NSOutlineView, selectionIndexesForProposedSelection proposedSelectionIndexes: IndexSet) -> IndexSet {
        proposedSelectionIndexes
    }
    public func outlineView(_ outlineView: NSOutlineView, shouldSelect tableColumn: NSTableColumn?) -> Bool { true }
    public func outlineView(_ outlineView: NSOutlineView, mouseDownInHeaderOf tableColumn: NSTableColumn) {}
    public func outlineView(_ outlineView: NSOutlineView, didClick tableColumn: NSTableColumn) {}
    public func outlineView(_ outlineView: NSOutlineView, didDrag tableColumn: NSTableColumn) {}
    public func outlineView(_ outlineView: NSOutlineView, toolTipFor cell: NSCell, rect: NSRectPointer, tableColumn: NSTableColumn?,
                            item: Any, mouseLocation: NSPoint) -> String { "" }
    public func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat { outlineView.rowHeight }
    public func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any) -> String? {
        outlineView._defaultTypeSelectString(column: tableColumn, row: outlineView.row(forItem: item))
    }
    public func outlineView(_ outlineView: NSOutlineView, nextTypeSelectMatchFromItem startItem: Any, toItem endItem: Any,
                            for searchString: String) -> Any? {
        let row = outlineView._defaultTypeSelectMatch(from: outlineView.row(forItem: startItem), to: outlineView.row(forItem: endItem),
                                                      for: searchString)
        return row >= 0 ? outlineView.item(atRow: row) : nil
    }
    public func outlineView(_ outlineView: NSOutlineView, shouldTypeSelectFor event: NSEvent, withCurrentSearch searchString: String?) -> Bool { true }
    public func outlineView(_ outlineView: NSOutlineView, shouldShowCellExpansionFor tableColumn: NSTableColumn?, item: Any) -> Bool { false }
    public func outlineView(_ outlineView: NSOutlineView, shouldTrackCell cell: NSCell, for tableColumn: NSTableColumn?, item: Any) -> Bool { true }
    public func outlineView(_ outlineView: NSOutlineView, dataCellFor tableColumn: NSTableColumn?, item: Any) -> NSCell? { nil }
    public func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool { false }
    public func outlineView(_ outlineView: NSOutlineView, shouldExpandItem item: Any) -> Bool { true }
    public func outlineView(_ outlineView: NSOutlineView, shouldCollapseItem item: Any) -> Bool { true }
    public func outlineView(_ outlineView: NSOutlineView, willDisplayOutlineCell cell: Any, for tableColumn: NSTableColumn?, item: Any) {}
    public func outlineView(_ outlineView: NSOutlineView, sizeToFitWidthOfColumn column: Int) -> CGFloat {
        outlineView._defaultFittingWidth(ofColumn: column)
    }
    public func outlineView(_ outlineView: NSOutlineView, shouldReorderColumn columnIndex: Int, toColumn newColumnIndex: Int) -> Bool { true }
    public func outlineView(_ outlineView: NSOutlineView, shouldShowOutlineCellForItem item: Any) -> Bool { true }
    public func outlineView(_ outlineView: NSOutlineView, userCanChangeVisibilityOf column: NSTableColumn) -> Bool { false }
    public func outlineView(_ outlineView: NSOutlineView, userDidChangeVisibilityOf columns: [NSTableColumn]) {}
    public func outlineViewSelectionDidChange(_ notification: Notification) {}
    public func outlineViewColumnDidMove(_ notification: Notification) {}
    public func outlineViewColumnDidResize(_ notification: Notification) {}
    public func outlineViewSelectionIsChanging(_ notification: Notification) {}
    public func outlineViewItemWillExpand(_ notification: Notification) {}
    public func outlineViewItemDidExpand(_ notification: Notification) {}
    public func outlineViewItemWillCollapse(_ notification: Notification) {}
    public func outlineViewItemDidCollapse(_ notification: Notification) {}
}

/// The selectors the outline's messages to its data source and delegate
/// are sent under, as `objc-lower` derives them from the Swift names.
enum _NSOutlineSelector {
    static let numberOfChildren: Selector = "outlineView:numberOfChildrenOfItem:"
    static let child: Selector = "outlineView:child:ofItem:"
    static let isItemExpandable: Selector = "outlineView:isItemExpandable:"
    static let objectValue: Selector = "outlineView:objectValueFor:byItem:"
    static let sortDescriptorsDidChange: Selector = "outlineView:sortDescriptorsDidChange:"
    static let pasteboardWriter: Selector = "outlineView:pasteboardWriterForItem:"
    static let sessionWillBegin: Selector = "outlineView:draggingSession:willBeginAt:forItems:"
    static let sessionEnded: Selector = "outlineView:draggingSession:endedAt:operation:"
    static let updateDraggingItems: Selector = "outlineView:updateDraggingItemsForDrag:"
    static let validateDrop: Selector = "outlineView:validateDrop:proposedItem:proposedChildIndex:"
    static let acceptDrop: Selector = "outlineView:acceptDrop:item:childIndex:"

    static let viewFor: Selector = "outlineView:viewFor:item:"
    static let rowViewForItem: Selector = "outlineView:rowViewForItem:"
    static let didAdd: Selector = "outlineView:didAdd:forRow:"
    static let didRemove: Selector = "outlineView:didRemove:forRow:"
    static let selectionShouldChange: Selector = "selectionShouldChangeIn:"
    static let shouldSelectItem: Selector = "outlineView:shouldSelectItem:"
    static let selectionIndexes: Selector = "outlineView:selectionIndexesForProposedSelection:"
    static let shouldSelectColumn: Selector = "outlineView:shouldSelect:"
    static let mouseDownInHeader: Selector = "outlineView:mouseDownInHeaderOf:"
    static let didClick: Selector = "outlineView:didClick:"
    static let didDrag: Selector = "outlineView:didDrag:"
    static let heightOfRow: Selector = "outlineView:heightOfRowByItem:"
    static let typeSelectString: Selector = "outlineView:typeSelectStringFor:item:"
    static let nextTypeSelectMatch: Selector = "outlineView:nextTypeSelectMatchFromItem:toItem:for:"
    static let shouldTypeSelect: Selector = "outlineView:shouldTypeSelectFor:withCurrentSearch:"
    static let isGroupItem: Selector = "outlineView:isGroupItem:"
    static let shouldExpandItem: Selector = "outlineView:shouldExpandItem:"
    static let shouldCollapseItem: Selector = "outlineView:shouldCollapseItem:"
    static let sizeToFitWidth: Selector = "outlineView:sizeToFitWidthOfColumn:"
    static let shouldReorderColumn: Selector = "outlineView:shouldReorderColumn:toColumn:"
    static let shouldShowOutlineCell: Selector = "outlineView:shouldShowOutlineCellForItem:"
    static let userCanChangeVisibility: Selector = "outlineView:userCanChangeVisibilityOf:"
    static let userDidChangeVisibility: Selector = "outlineView:userDidChangeVisibilityOf:"
}
