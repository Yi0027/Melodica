//
//  Unified,MenuBarAudioWindow.swift
//  Floating window controller for presenting the sound and equalizer settings from the macOS menu bar.
//

#if os(macOS)
import AppKit
import SwiftUI

/// Singleton window manager that presents `LiquidGlassEqualizerView` as a floating window.
@MainActor
final class MenuBarAudioWindow {
    static let shared = MenuBarAudioWindow()
    private var window: NSWindow?

    func show() {
        if let existing = window {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let view = LiquidGlassEqualizerView(onClose: { [weak self] in
            self?.window?.close()
        })
        let hosting = NSHostingView(rootView: view)

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 620),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        win.title = NSLocalizedString("sound", comment: "")
        win.contentView = hosting
        win.center()
        win.isReleasedWhenClosed = false
        win.level = .floating

        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: win,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.window = nil
            }
        }

        self.window = win
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

#endif
