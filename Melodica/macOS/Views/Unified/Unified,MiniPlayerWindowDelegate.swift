//
//  Unified,MiniPlayerWindowDelegate.swift
//  NSWindowDelegate enforcing size constraints and close behavior for the macOS mini-player window.
//

#if os(macOS)
import AppKit

/// Constrains mini-player window resizing to a fixed 400pt width and hides the window on close.
class MiniPlayerWindowDelegate: NSObject, NSWindowDelegate {
    static let shared = MiniPlayerWindowDelegate()
    
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        AppDelegate.shared.hideMainWindow()
        return false
    }
    
    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        return NSSize(width: 400, height: max(520, frameSize.height))
    }
    
    func windowDidResize(_ notification: Notification) {
        if let window = notification.object as? NSWindow {
            window.titleVisibility = .hidden
            window.titlebarSeparatorStyle = .none
        }
    }
    func windowWillShow(_ notification: Notification) {
        if let window = notification.object as? NSWindow {
            window.setContentSize(NSSize(width: 400, height: 520))
        }
    }
}

#endif
