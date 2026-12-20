//
//  Unified,ScanHostingView.swift
//  NSHostingView subclass handling drag-and-drop of track UUIDs and audio file/folder URLs into the scanner window.
//

#if os(macOS)
import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Root hosting view for the scan window that registers drag types directly on the root view
/// so scrolling and SwiftUI gestures work normally alongside `NSDraggingDestination`.
final class ScanHostingView<Content: View>: NSHostingView<Content> {

    var onDropIDs: (([UUID]) -> Void)?
    var onDropURLs: (([URL]) -> Void)?
    var onTargetedChange: ((Bool) -> Void)?

    /// Backward-compatible alias for `onDropIDs`.
    var onDrop: (([UUID]) -> Void)? {
        get { onDropIDs }
        set { onDropIDs = newValue }
    }

    required init(rootView: Content) {
        super.init(rootView: rootView)
        registerForDraggedTypes([
            .melodicaTrackIDs,
            .fileURL,
            NSPasteboard.PasteboardType("NSFilenamesPboardType")
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let (ids, urls) = extractPayload(sender)
        guard !ids.isEmpty || !urls.isEmpty else { return [] }
        onTargetedChange?(true)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let (ids, urls) = extractPayload(sender)
        return (ids.isEmpty && urls.isEmpty) ? [] : .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        onTargetedChange?(false)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onTargetedChange?(false)
        let (ids, urls) = extractPayload(sender)
        guard !ids.isEmpty || !urls.isEmpty else { return false }
        if !ids.isEmpty {
            onDropIDs?(ids)
        }
        if !urls.isEmpty {
            onDropURLs?(urls)
        }
        return true
    }

    private func extractPayload(_ info: NSDraggingInfo) -> (ids: [UUID], urls: [URL]) {
        var ids: [UUID] = []
        var rawURLs: [URL] = []

        let pb = info.draggingPasteboard

        if let items = pb.pasteboardItems {
            for item in items {
                if let str = item.string(forType: .melodicaTrackIDs) {
                    ids.append(contentsOf: TrackDragPayload.decode(str))
                }
                if let urlStr = item.string(forType: .fileURL), let url = URL(string: urlStr) {
                    rawURLs.append(url)
                } else if let prop = item.propertyList(forType: .fileURL) as? String, let url = URL(string: prop) {
                    rawURLs.append(url)
                }
            }
        }

        if let pbURLs = pb.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] {
            rawURLs.append(contentsOf: pbURLs)
        }

        if let filenames = pb.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")) as? [String] {
            for path in filenames {
                rawURLs.append(URL(fileURLWithPath: path))
            }
        }

        var validURLs: [URL] = []
        var seenPaths = Set<String>()
        let fm = FileManager.default

        for url in rawURLs {
            var isDir: ObjCBool = false
            let path = url.standardizedFileURL.path
            guard !seenPaths.contains(path), fm.fileExists(atPath: path, isDirectory: &isDir) else { continue }
            seenPaths.insert(path)

            if isDir.boolValue {
                if let enumerator = fm.enumerator(
                    at: url,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles, .skipsPackageDescendants]
                ) {
                    for case let fileURL as URL in enumerator {
                        let ext = fileURL.pathExtension.lowercased()
                        if MediaFormatDetector.candidateMediaExtensions.contains(ext),
                           MediaFormatDetector.detectContainer(for: fileURL).isSupported {
                            let filePath = fileURL.standardizedFileURL.path
                            if !seenPaths.contains(filePath) {
                                seenPaths.insert(filePath)
                                validURLs.append(fileURL)
                            }
                        }
                    }
                }
            } else {
                if MediaFormatDetector.detectContainer(for: url).isSupported {
                    validURLs.append(url)
                }
            }
        }

        return (ids, validURLs)
    }
}

#endif
