// Services,SecurityScopeManager.swift
// Thread-safe reference-counted manager for security-scoped URLs and bookmarks in the App Sandbox.

import Foundation
import os

/// Reference-counted manager for starting, stopping, and persisting security-scoped resource access.
public nonisolated final class SecurityScopeManager: @unchecked Sendable {
    public nonisolated static let shared = SecurityScopeManager()

    private let lock = NSLock()
    private var accessedURLs: [URL: Int] = [:]

    private init() {}

    /// Starts accessing a security-scoped URL with thread-safe reference counting.
    @discardableResult
    public nonisolated func startAccessing(_ url: URL) -> Bool {
        let key = url.standardizedFileURL
        lock.lock()
        defer { lock.unlock() }

        if let count = accessedURLs[key] {
            accessedURLs[key] = count + 1
            return true
        }

        let success = url.startAccessingSecurityScopedResource()
        if success {
            accessedURLs[key] = 1
        }
        return success
    }

    /// Stops accessing a security-scoped URL when its reference count reaches zero.
    public nonisolated func stopAccessing(_ url: URL) {
        let key = url.standardizedFileURL
        lock.lock()
        defer { lock.unlock() }

        guard let count = accessedURLs[key] else { return }
        if count <= 1 {
            accessedURLs.removeValue(forKey: key)
            url.stopAccessingSecurityScopedResource()
        } else {
            accessedURLs[key] = count - 1
        }
    }

    /// Creates a persistent security-scoped bookmark Data payload for a URL.
    public nonisolated func createBookmark(for url: URL) -> Data? {
        do {
            #if os(macOS)
            let options: URL.BookmarkCreationOptions = .withSecurityScope
            #else
            // On iOS, pass empty options for security-scoped bookmarks as per Apple documentation.
            // .minimalBookmark strips all security scoping and breaks persistence across reboots.
            let options: URL.BookmarkCreationOptions = []
            #endif
            return try url.bookmarkData(
                options: options,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        } catch {
            return try? url.bookmarkData(
                options: [],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        }
    }

    /// Resolves a security-scoped bookmark into a usable URL and staleness flag.
    public nonisolated func resolveBookmark(data: Data) -> (url: URL, isStale: Bool)? {
        var isStale = false
        do {
            #if os(macOS)
            let options: URL.BookmarkResolutionOptions = .withSecurityScope
            #else
            let options: URL.BookmarkResolutionOptions = .withoutUI
            #endif
            let url = try URL(
                resolvingBookmarkData: data,
                options: options,
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
            return (url, isStale)
        } catch {
            #if os(iOS)
            if let fallbackURL = try? URL(
                resolvingBookmarkData: data,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                return (fallbackURL, isStale)
            }
            #endif
            return nil
        }
    }

    /// Stops accessing all active security-scoped resources on app exit or library reset.
    public nonisolated func stopAccessingAll() {
        lock.lock()
        defer { lock.unlock() }

        for (url, _) in accessedURLs {
            url.stopAccessingSecurityScopedResource()
        }
        accessedURLs.removeAll()
    }
}
