// MCP,MCPSecurityPolicy.swift
// Evaluates permission modes, enabled tool groups, folder/playlist privacy rules, and confirmation triggers.

#if os(macOS)
import Foundation

/// Thread-safe value object evaluating authorization and privacy boundaries for each MCP request.
nonisolated struct MCPSecurityPolicy: Sendable {
    let config: MCPBridgeConfig
    let hiddenWatchedFolders: [String]
    let authorizedWatchedFolders: [String]

    init(
        config: MCPBridgeConfig,
        hiddenWatchedFolders: [String],
        authorizedWatchedFolders: [String]
    ) {
        self.config = config
        self.hiddenWatchedFolders = hiddenWatchedFolders.map(Self.normalizePathPrefix)
        self.authorizedWatchedFolders = authorizedWatchedFolders.map(Self.normalizePathPrefix)
    }

    // MARK: - Tool-Level Authorization

    func authorizeTool(_ def: MCPToolDefinition) -> Result<Void, MCPError> {
        guard config.enabledToolGroups.contains(def.group) else {
            return .failure(.permissionDenied("Tool group '\(def.group.rawValue)' is disabled in Melodica MCP Bridge Permissions."))
        }

        if def.isMutating {
            switch config.permissionMode {
            case .readOnly:
                return .failure(.permissionDenied("MCP Bridge is currently in Read-Only mode. Tool '\(def.name)' is blocked."))
            case .safeWrite:
                if def.isDestructive && !config.allowPlaylistDeletion {
                    return .failure(.permissionDenied("Destructive tool '\(def.name)' requires enabling 'Allow deleting playlists & smart playlists' or switching to Full Read / Write."))
                }
                if def.writesToDisk && def.confirmCategory == .tagDiskWrites && !config.allowTagDiskWrites {
                    return .failure(.permissionDenied("Writing tags to audio files on disk is disabled in MCP Bridge Permissions."))
                }
                if def.writesToDisk && def.confirmCategory == .m3uExport && !config.allowM3UExport {
                    return .failure(.permissionDenied("Exporting .m3u8 files on disk is disabled in MCP Bridge Permissions."))
                }
                if def.requiresUISettingsControl && !config.allowUIAndSettingsControl {
                    return .failure(.permissionDenied("Controlling App UI & Settings is disabled in MCP Bridge Permissions."))
                }
            case .fullReadWrite:
                if def.isDestructive && !config.allowPlaylistDeletion {
                    return .failure(.permissionDenied("Deleting playlists & smart playlists is disabled in MCP Bridge Permissions."))
                }
                if def.writesToDisk && def.confirmCategory == .tagDiskWrites && !config.allowTagDiskWrites {
                    return .failure(.permissionDenied("Writing tags to audio files on disk is disabled in MCP Bridge Permissions."))
                }
                if def.writesToDisk && def.confirmCategory == .m3uExport && !config.allowM3UExport {
                    return .failure(.permissionDenied("Exporting .m3u8 files on disk is disabled in MCP Bridge Permissions."))
                }
                if def.requiresUISettingsControl && !config.allowUIAndSettingsControl {
                    return .failure(.permissionDenied("Controlling App UI & Settings is disabled in MCP Bridge Permissions."))
                }
            }
        }

        return .success(())
    }

    // MARK: - Path & Privacy Scope

    func isTrackVisible(_ track: Track) -> Bool {
        isPathVisible(track.url.path)
    }

    func isPathVisible(_ rawPath: String) -> Bool {
        let path = Self.normalizePath(rawPath)
        if config.privacy.respectHiddenWatchedFolders {
            for hiddenPrefix in hiddenWatchedFolders where Self.path(path, isInsidePrefix: hiddenPrefix) {
                return false
            }
        }
        for blocked in config.privacy.blockedFolders where Self.matchesRule(path: path, rule: blocked) {
            return false
        }
        for blockedFile in config.privacy.blockedFiles where Self.matchesFileRule(path: path, rule: blockedFile) {
            return false
        }
        return true
    }

    func isTrackMetadataOnly(_ track: Track) -> Bool {
        isPathMetadataOnly(track.url.path)
    }

    func isPathMetadataOnly(_ rawPath: String) -> Bool {
        let path = Self.normalizePath(rawPath)
        if config.privacy.metadataOnlyFolders.contains(where: { Self.matchesRule(path: path, rule: $0) }) {
            return true
        }
        return config.privacy.metadataOnlyFiles.contains(where: { Self.matchesFileRule(path: path, rule: $0) })
    }

    func isPlaylistVisible(name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return !config.privacy.blockedPlaylists.contains {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(trimmed) == .orderedSame
        }
    }

    func isPathInsideAuthorizedFolder(_ rawPath: String) -> Bool {
        let path = Self.normalizePath(rawPath)
        guard !authorizedWatchedFolders.isEmpty else { return false }
        return authorizedWatchedFolders.contains { prefix in
            Self.path(path, isInsidePrefix: prefix)
        }
    }

    func isPathReadableForExternalFile(_ rawPath: String) -> Bool {
        let path = Self.normalizePath(rawPath)
        guard isPathVisible(path), !isPathMetadataOnly(path) else {
            return false
        }
        if !authorizedWatchedFolders.isEmpty {
            return isPathInsideAuthorizedFolder(path)
        }
        return true
    }

    func canWriteToPath(_ rawPath: String) -> Bool {
        let path = Self.normalizePath(rawPath)
        guard isPathVisible(path), !isPathMetadataOnly(path) else {
            return false
        }

        // Must reside inside an already authorized watched folder when watched folders exist
        if !authorizedWatchedFolders.isEmpty {
            let insideAuthorized = authorizedWatchedFolders.contains { prefix in
                Self.path(path, isInsidePrefix: prefix)
            }
            guard insideAuthorized else { return false }
        }

        let allowedFolders = config.privacy.allowedWriteFolders
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let allowedFiles = config.privacy.allowedWriteFiles
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !allowedFolders.isEmpty || !allowedFiles.isEmpty {
            let folderAllowed = allowedFolders.contains { Self.matchesRule(path: path, rule: $0) }
            let fileAllowed = allowedFiles.contains { Self.matchesFileRule(path: path, rule: $0) }
            return folderAllowed || fileAllowed
        }

        return true
    }

    func confirmationReasons(
        for def: MCPToolDefinition,
        targetPaths: [String] = [],
        targetPlaylists: [String] = []
    ) -> [String] {
        var reasons: [String] = []

        if let cat = def.confirmCategory, config.privacy.confirmCategories.contains(cat) {
            reasons.append(NSLocalizedString(cat.titleKey, comment: ""))
        }

        for rawPath in targetPaths {
            let path = Self.normalizePath(rawPath)
            if config.privacy.confirmFolders.contains(where: { Self.matchesRule(path: path, rule: $0) }) {
                reasons.append("Protected folder: \(URL(fileURLWithPath: path).deletingLastPathComponent().lastPathComponent)")
                break
            }
        }

        for rawPath in targetPaths {
            let path = Self.normalizePath(rawPath)
            if config.privacy.confirmFiles.contains(where: { Self.matchesFileRule(path: path, rule: $0) }) {
                reasons.append("Protected file: \(URL(fileURLWithPath: path).lastPathComponent)")
                break
            }
        }

        for playlistName in targetPlaylists {
            if config.privacy.confirmPlaylists.contains(where: { $0.caseInsensitiveCompare(playlistName) == .orderedSame }) {
                reasons.append("Protected playlist: \(playlistName)")
                break
            }
        }

        return reasons
    }

    // MARK: - Path Helpers

    private static func normalizePath(_ raw: String) -> String {
        URL(fileURLWithPath: raw).standardizedFileURL.path
    }

    private static func normalizePathPrefix(_ raw: String) -> String {
        let std = normalizePath(raw)
        return std.hasSuffix("/") ? std : std + "/"
    }

    private static func path(_ path: String, isInsidePrefix prefix: String) -> Bool {
        let cleanPrefix = prefix.hasSuffix("/") ? String(prefix.dropLast()) : prefix
        return path == cleanPrefix || path.hasPrefix(prefix)
    }

    private static func matchesRule(path: String, rule: String) -> Bool {
        let trimmed = rule.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        if trimmed.hasPrefix("/") || trimmed.hasPrefix("~") {
            let expanded = (trimmed as NSString).expandingTildeInPath
            let prefix = normalizePathPrefix(expanded)
            return Self.path(path, isInsidePrefix: prefix)
        }

        // Relative segment or folder name match
        let lowerPath = path.lowercased()
        let lowerRule = trimmed.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !lowerRule.isEmpty else { return false }
        return lowerPath.contains("/\(lowerRule)/") || lowerPath.hasSuffix("/\(lowerRule)")
    }

    private static func matchesFileRule(path: String, rule: String) -> Bool {
        let trimmed = rule.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        if trimmed.hasPrefix("/") || trimmed.hasPrefix("~") {
            let expanded = (trimmed as NSString).expandingTildeInPath
            return normalizePath(expanded) == path
        }

        let fileName = URL(fileURLWithPath: path).lastPathComponent
        return fileName.caseInsensitiveCompare(trimmed) == .orderedSame
    }
}
#endif
