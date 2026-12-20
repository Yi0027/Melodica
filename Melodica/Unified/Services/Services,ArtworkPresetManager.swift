// Services,ArtworkPresetManager.swift
// Manages user-defined artwork preset groups and persists preset images in Application Support.

import Foundation
import Combine
import SwiftUI

#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

/// Stores and manages reusable artwork preset groups and their image files.
final class ArtworkPresetManager: ObservableObject {
    static let shared = ArtworkPresetManager()

    @Published var groups: [ArtworkPresetGroup] = []
    @Published var artworkVersion = 0

    private let fileURL: URL

    private init() {
        fileURL = AppStoragePaths.applicationSupportURL.appendingPathComponent("artwork_presets.json")
        load()
    }

    // MARK: - Groups

    /// Creates and persists a new empty artwork preset group.
    func addGroup(name: String) {
        _ = addGroupReturning(name: name)
    }

    /// Creates, persists, and returns a new empty artwork preset group.
    @discardableResult
    func addGroupReturning(name: String) -> ArtworkPresetGroup {
        let group = ArtworkPresetGroup(name: name)
        groups.append(group)
        save()
        return group
    }

    /// Renames an existing artwork preset group and persists the change.
    func renameGroup(_ group: ArtworkPresetGroup, to newName: String) {
        guard let idx = groups.firstIndex(where: { $0.id == group.id }) else { return }
        groups[idx].name = newName
        save()
    }

    /// Deletes a preset group and removes all of its stored image files from disk.
    func removeGroup(_ group: ArtworkPresetGroup) {
        for path in group.artworkPaths {
            let resolved = resolvedPath(for: path)
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: resolved))
        }

        groups.removeAll { $0.id == group.id }
        save()
    }

    /// Clears all preset groups and image files in memory and on disk.
    func resetAll() {
        groups.removeAll()
        try? FileManager.default.removeItem(at: presetsFolder())
        try? FileManager.default.removeItem(at: fileURL)
        DispatchQueue.main.async { [weak self] in
            self?.artworkVersion += 1
        }
    }

    // MARK: - Artwork

    /// Copies an image from a source path into the presets folder and adds it to the specified group.
    func addArtwork(_ sourcePath: String, to group: ArtworkPresetGroup) {
        _ = addArtwork(sourcePath, label: nil, to: group)
    }

    /// Copies an image from a source path with an optional label into the presets folder and returns the stored path.
    @discardableResult
    func addArtwork(_ sourcePath: String, label: String?, to group: ArtworkPresetGroup) -> String? {
        guard let savedPath = copyToPresetsFolder(sourcePath) else { return nil }

        guard let idx = groups.firstIndex(where: { $0.id == group.id }) else { return nil }
        groups[idx].artworkPaths.append(savedPath)
        let resolvedLabel = (label?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? URL(fileURLWithPath: sourcePath).deletingPathExtension().lastPathComponent
        let filename = URL(fileURLWithPath: savedPath).lastPathComponent
        var names = groups[idx].artworkNames ?? [:]
        names[filename] = resolvedLabel
        groups[idx].artworkNames = names
        save()
        return savedPath
    }

    /// Saves a platform image directly into the presets folder and adds it to the specified group.
    func addArtwork(image: PlatformImage, to group: ArtworkPresetGroup) {
        let destination = presetsFolder()
            .appendingPathComponent(UUID().uuidString + ".jpg")

        guard let jpeg = image.jpegData(compressionQuality: 0.8) else { return }
        try? jpeg.write(to: destination, options: .atomicWrite)

        guard let idx = groups.firstIndex(where: { $0.id == group.id }) else { return }
        groups[idx].artworkPaths.append(destination.path)
        save()
    }

    /// Removes a preset image from the group and deletes its file from disk.
    func removeArtwork(_ path: String, from group: ArtworkPresetGroup) {
        guard let idx = groups.firstIndex(where: { $0.id == group.id }) else { return }
        let resolved = resolvedPath(for: path)
        let filename = URL(fileURLWithPath: resolved).lastPathComponent
        groups[idx].artworkPaths.removeAll { $0 == path || resolvedPath(for: $0) == resolved }
        groups[idx].artworkNames?.removeValue(forKey: filename)

        try? FileManager.default.removeItem(at: URL(fileURLWithPath: resolved))

        save()
    }

    /// Replaces the entire preset groups collection (used by AI Recovery rollback).
    func replaceAll(_ newGroups: [ArtworkPresetGroup]) {
        groups = newGroups
        save()
    }

    /// Public accessor for the presets folder URL.
    func presetsFolderURL() -> URL {
        presetsFolder()
    }

    /// Re-anchors a stored preset path to the current sandbox container's presets directory.
    func resolvedPath(for storedPath: String) -> String {
        if FileManager.default.fileExists(atPath: storedPath) {
            return storedPath
        }
        let filename = URL(fileURLWithPath: storedPath).lastPathComponent
        guard !filename.isEmpty else { return storedPath }
        let candidate = presetsFolder().appendingPathComponent(filename).path
        if FileManager.default.fileExists(atPath: candidate) {
            return candidate
        }
        return candidate
    }

    /// Returns a re-anchored file URL for a stored preset path.
    func resolvedURL(for storedPath: String) -> URL {
        URL(fileURLWithPath: resolvedPath(for: storedPath))
    }

    // MARK: - Saving

    /// Encodes and writes the preset groups list to disk.
    private func save() {
        guard let data = try? JSONEncoder().encode(groups) else { return }
        try? data.write(to: fileURL, options: .atomicWrite)

        DispatchQueue.main.async { [weak self] in
            self?.artworkVersion += 1
        }
    }

    /// Loads preset groups from disk and re-anchors any stale sandbox container paths.
    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              var decoded = try? JSONDecoder().decode([ArtworkPresetGroup].self, from: data) else { return }

        var didReanchor = false
        for i in decoded.indices {
            for j in decoded[i].artworkPaths.indices {
                let oldPath = decoded[i].artworkPaths[j]
                let newPath = resolvedPath(for: oldPath)
                if newPath != oldPath {
                    decoded[i].artworkPaths[j] = newPath
                    didReanchor = true
                }
            }
        }
        groups = decoded
        if didReanchor {
            save()
        }
    }

    // MARK: - Files

    private func baseFolder() -> URL {
        AppStoragePaths.applicationSupportURL
    }

    private func presetsFolder() -> URL {
        let folder = baseFolder()
            .appendingPathComponent("artwork")
            .appendingPathComponent("presets")

        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Compresses and copies an external image file into the internal presets folder.
    private func copyToPresetsFolder(_ sourcePath: String) -> String? {
        let sourceURL = URL(fileURLWithPath: sourcePath)
        guard let image = PlatformImage.from(contentsOf: sourceURL) else { return nil }

        let destination = presetsFolder()
            .appendingPathComponent(UUID().uuidString + ".jpg")

        guard let jpeg = image.jpegData(compressionQuality: 0.8) else { return nil }

        try? jpeg.write(to: destination, options: .atomicWrite)

        return destination.path
    }
}
