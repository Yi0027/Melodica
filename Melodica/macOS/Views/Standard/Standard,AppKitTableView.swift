//
//  Standard,AppKitTableView.swift
//  NSTableView subclass supporting multi-row right-click context menus.
//

#if os(macOS)
import AppKit

/// Custom `NSTableView` that builds a right-click context menu for the entire active row selection.
final class AppKitTableView: NSTableView {

    /// Closure returning an `NSMenu` (or nil) for the given set of selected row indices.
    var menuForRows: ((IndexSet) -> NSMenu?)?

    override func mouseDown(with event: NSEvent) {
        if !event.modifierFlags.contains(.shift),
           !event.modifierFlags.contains(.command),
           event.clickCount < 2 {
            let point = convert(event.locationInWindow, from: nil)
            let clickedRow = self.row(at: point)
            if clickedRow >= 0 && !selectedRowIndexes.contains(clickedRow) {
                let canSelect = delegate?.tableView?(self, shouldSelectRow: clickedRow) ?? true
                if canSelect {
                    selectRowIndexes(IndexSet(integer: clickedRow), byExtendingSelection: false)
                    if let next = window?.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]),
                       next.type == .leftMouseDragged {
                        super.mouseDown(with: event)
                    }
                    return
                }
            }
        }
        super.mouseDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let row = self.row(at: point)
        guard row >= 0 else { return nil }

        // Right-clicking an unselected row selects only that row.
        // Right-clicking an already selected row preserves the current multi-selection.
        if !selectedRowIndexes.contains(row) {
            selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        return menuForRows?(selectedRowIndexes)
    }
}

#endif
