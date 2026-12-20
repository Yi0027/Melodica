// Unified,ClipPlayerWindowController.swift
// Resizable NSWindowController hosting the macOS music video clip player with native fullscreen support.

#if os(macOS)
import AppKit
import Combine
import SwiftUI

/// Manages a standalone resizable window for playing music video clips on macOS.
@MainActor
final class ClipPlayerWindowController: NSWindowController, NSWindowDelegate {
    static let shared = ClipPlayerWindowController()

    private var activeViewModel: ClipPlayerViewModel?
    private var cancellables = Set<AnyCancellable>()
    private var hasPositionedInitially = false

    private init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 580),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = NSLocalizedString("clips_section_title", comment: "Music Videos")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.backgroundColor = .black
        window.appearance = NSAppearance(named: .darkAqua)
        window.minSize = NSSize(width: 560, height: 360)
        window.collectionBehavior = [.fullScreenPrimary]
        window.isReleasedWhenClosed = false

        super.init(window: window)
        window.delegate = self
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func present(clips: [Track], startTrack: Track, playerVM: PlayerViewModel) {
        cancellables.removeAll()
        activeViewModel?.stopAndCleanup()

        let vm = ClipPlayerViewModel(playerVM: playerVM)
        activeViewModel = vm

        vm.$currentIndex
            .combineLatest(vm.$clips)
            .sink { [weak self, weak vm] _, _ in
                guard let self, let vm, let track = vm.currentTrack else { return }
                let artist = track.artist.isEmpty ? "" : " — \(track.artist)"
                self.window?.title = "\(track.title)\(artist)"
            }
            .store(in: &cancellables)

        let playerView = ClipPlayerView(viewModel: vm) { [weak self] in
            self?.closeWindow()
        }

        let hosting = NSHostingView(rootView: playerView)
        window?.contentView = hosting

        if let window, (!window.isVisible || !hasPositionedInitially) {
            window.center()
            hasPositionedInitially = true
        }

        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        Task { @MainActor [weak vm] in
            vm?.load(clips: clips, startTrack: startTrack)
        }
    }

    func closeWindow() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        cancellables.removeAll()
        activeViewModel?.stopAndCleanup()
        activeViewModel = nil
        window?.contentView = nil
    }
}
#endif
