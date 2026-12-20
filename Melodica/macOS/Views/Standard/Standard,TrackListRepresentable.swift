//
//  Standard,TrackListRepresentable.swift
//  AppKit NSTableView wrapper for high-performance virtualized track lists with scroll persistence and row highlighting.
//

#if os(macOS)
import SwiftUI
import AppKit

/// Protocol for track row cells that support selection state and temporary search/navigation highlight animation.
@MainActor
protocol TrackRowHighlightableCell: AnyObject {
    func setRowSelected(_ selected: Bool)
    func setHighlightAlpha(_ alpha: CGFloat)
}

extension AppKitTrackRowCell: TrackRowHighlightableCell {}


/// `NSViewRepresentable` wrapping an `AppKitTableView` with diffable data source, drag-and-drop, and scroll restoration.
struct TrackListRepresentable: NSViewRepresentable {
    static let footerItemID = UUID(uuidString: "00000000-0000-0000-0000-00000000F007")!

    let tracks: [Track]
    let rowHeight: CGFloat
    let scrollKey: String?
    let scrollToTopTrigger: AnyHashable?
    let scrollToID: Track.ID?
    let highlightedTrackID: UUID?
    let currentTrackID: UUID?
    let contentInsets: NSEdgeInsets
    let allowsVerticalElasticity: Bool
    let reportsImmersiveMotion: Bool
    let footerHeight: CGFloat
    let footerReloadToken: AnyHashable?
    let makeFooterView: (() -> AnyView)?
    let menuProvider: (([Track]) -> NSMenu?)?
    let onDoubleClick: (Track) -> Void
    let makeCell: (NSTableView, Int, Track) -> NSTableCellView
    let updateCell: (NSTableCellView, Track, Int) -> Void

    init(
        tracks: [Track],
        rowHeight: CGFloat = 52,
        scrollKey: String? = nil,
        scrollToTopTrigger: AnyHashable? = nil,
        scrollToID: Track.ID? = nil,
        highlightedTrackID: UUID? = nil,
        currentTrackID: UUID? = nil,
        contentInsets: NSEdgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0),
        allowsVerticalElasticity: Bool = false,
        reportsImmersiveMotion: Bool = false,
        footerHeight: CGFloat = 0,
        footerReloadToken: AnyHashable? = nil,
        makeFooterView: (() -> AnyView)? = nil,
        menuProvider: (([Track]) -> NSMenu?)? = nil,
        onDoubleClick: @escaping (Track) -> Void,
        makeCell: @escaping (NSTableView, Int, Track) -> NSTableCellView,
        updateCell: @escaping (NSTableCellView, Track, Int) -> Void
    ) {
        self.tracks = tracks
        self.rowHeight = rowHeight
        self.scrollKey = scrollKey
        self.scrollToTopTrigger = scrollToTopTrigger
        self.scrollToID = scrollToID
        self.highlightedTrackID = highlightedTrackID
        self.currentTrackID = currentTrackID
        self.contentInsets = contentInsets
        self.allowsVerticalElasticity = allowsVerticalElasticity
        self.reportsImmersiveMotion = reportsImmersiveMotion
        self.footerHeight = footerHeight
        self.footerReloadToken = footerReloadToken
        self.makeFooterView = makeFooterView
        self.menuProvider = menuProvider
        self.onDoubleClick = onDoubleClick
        self.makeCell = makeCell
        self.updateCell = updateCell
    }

    init(
        tracks: [Track],
        rowHeight: CGFloat = 52,
        scrollKey: String? = nil,
        scrollToTopTrigger: AnyHashable? = nil,
        scrollToID: Track.ID? = nil,
        highlightedTrackID: UUID? = nil,
        currentTrackID: UUID? = nil,
        contentInsets: NSEdgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0),
        allowsVerticalElasticity: Bool = false,
        reportsImmersiveMotion: Bool = false,
        footerHeight: CGFloat = 0,
        footerReloadToken: AnyHashable? = nil,
        makeFooterView: (() -> AnyView)? = nil,
        menuProvider: (([Track]) -> NSMenu?)? = nil,
        onDoubleClick: @escaping (Track) -> Void,
        configure: @escaping (AppKitTrackRowCell, Track) -> Void
    ) {
        self.tracks = tracks
        self.rowHeight = rowHeight
        self.scrollKey = scrollKey
        self.scrollToTopTrigger = scrollToTopTrigger
        self.scrollToID = scrollToID
        self.highlightedTrackID = highlightedTrackID
        self.currentTrackID = currentTrackID
        self.contentInsets = contentInsets
        self.allowsVerticalElasticity = allowsVerticalElasticity
        self.reportsImmersiveMotion = reportsImmersiveMotion
        self.footerHeight = footerHeight
        self.footerReloadToken = footerReloadToken
        self.makeFooterView = makeFooterView
        self.menuProvider = menuProvider
        self.onDoubleClick = onDoubleClick
        self.makeCell = { tableView, _, track in
            let cell = (tableView.makeView(
                withIdentifier: AppKitTrackRowCell.reuseIdentifier,
                owner: nil
            ) as? AppKitTrackRowCell) ?? {
                let c = AppKitTrackRowCell()
                c.identifier = AppKitTrackRowCell.reuseIdentifier
                return c
            }()
            configure(cell, track)
            return cell
        }
        self.updateCell = { cell, track, _ in
            if let c = cell as? AppKitTrackRowCell {
                configure(c, track)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let tableView = AppKitTableView()
        tableView.headerView = nil
        tableView.style = .plain
        tableView.selectionHighlightStyle = .none
        tableView.allowsEmptySelection = true
        tableView.allowsMultipleSelection = true
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.rowHeight = rowHeight
        tableView.intercellSpacing = .zero
        tableView.backgroundColor = .clear
        tableView.gridStyleMask = []
        tableView.target = context.coordinator
        tableView.doubleAction = #selector(Coordinator.handleDoubleClick(_:))
        tableView.delegate = context.coordinator

        let column = NSTableColumn(identifier: .init("main"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)

        let scrollView = TrackScrollView()
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.drawsBackground = false
        scrollView.autohidesScrollers = true
        scrollView.verticalScrollElasticity = allowsVerticalElasticity ? .allowed : .none
        scrollView.horizontalScrollElasticity = .none

        if contentInsets.top != 0 || contentInsets.bottom != 0 || contentInsets.left != 0 || contentInsets.right != 0 {
            scrollView.automaticallyAdjustsContentInsets = false
            scrollView.contentInsets = contentInsets
        }

        context.coordinator.attach(tableView: tableView, scrollView: scrollView)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        if contentInsets.top != 0 || contentInsets.bottom != 0 || contentInsets.left != 0 || contentInsets.right != 0 {
            scrollView.contentInsets = contentInsets
        }
        context.coordinator.apply(tracks: tracks)
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        coordinator.saveOnDismantle()
        coordinator.cleanup()
    }

    final class Coordinator: NSObject, NSTableViewDelegate {
        var parent: TrackListRepresentable

        private weak var tableView: NSTableView?
        private weak var scrollView: NSScrollView?
        private var dataSource: DragAwareDiffableDataSource<Int, Track.ID>!
        private var tracksByID: [Track.ID: Track] = [:]
        private var boundsObserver: NSObjectProtocol?
        private var willStartLiveScrollObserver: NSObjectProtocol?
        private var didEndLiveScrollObserver: NSObjectProtocol?
        private var clearSelectionObserver: NSObjectProtocol?
        private var lastReportedScrollY: CGFloat?
        

        private var myScrollKey: String?

        // Fade-swap: while fading out, hold the latest snapshot in `pendingSnapshot`
        // and apply it once alpha reaches 0.
        private var isFadingOut = false
        private var pendingSnapshot: NSDiffableDataSourceSnapshot<Int, Track.ID>?
        private var pendingScrollKey: String?
        private var pendingSelection: IndexSet?

        private var lastSaveTime: Date = .distantPast
        private var lastScrollToTopTrigger: AnyHashable?
        private var lastScrollToID: Track.ID?
        private var lastCurrentTrackID: UUID?
        private var isRestoringScroll = false

        private var lastHighlightedTrackID: UUID?
        private var fadingTrackID: UUID?
        private var fadeStartTime: Date?
        private var highlightFadeTimer: Timer?

        private var lastTrackIDs: [Track.ID] = []
        private var hadFooterInLastApply = false
        private var lastFooterReloadToken: AnyHashable?
        private var lastFooterHeight: CGFloat = 0

        init(_ parent: TrackListRepresentable) {
            self.parent = parent
            super.init()
        }

        func cleanup() {
            if let boundsObserver {
                NotificationCenter.default.removeObserver(boundsObserver)
                self.boundsObserver = nil
            }
            if let willStartLiveScrollObserver {
                NotificationCenter.default.removeObserver(willStartLiveScrollObserver)
                self.willStartLiveScrollObserver = nil
            }
            if let didEndLiveScrollObserver {
                NotificationCenter.default.removeObserver(didEndLiveScrollObserver)
                self.didEndLiveScrollObserver = nil
            }
            if let clearSelectionObserver {
                NotificationCenter.default.removeObserver(clearSelectionObserver)
                self.clearSelectionObserver = nil
            }
            highlightFadeTimer?.invalidate()
            highlightFadeTimer = nil
        }

        func attach(tableView: NSTableView, scrollView: NSScrollView) {
            self.tableView = tableView
            self.scrollView = scrollView
            self.lastScrollToTopTrigger = parent.scrollToTopTrigger
            self.lastCurrentTrackID = parent.currentTrackID

            if let customTable = tableView as? AppKitTableView {
                customTable.menuForRows = { [weak self] rows in
                    guard let self, !rows.isEmpty else { return nil }
                    var selected: [Track] = []
                    selected.reserveCapacity(rows.count)
                    for row in rows {
                        guard let id = self.dataSource.itemIdentifier(forRow: row),
                              let track = self.tracksByID[id] else { continue }
                        selected.append(track)
                    }
                    guard !selected.isEmpty else { return nil }
                    return self.parent.menuProvider?(selected)
                }
            }

            if let trackScroll = scrollView as? TrackScrollView {
                trackScroll.onWillMoveToWindow = { [weak self] in
                    self?.saveOnDismantle()
                }
            }

            let ds = DragAwareDiffableDataSource<Int, Track.ID>(tableView: tableView) {
                [weak self] tableView, _, row, id in
                guard let self else { return NSTableCellView() }
                if id == TrackListRepresentable.footerItemID, let footerBuilder = self.parent.makeFooterView {
                    let footerCell = (tableView.makeView(
                        withIdentifier: FooterHostingCellView.reuseIdentifier,
                        owner: nil
                    ) as? FooterHostingCellView) ?? {
                        let c = FooterHostingCellView()
                        c.identifier = FooterHostingCellView.reuseIdentifier
                        return c
                    }()
                    footerCell.configure(with: footerBuilder())
                    return footerCell
                }
                guard let track = self.tracksByID[id] else {
                    return NSTableCellView()
                }
                let cell = self.parent.makeCell(tableView, row, track)
                let isSelected = tableView.selectedRowIndexes.contains(row)
                (cell as? TrackRowHighlightableCell)?.setRowSelected(isSelected)
                self.applyHighlightToCell(cell, trackID: track.id)
                return cell
            }

            ds.pasteboardWriter = { id in
                guard id != TrackListRepresentable.footerItemID else { return nil }
                let pbItem = NSPasteboardItem()
                pbItem.setString(TrackDragPayload.encode([id]), forType: .melodicaTrackIDs)
                return pbItem
            }
            dataSource = ds

            tableView.setDraggingSourceOperationMask(.copy, forLocal: false)

            scrollView.contentView.postsBoundsChangedNotifications = true
            boundsObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scrollView.contentView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.saveScrollPositionIfNeeded()
                    self?.reportImmersiveScroll()
                }
            }

            willStartLiveScrollObserver = NotificationCenter.default.addObserver(
                forName: NSScrollView.willStartLiveScrollNotification,
                object: scrollView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.parent.reportsImmersiveMotion else { return }
                    ImmersiveMotionController.shared.reportInteractionBegan()
                }
            }

            didEndLiveScrollObserver = NotificationCenter.default.addObserver(
                forName: NSScrollView.didEndLiveScrollNotification,
                object: scrollView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.parent.reportsImmersiveMotion else { return }
                    ImmersiveMotionController.shared.reportScrollEnded()
                }
            }

            clearSelectionObserver = NotificationCenter.default.addObserver(
                forName: .clearTrackSelection,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let tableView = self.tableView else { return }
                    self.pendingSelection = nil
                    if tableView.selectedRowIndexes.count > 0 {
                        tableView.deselectAll(nil)
                    }
                }
            }
        }

        // MARK: - Selection & Row Heights

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            if let id = dataSource?.itemIdentifier(forRow: row),
               id == TrackListRepresentable.footerItemID {
                return max(1, parent.footerHeight)
            }
            return parent.rowHeight
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
            dataSource?.itemIdentifier(forRow: row) != TrackListRepresentable.footerItemID
        }

        func tableView(
            _ tableView: NSTableView,
            selectionIndexesForProposedSelection proposedSelectionIndexes: IndexSet
        ) -> IndexSet {
            var filtered = IndexSet()
            for row in proposedSelectionIndexes {
                if dataSource?.itemIdentifier(forRow: row) != TrackListRepresentable.footerItemID {
                    filtered.insert(row)
                }
            }
            return filtered
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard let tableView else { return }
            let selectedRows = tableView.selectedRowIndexes
            let range = tableView.rows(in: tableView.visibleRect)
            guard range.length > 0 else { return }
            for row in range.location..<(range.location + range.length) {
                guard let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? TrackRowHighlightableCell else { continue }
                cell.setRowSelected(selectedRows.contains(row))
            }
        }

        @objc func handleDoubleClick(_ sender: Any?) {
            guard let tableView else { return }
            let row = tableView.clickedRow
            guard row >= 0,
                  let id = dataSource.itemIdentifier(forRow: row),
                  let track = tracksByID[id] else { return }
            parent.onDoubleClick(track)
        }

        // MARK: - Apply

        func apply(tracks: [Track]) {
            defer { syncHighlightIfNeeded() }

            let newKey = parent.scrollKey
            let keyChanged = newKey != myScrollKey
            if keyChanged {
                lastReportedScrollY = nil
            }
            let lastMyScrollKeyBeforeUpdate = myScrollKey
            let triggerChanged = parent.scrollToTopTrigger != lastScrollToTopTrigger

            if keyChanged, let oldKey = myScrollKey {
                let wasRestoring = isRestoringScroll
                isRestoringScroll = false
                let oldKeyCopy = oldKey
                DispatchQueue.main.async { [weak self] in
                    guard let self, let tableView = self.tableView else { return }
                    tableView.layoutSubtreeIfNeeded()
                    self.saveScrollFor(key: oldKeyCopy)
                    self.isRestoringScroll = wasRestoring
                }
            }

            myScrollKey = newKey

            var dict: [Track.ID: Track] = [:]
            dict.reserveCapacity(tracks.count)
            for t in tracks { dict[t.id] = t }

            let oldByID = tracksByID
            tracksByID = dict

            if keyChanged || triggerChanged {
                tableView?.deselectAll(nil)
            }

            let savedSelection = (keyChanged || triggerChanged) ? IndexSet() : (tableView?.selectedRowIndexes ?? IndexSet())

            let newIDs = tracks.map(\.id)
            var changed: [Track.ID] = []
            for t in tracks {
                if let old = oldByID[t.id], old != t { changed.append(t.id) }
            }

            let hasFooter = parent.makeFooterView != nil && parent.footerHeight > 0
            let footerTokenChanged = parent.footerReloadToken != lastFooterReloadToken
            let footerHeightChanged = abs(parent.footerHeight - lastFooterHeight) > 0.5

            let needsSnapshotApply = keyChanged
                || triggerChanged
                || newIDs != lastTrackIDs
                || !changed.isEmpty
                || hadFooterInLastApply != hasFooter
                || footerTokenChanged
                || footerHeightChanged
                || isFadingOut

            if !needsSnapshotApply {
                syncCurrentTrackCell()
                handleScrollRequests()
                return
            }

            var snapshot = NSDiffableDataSourceSnapshot<Int, Track.ID>()
            snapshot.appendSections([0])
            snapshot.appendItems(newIDs, toSection: 0)
            if hasFooter {
                snapshot.appendSections([1])
                snapshot.appendItems([TrackListRepresentable.footerItemID], toSection: 1)
                if hadFooterInLastApply && (footerTokenChanged || footerHeightChanged) {
                    changed.append(TrackListRepresentable.footerItemID)
                }
            }
            lastTrackIDs = newIDs
            hadFooterInLastApply = hasFooter
            lastFooterReloadToken = parent.footerReloadToken
            lastFooterHeight = parent.footerHeight

            if !changed.isEmpty { snapshot.reloadItems(changed) }

            // While fading out, defer applying the snapshot until fade-out finishes.
            if isFadingOut {
                pendingSnapshot = snapshot
                pendingScrollKey = newKey
                pendingSelection = savedSelection
                return
            }

            let isFirstAppearance = keyChanged && (lastMyScrollKeyBeforeUpdate == nil)
            let shouldAnimate = keyChanged && !isFirstAppearance

            if shouldAnimate {
                isFadingOut = true
                pendingSnapshot = snapshot
                pendingScrollKey = newKey
                pendingSelection = savedSelection
                isRestoringScroll = true
                startFadeSwap()
                return
            }

            // Standard non-animated path
            dataSource.apply(snapshot, animatingDifferences: false)
            if hasFooter && footerHeightChanged,
               let tableView,
               let footerRow = dataSource.row(forItemIdentifier: TrackListRepresentable.footerItemID) as Int?,
               footerRow >= 0 {
                tableView.noteHeightOfRows(withIndexesChanged: IndexSet(integer: footerRow))
            }

            if let tableView, !savedSelection.isEmpty,
               tableView.selectedRowIndexes != savedSelection {
                tableView.selectRowIndexes(savedSelection, byExtendingSelection: false)
            }

            if isFirstAppearance {
                isRestoringScroll = true
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    if let newID = self.parent.scrollToID, newID != self.lastScrollToID {
                        self.lastScrollToID = newID
                        self.attemptScrollToRow(id: newID, attempt: 0, applyOffset: false)
                        return
                    }
                    self.restoreImmediately(key: newKey)
                    self.reloadVisibleCells()
                    self.syncCurrentTrackCell()
                    self.isRestoringScroll = false
                }
                return
            }

            syncCurrentTrackCell()
            handleScrollRequests()
        }

        // MARK: - Highlight

        private func syncHighlightIfNeeded() {
            let newValue = parent.highlightedTrackID
            guard newValue != lastHighlightedTrackID else {
                // Even if the ID is unchanged, reapply to visible cells so newly recycled cells get the current alpha.
                applyHighlightToAllVisibleCells()
                return
            }

            lastHighlightedTrackID = newValue
            highlightFadeTimer?.invalidate()
            highlightFadeTimer = nil

            if let newValue {
                fadingTrackID = newValue
                fadeStartTime = Date()
                applyHighlightToAllVisibleCells()
                scheduleAutoFade(trackID: newValue, after: 3.0, duration: 0.5)
            } else if let fadingID = fadingTrackID {
                startFade(trackID: fadingID, duration: 0.5)
            } else {
                applyHighlightToAllVisibleCells()
            }
        }

        private func applyHighlightToCell(_ cell: NSTableCellView, trackID: UUID) {
            let alpha: CGFloat = currentHighlightAlpha(for: trackID)
            (cell as? TrackRowHighlightableCell)?.setHighlightAlpha(alpha)
        }

        private func currentHighlightAlpha(for trackID: UUID) -> CGFloat {
            guard let fadingID = fadingTrackID, let start = fadeStartTime else {
                return trackID == parent.highlightedTrackID ? 1.0 : 0.0
            }
            guard trackID == fadingID else { return 0.0 }

            let elapsed = Date().timeIntervalSince(start)
            let fadeBegin: TimeInterval = 3.0
            if elapsed < fadeBegin {
                return 1.0
            } else {
                let p = min(1.0, (elapsed - fadeBegin) / 0.5)
                return CGFloat(1.0 - p)
            }
        }

        private func applyHighlightToAllVisibleCells() {
            guard let tableView else { return }
            let range = tableView.rows(in: tableView.visibleRect)
            guard range.length > 0 else { return }
            for row in range.location..<(range.location + range.length) {
                guard let id = dataSource.itemIdentifier(forRow: row),
                      let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? TrackRowHighlightableCell else { continue }
                cell.setHighlightAlpha(currentHighlightAlpha(for: id))
            }
        }

        private func scheduleAutoFade(trackID: UUID, after: TimeInterval, duration: TimeInterval) {
            DispatchQueue.main.asyncAfter(deadline: .now() + after) { [weak self] in
                guard let self, self.fadingTrackID == trackID else { return }
                self.startFade(trackID: trackID, duration: duration)
            }
        }

        private func startFade(trackID: UUID, duration: TimeInterval) {
            highlightFadeTimer?.invalidate()
            let now = Date()
            fadeStartTime = now.addingTimeInterval(-3.0)

            highlightFadeTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }

                    let elapsed = Date().timeIntervalSince(now)
                    let progress = min(1.0, elapsed / duration)
                    let alpha = CGFloat(1.0 - progress)

                    if let tableView = self.tableView,
                       let row = self.rowIndex(for: trackID),
                       let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? TrackRowHighlightableCell {
                        cell.setHighlightAlpha(alpha)
                    }

                    if progress >= 1.0 {
                        self.highlightFadeTimer?.invalidate()
                        self.highlightFadeTimer = nil
                        self.fadingTrackID = nil
                        self.fadeStartTime = nil
                        self.applyHighlightToAllVisibleCells()
                    }
                }
            }
        }

        // MARK: - Key change animation

        private func startFadeSwap() {
            guard let scrollView else {
                finishFadeSwap()
                isFadingOut = false
                return
            }

            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.20
                ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
                scrollView.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.finishFadeSwap()
                    self.isFadingOut = false

                    NSAnimationContext.runAnimationGroup { ctx in
                        ctx.duration = 0.30
                        ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                        scrollView.animator().alphaValue = 1
                    }
                }
            })
        }

        private func finishFadeSwap() {
            guard let snapshot = pendingSnapshot else {
                isRestoringScroll = false
                return
            }
            let scrollKey = pendingScrollKey
            let selection = pendingSelection ?? IndexSet()

            pendingSnapshot = nil
            pendingScrollKey = nil
            pendingSelection = nil

            dataSource.apply(snapshot, animatingDifferences: false)

            if let tableView, !selection.isEmpty,
               tableView.selectedRowIndexes != selection {
                tableView.selectRowIndexes(selection, byExtendingSelection: false)
            }

            if let newID = parent.scrollToID, newID != lastScrollToID {
                lastScrollToID = newID
                attemptScrollToRow(id: newID, attempt: 0, applyOffset: false)
            } else {
                restoreImmediately(key: scrollKey)
                reloadVisibleCells()
                syncCurrentTrackCell()
                isRestoringScroll = false
            }
        }

        private func restoreImmediately(key: String?) {
            guard let tableView else { return }

            guard let key,
                  let savedID = ScrollPositionManager.shared.getUUID(key: key),
                  let row = rowIndex(for: savedID) else {
                if tableView.numberOfRows > 0 {
                    tableView.scrollRowToVisible(0)
                }
                return
            }

            tableView.scrollRowToVisible(row)

            let offset = ScrollPositionManager.shared.getOffset(key: key)
            if offset > 0, let scrollView {
                let itemFrame = tableView.rect(ofRow: row)
                let targetY = itemFrame.minY + offset
                scrollView.contentView.scroll(to: NSPoint(x: 0, y: targetY))
                scrollView.reflectScrolledClipView(scrollView.contentView)
            }
        }

        private func reloadVisibleCells() {
            guard let tableView else { return }
            let range = tableView.rows(in: tableView.visibleRect)
            guard range.length > 0 else { return }
            tableView.reloadData(
                forRowIndexes: IndexSet(integersIn: range.location..<(range.location + range.length)),
                columnIndexes: IndexSet(integer: 0)
            )
        }

        private func syncCurrentTrackCell() {
            let newCurrentID = parent.currentTrackID
            guard newCurrentID != lastCurrentTrackID else { return }
            let oldID = lastCurrentTrackID
            lastCurrentTrackID = newCurrentID

            DispatchQueue.main.async { [weak self] in
                guard let self, let tableView = self.tableView else { return }
                if let oldID, let r = self.rowIndex(for: oldID),
                   let cell = tableView.view(atColumn: 0, row: r, makeIfNecessary: false) as? NSTableCellView,
                   let track = self.tracksByID[oldID] {
                    self.parent.updateCell(cell, track, r)
                    self.applyHighlightToCell(cell, trackID: track.id)
                }
                if let newID = newCurrentID, let r = self.rowIndex(for: newID),
                   let cell = tableView.view(atColumn: 0, row: r, makeIfNecessary: false) as? NSTableCellView,
                   let track = self.tracksByID[newID] {
                    self.parent.updateCell(cell, track, r)
                    self.applyHighlightToCell(cell, trackID: track.id)
                }
            }
        }

        // MARK: - Scroll requests

        private func handleScrollRequests() {
            let newTrigger = parent.scrollToTopTrigger
            let newID = parent.scrollToID
            let triggerChanged = newTrigger != lastScrollToTopTrigger
            let idChanged = newID != lastScrollToID

            lastScrollToTopTrigger = newTrigger
            lastScrollToID = newID

            if triggerChanged {
                isRestoringScroll = true
                DispatchQueue.main.async { [weak self] in self?.scrollToTop() }
                return
            }
            if idChanged, let id = newID {
                isRestoringScroll = true
                DispatchQueue.main.async { [weak self] in
                    self?.attemptScrollToRow(id: id, attempt: 0, applyOffset: false)
                }
                return
            }
        }

        private func scrollToTop() {
            guard let tableView else { isRestoringScroll = false; return }
            if tableView.numberOfRows > 0 { tableView.scrollRowToVisible(0) }
            if let key = myScrollKey { ScrollPositionManager.shared.clear(key: key) }
            isRestoringScroll = false
        }

        private func attemptScrollToRow(id: Track.ID, attempt: Int, applyOffset: Bool = true) {
            let maxAttempts = 40
            let delay: TimeInterval = attempt == 0 ? 0 : 0.025

            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, let tableView = self.tableView, let scrollView = self.scrollView else {
                    self?.isRestoringScroll = false
                    return
                }
                tableView.layoutSubtreeIfNeeded()

                guard tableView.numberOfRows > 0,
                      let row = self.rowIndex(for: id) else {
                    if attempt < maxAttempts {
                        self.attemptScrollToRow(id: id, attempt: attempt + 1, applyOffset: applyOffset)
                    } else {
                        self.isRestoringScroll = false
                    }
                    return
                }

                tableView.scrollRowToVisible(row)

                if applyOffset, let key = self.myScrollKey {
                    let offset = ScrollPositionManager.shared.getOffset(key: key)
                    if offset > 0 {
                        let itemFrame = tableView.rect(ofRow: row)
                        let targetY = itemFrame.minY + offset
                        scrollView.contentView.scroll(to: NSPoint(x: 0, y: targetY))
                        scrollView.reflectScrolledClipView(scrollView.contentView)
                    }
                }

                tableView.reloadData(
                    forRowIndexes: IndexSet(integer: row),
                    columnIndexes: IndexSet(integer: 0)
                )

                DispatchQueue.main.async { [weak self] in
                    self?.isRestoringScroll = false
                }
            }
        }

        // MARK: - Helpers

        private func rowIndex(for id: Track.ID) -> Int? {
            guard let tableView else { return nil }
            let count = tableView.numberOfRows
            guard count > 0 else { return nil }
            for row in 0..<count {
                if dataSource.itemIdentifier(forRow: row) == id { return row }
            }
            return nil
        }

        private func reportImmersiveScroll() {
            guard parent.reportsImmersiveMotion, !isRestoringScroll, let tableView, let scrollView else { return }
            let insets = scrollView.contentView.contentInsets
            let currentY = scrollView.contentView.bounds.origin.y
            let minY = -insets.top
            let maxY = max(minY, tableView.bounds.height + insets.bottom - scrollView.contentView.bounds.height)
            let overscrollTop = max(0, minY - currentY)
            let overscrollBottom = max(0, currentY - maxY)
            let deltaY = lastReportedScrollY.map { currentY - $0 } ?? 0
            lastReportedScrollY = currentY

            ImmersiveMotionController.shared.reportScroll(
                deltaY: deltaY,
                overscrollTop: overscrollTop,
                overscrollBottom: overscrollBottom
            )
        }

        private func saveScrollPositionIfNeeded() {
            guard !isRestoringScroll, let key = myScrollKey else { return }
            let now = Date()
            guard now.timeIntervalSince(lastSaveTime) > 0.3 else { return }
            lastSaveTime = now
            saveScrollFor(key: key)
        }

        private func saveScrollFor(key: String) {
            guard let tableView, tableView.numberOfRows > 0 else { return }
            let visible = tableView.rows(in: tableView.visibleRect)
            guard visible.length > 0 else { return }
            let topRow = visible.location
            guard topRow >= 0, topRow < tableView.numberOfRows,
                  let id = dataSource.itemIdentifier(forRow: topRow),
                  tracksByID[id] != nil else { return }

            let itemFrame = tableView.rect(ofRow: topRow)
            let pixelOffset = max(0, tableView.visibleRect.minY - itemFrame.minY)

            ScrollPositionManager.shared.saveUUID(key: key, id: id)
            ScrollPositionManager.shared.saveOffset(key: key, offset: pixelOffset)
        }

        func saveOnDismantle() {
            guard let key = myScrollKey else { return }
            guard let tableView, tableView.numberOfRows > 0 else { return }
            saveScrollFor(key: key)
        }
    }
}

final class TrackScrollView: NSScrollView {
    var onWillMoveToWindow: (() -> Void)?

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            onWillMoveToWindow?()
        }
        super.viewWillMove(toWindow: newWindow)
    }
}

/// Hosts a SwiftUI footer view inside a virtualized NSTableView row.
private final class FooterHostingCellView: NSTableCellView {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("TrackListFooterHostingCell")

    private var hostingView: NSHostingView<AnyView>?
    private var pendingRootView: AnyView?

    func configure(with rootView: AnyView) {
        if hostingView != nil {
            pendingRootView = rootView
            Task { @MainActor [weak self] in
                guard let self, let pending = self.pendingRootView else { return }
                self.pendingRootView = nil
                self.hostingView?.rootView = pending
            }
        } else {
            let hosting = NSHostingView(rootView: rootView)
            if #available(macOS 13.0, *) {
                hosting.sizingOptions = []
            }
            hosting.translatesAutoresizingMaskIntoConstraints = false
            addSubview(hosting)
            NSLayoutConstraint.activate([
                hosting.leadingAnchor.constraint(equalTo: leadingAnchor),
                hosting.trailingAnchor.constraint(equalTo: trailingAnchor),
                hosting.topAnchor.constraint(equalTo: topAnchor),
                hosting.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
            self.hostingView = hosting
        }
    }
}

#endif
