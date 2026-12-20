//
//  Standard,QueueDragSupport.swift
//  Generic NSTableViewDiffableDataSource subclass with pasteboard row drag support on macOS.
//

#if os(macOS)
import AppKit

/// Diffable table view data source that provides a custom `pasteboardWriter` for dragged rows.
final class DragAwareDiffableDataSource<
    SectionIdentifierType: Hashable,
    ItemIdentifierType: Hashable
>: NSTableViewDiffableDataSource<SectionIdentifierType, ItemIdentifierType> {

    var pasteboardWriter: ((ItemIdentifierType) -> NSPasteboardWriting?)?

    deinit {
        // DO NOT DELETE. Empty deinit is required to work around a Swift 5 Release compiler crash
        // in the EarlyPerfInliner pass for synthesized generic subclass destructors of NSTableViewDiffableDataSource.
    }

    nonisolated override init(
        tableView: NSTableView,
        cellProvider: @escaping NSTableViewDiffableDataSource<SectionIdentifierType, ItemIdentifierType>.CellProvider
    ) {
        super.init(tableView: tableView, cellProvider: cellProvider)
    }

    @objc(tableView:pasteboardWriterForRow:)
    func tableView(_ tableView: NSTableView,
                   pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard let id = itemIdentifier(forRow: row) else { return nil }
        return pasteboardWriter?(id)
    }
}

#endif
