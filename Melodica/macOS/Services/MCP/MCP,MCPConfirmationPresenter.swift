// MCP,MCPConfirmationPresenter.swift
// Serialized native macOS confirmation presenter with timeout protection for Confirm Before Modifying rules.

#if os(macOS)
import Foundation
import AppKit

/// Outcome of presenting a native MCP confirmation dialog.
nonisolated enum MCPConfirmationResult: Sendable {
    case approved
    case denied
    case timedOut
}

/// Presents sequential native confirmation alerts when an MCP tool touches protected actions, folders, or playlists.
@MainActor
final class MCPConfirmationPresenter {
    static let shared = MCPConfirmationPresenter()
    private static let timeoutSeconds: TimeInterval = 45.0

    private var activeWaiters: [CheckedContinuation<Void, Never>] = []
    private var isPresenting = false

    private init() {}

    func requireConfirmation(
        toolName: String,
        actionTitle: String,
        summary: String,
        details: [String],
        reasons: [String]
    ) async throws {
        let result = await requestConfirmation(
            toolName: toolName,
            actionTitle: actionTitle,
            summary: summary,
            details: details,
            reasons: reasons
        )
        switch result {
        case .approved:
            return
        case .denied:
            throw MCPError.userCancelled()
        case .timedOut:
            let reasonList = reasons.joined(separator: ", ")
            throw MCPError.userCancelled(
                "Confirmation dialog timed out after \(Int(Self.timeoutSeconds)) seconds without a response (rule: \(reasonList))."
            )
        }
    }

    func requestConfirmation(
        toolName: String,
        actionTitle: String,
        summary: String,
        details: [String],
        reasons: [String]
    ) async -> MCPConfirmationResult {
        while isPresenting {
            await withCheckedContinuation { cont in
                activeWaiters.append(cont)
            }
        }
        isPresenting = true
        defer {
            isPresenting = false
            if !activeWaiters.isEmpty {
                let next = activeWaiters.removeFirst()
                next.resume()
            }
        }

        NSApp.unhide(nil)
        NSApp.activate(ignoringOtherApps: true)

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = NSLocalizedString("mcp_confirm_dialog_title", comment: "")
        let reasonText = reasons.joined(separator: ", ")
        alert.informativeText = """
        \(actionTitle)
        Tool: \(toolName)
        Rule: \(reasonText)

        \(summary)
        """

        alert.addButton(withTitle: NSLocalizedString("mcp_confirm_allow_once", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("mcp_confirm_deny", comment: ""))

        if !details.isEmpty {
            let previewLines = details.prefix(40).joined(separator: "\n")
            let suffix = details.count > 40 ? "\n… +\(details.count - 40) more" : ""
            let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 420, height: 140))
            scrollView.hasVerticalScroller = true
            scrollView.borderType = .bezelBorder

            let textView = NSTextView(frame: scrollView.bounds)
            textView.isEditable = false
            textView.isSelectable = true
            textView.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
            textView.string = previewLines + suffix
            scrollView.documentView = textView

            alert.accessoryView = scrollView
        }

        let targetWindow = resolveHostWindow()
        if let targetWindow {
            targetWindow.orderFrontRegardless()
            targetWindow.makeKeyAndOrderFront(nil)
        }

        return await withCheckedContinuation { continuation in
            final class Box: @unchecked Sendable {
                var resolved = false
                var timer: Timer?
                weak var hostWindow: NSWindow?
                weak var alertWindow: NSWindow?
            }
            let box = Box()
            box.hostWindow = targetWindow
            box.alertWindow = alert.window

            let complete: @MainActor @Sendable (MCPConfirmationResult) -> Void = { result in
                guard !box.resolved else { return }
                box.resolved = true
                box.timer?.invalidate()
                box.timer = nil
                continuation.resume(returning: result)
            }

            let timer = Timer(timeInterval: Self.timeoutSeconds, repeats: false) { _ in
                MainActor.assumeIsolated {
                    if let host = box.hostWindow, let sheet = box.alertWindow {
                        host.endSheet(sheet, returnCode: .cancel)
                    } else {
                        if let win = box.alertWindow, win.isVisible {
                            win.close()
                        }
                        NSApp.abortModal()
                    }
                    complete(.timedOut)
                }
            }
            box.timer = timer
            RunLoop.main.add(timer, forMode: .common)

            if let targetWindow {
                alert.beginSheetModal(for: targetWindow) { response in
                    complete(response == .alertFirstButtonReturn ? .approved : .denied)
                }
            } else {
                let response = alert.runModal()
                complete(response == .alertFirstButtonReturn ? .approved : .denied)
            }
        }
    }

    private func resolveHostWindow() -> NSWindow? {
        func isUsable(_ window: NSWindow?) -> NSWindow? {
            guard let window, window.isVisible, !window.isMiniaturized, window.level == .normal else {
                return nil
            }
            return window
        }

        var candidate = isUsable(NSApp.keyWindow)
            ?? isUsable(NSApp.mainWindow)
            ?? NSApp.windows.first(where: { $0.isVisible && !$0.isMiniaturized && $0.title == "Melodica" })
            ?? NSApp.windows.first(where: { $0.isVisible && !$0.isMiniaturized && $0.level == .normal })

        while let sheet = candidate?.attachedSheet {
            candidate = sheet
        }
        return candidate
    }
}
#endif
