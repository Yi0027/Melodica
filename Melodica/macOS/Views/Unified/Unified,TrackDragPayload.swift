//
//  Unified,TrackDragPayload.swift
//  Pasteboard and UTType definitions and UUID payload encoder/decoder for dragging tracks between views.
//

#if os(macOS)
import AppKit
import UniformTypeIdentifiers

extension NSPasteboard.PasteboardType {
    /// Pasteboard type for track drag-and-drop operations across AppKit tables and SwiftUI `.onDrop`.
    static let melodicaTrackIDs = NSPasteboard.PasteboardType("com.melodica.track-ids")
}

extension UTType {
    /// Dynamic `UTType` matching `NSPasteboard.PasteboardType.melodicaTrackIDs` for SwiftUI `.onDrop(of:)`.
    static let melodicaTrackIDs = UTType("com.melodica.track-ids")
        ?? UTType.data
}

/// Encodes and decodes comma-separated UUID lists for dragging tracks between library tables, the queue, and the scan window.
nonisolated enum TrackDragPayload {
    nonisolated static func encode(_ ids: [UUID]) -> String {
        ids.map(\.uuidString).joined(separator: ",")
    }

    static func decode(_ string: String) -> [UUID] {
        string.split(separator: ",").compactMap { UUID(uuidString: String($0)) }
    }
}

#endif
