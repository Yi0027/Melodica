//
//  Unified,ScanWindowController.swift
//  NSWindowController managing the FakeDetector audio authenticity scanner window on macOS.
//

#if os(macOS)
import AppKit
import SwiftUI
import Combine

// MARK: - Scan Event Throttler

/// Throttles high-frequency progress updates (~10-20/sec) from the background scan task
/// to avoid saturating the MainActor and SwiftUI render passes, while delivering
/// discrete state transitions immediately.
nonisolated final class ScanEventThrottler: @unchecked Sendable {
    private let minInterval: TimeInterval = 0.05 // ~20 updates per second (50ms)
    private var lastProgressDispatch: CFAbsoluteTime = 0
    private let lock = NSLock()
    private let onApply: @MainActor @Sendable (BitrateAnalyzer.ScanEvent, Int) -> Void

    init(onApply: @escaping @MainActor @Sendable (BitrateAnalyzer.ScanEvent, Int) -> Void) {
        self.onApply = onApply
    }

    func handle(event: BitrateAnalyzer.ScanEvent, indexOffset: Int) {
        switch event {
        case .stageProgress:
            lock.lock()
            let now = CFAbsoluteTimeGetCurrent()
            if now - lastProgressDispatch >= minInterval {
                lastProgressDispatch = now
                lock.unlock()
                Task { @MainActor in
                    self.onApply(event, indexOffset)
                }
            } else {
                lock.unlock()
            }

        default:
            lock.lock()
            lastProgressDispatch = CFAbsoluteTimeGetCurrent()
            lock.unlock()
            Task { @MainActor in
                self.onApply(event, indexOffset)
            }
        }
    }
}

// MARK: - Controller

/// Manages the lifecycle, drag-and-drop batches, and background tasks of the audio scanner window.
@MainActor
final class ScanWindowController: NSWindowController, NSWindowDelegate {

    static let shared = ScanWindowController()

    let session = ScanSession()

    /// Optional UUID -> Track resolver set externally (in MelodicaApp); falls back to `defaultTrackResolver`.
    var trackResolver: ((UUID) -> Track?)?

    private var scanTask: Task<Void, Never>?
    private var pendingBatches: [(indexOffset: Int, tracks: [Track])] = []
    private var isBatchRunning = false
    private var hostingView: ScanHostingView<ScanWindowView>?
    private var cancellables = Set<AnyCancellable>()

    private init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = NSLocalizedString("scan_window_title", comment: "")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.minSize = NSSize(width: 480, height: 560)
        window.center()
        window.isReleasedWhenClosed = false

        window.standardWindowButton(.closeButton)?.isHidden = true
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true

        super.init(window: window)
        window.delegate = self

        applyTheme(SettingsManager.shared.activeTheme)

        SettingsManager.shared.$activeTheme
            .receive(on: RunLoop.main)
            .sink { [weak self] theme in
                self?.applyTheme(theme)
            }
            .store(in: &cancellables)

        let view = ScanWindowView(
            session: session,
            onClose: { [weak window] in window?.close() }
        )
        let hosting = ScanHostingView(rootView: view)
        hosting.onDropIDs = { [weak self] ids in
            self?.present(trackIDs: ids)
        }
        hosting.onDropURLs = { [weak self] urls in
            self?.present(urls: urls)
        }
        window.contentView = hosting
        self.hostingView = hosting
    }

    required init?(coder: NSCoder) { fatalError() }

    private func applyTheme(_ theme: String) {
        guard let window = self.window else { return }
        window.isOpaque = true
        if theme == "liquid_glass" {
            window.backgroundColor = NSColor.windowBackgroundColor
        } else {
            window.backgroundColor = NSColor.darkBg
        }
    }

    // MARK: - Public

    /// Opens the scan window and starts or appends tracks to the active scan session.
    func present(tracks: [Track]) {
        guard !tracks.isEmpty else { return }

        if case .idle = session.state {
            let unique = session.start(tracks: tracks)
            guard !unique.isEmpty else { return }
            pendingBatches.append((indexOffset: 0, tracks: unique))
            drainPending()
        } else {
            // Scan is already running or finished — append tracks to the queue.
            if let result = session.appendTracks(tracks) {
                pendingBatches.append((indexOffset: result.startIndex, tracks: result.filtered))
                drainPending()
            }
        }
        raiseWindow()
    }

    /// Resolves track UUIDs to `Track` models and calls `present(tracks:)`.
    func present(trackIDs: [UUID]) {
        let resolver = trackResolver ?? defaultTrackResolver
        let tracks = trackIDs.compactMap { resolver($0) }
        guard !tracks.isEmpty else { return }
        present(tracks: tracks)
    }

    /// Resolves file URLs to `Track` models and calls `present(tracks:)`.
    func present(urls: [URL]) {
        guard !urls.isEmpty else { return }
        let tracks: [Track] = urls.map { url in
            if let existing = LibraryViewModel.shared?.tracks.first(where: { $0.url == url }) {
                return existing
            }
            return Track.placeholder(url: url)
        }
        present(tracks: tracks)
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        scanTask?.cancel()
        scanTask = nil
        isBatchRunning = false
        pendingBatches.removeAll()
        session.reset()
    }

    // MARK: - Private

    private var defaultTrackResolver: (UUID) -> Track? {
        return { id in
            if let track = LibraryViewModel.shared?.tracks.first(where: { $0.id == id }) {
                return track
            }
            if let item = PlayerViewModel.shared?.queue.first(where: { $0.id == id }) {
                return item.track
            }
            if let track = PlayerViewModel.shared?.playerTracks.first(where: { $0.id == id }) {
                return track
            }
            if let fav = PlayerViewModel.shared?.favorites.first(where: { $0.id == id }) {
                return fav
            }
            return nil
        }
    }

    private func drainPending() {
        guard !isBatchRunning else { return }

        guard !pendingBatches.isEmpty else {
            if session.state != .idle {
                session.markFinished()
            }
            return
        }

        let batch = pendingBatches.removeFirst()
        isBatchRunning = true

        let session = self.session
        let throttler = ScanEventThrottler { [weak session] event, offset in
            session?.apply(event: event, indexOffset: offset)
        }

        scanTask = Task.detached(priority: .userInitiated) { [weak self] in
            _ = await BitrateAnalyzer.analyze(tracks: batch.tracks) { event in
                throttler.handle(event: event, indexOffset: batch.indexOffset)
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isBatchRunning = false
                self.drainPending()
            }
        }
    }

    private func raiseWindow() {
        guard let window = self.window else { return }
        applyTheme(SettingsManager.shared.activeTheme)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

#endif
