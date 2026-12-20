// Services,M3UParser.swift
// Parses and exports M3U/M3U8 playlist files with relative and cross-device fallback path resolution.

import Foundation

/// Stateless parser and exporter for M3U and M3U8 playlist files.
nonisolated enum M3UParser {
    
    /// Reads and parses an M3U playlist file at the given URL into a playlist name and resolved track URLs.
    static func parse(_ url: URL, validateExistence: Bool = false) -> (name: String, urls: [URL]) {
        guard let content = (try? String(contentsOf: url, encoding: .utf8))
                ?? (try? String(contentsOf: url, encoding: .isoLatin1)) else {
            return (url.deletingPathExtension().lastPathComponent, [])
        }
        let baseDir = url.deletingLastPathComponent()
        let defaultName = url.deletingPathExtension().lastPathComponent
        return parseContent(content, baseDir: baseDir, defaultName: defaultName, validateExistence: validateExistence)
    }
    
    /// Parses raw M3U text content and resolves track file URLs relative to `baseDir`.
    static func parseContent(_ content: String, baseDir: URL, defaultName: String, validateExistence: Bool = false) -> (name: String, urls: [URL]) {
        var urls: [URL] = []
        var playlistName = defaultName
        
        let lines = content.components(separatedBy: .newlines)
        var i = 0
        
        while i < lines.count {
            let line = lines[i].trimmingCharacters(in: .whitespaces)
            
            if line.isEmpty { i += 1; continue }
            
            // Header
            if line.uppercased() == "#EXTM3U" { i += 1; continue }
            
            // Playlist name tag
            if line.uppercased().hasPrefix("#PLAYLIST:") {
                playlistName = line.replacingOccurrences(of: "#PLAYLIST:", with: "", options: .caseInsensitive)
                    .trimmingCharacters(in: .whitespaces)
                i += 1
                continue
            }
            
            // EXTINF — scan ahead for the next non-comment line (file path)
            if line.uppercased().hasPrefix("#EXTINF:") {
                i += 1
                while i < lines.count {
                    let pathLine = lines[i].trimmingCharacters(in: .whitespaces)
                    if pathLine.isEmpty {
                        i += 1
                        continue
                    }
                    if pathLine.hasPrefix("#") {
                        if pathLine.uppercased().hasPrefix("#PLAYLIST:") {
                            playlistName = pathLine.replacingOccurrences(of: "#PLAYLIST:", with: "", options: .caseInsensitive)
                                .trimmingCharacters(in: .whitespaces)
                        }
                        i += 1
                        continue
                    }
                    let trackURL = resolveURL(pathLine, baseDir: baseDir)
                    if !validateExistence || FileManager.default.fileExists(atPath: trackURL.path) {
                        urls.append(trackURL)
                    }
                    i += 1
                    break
                }
                continue
            }
            
            // Plain file path without EXTINF
            if !line.hasPrefix("#") {
                let trackURL = resolveURL(line, baseDir: baseDir)
                if !validateExistence || FileManager.default.fileExists(atPath: trackURL.path) {
                    urls.append(trackURL)
                }
            }
            
            i += 1
        }
        
        return (playlistName, urls)
    }
    
    /// Resolves a track path string (absolute, tilde, file URL, or relative) against `baseDir`.
    private static func resolveURL(_ path: String, baseDir: URL) -> URL {
        let trimmed = path.trimmingCharacters(in: .whitespaces)
        
        // Absolute path (with smart fallback for playlists moved across devices)
        if trimmed.hasPrefix("/") {
            let directURL = URL(fileURLWithPath: trimmed)
            if FileManager.default.fileExists(atPath: directURL.path) {
                return directURL
            }
            let filename = directURL.lastPathComponent
            let nearbyURL = baseDir.appendingPathComponent(filename)
            if FileManager.default.fileExists(atPath: nearbyURL.path) {
                return nearbyURL
            }
            let docsURL = AppStoragePaths.documentsURL.appendingPathComponent(filename)
            if FileManager.default.fileExists(atPath: docsURL.path) {
                return docsURL
            }
            return directURL
        }
        
        // Home directory
        if trimmed.hasPrefix("~") {
            return URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath)
        }
        
        // file:// URL
        if trimmed.hasPrefix("file://") {
            return URL(string: trimmed) ?? URL(fileURLWithPath: trimmed)
        }
        
        // Relative path supporting ../ and ./
        if trimmed.contains("..") || trimmed.hasPrefix("./") {
            return URL(fileURLWithPath: trimmed, relativeTo: baseDir).absoluteURL
        }
        
        // Standard relative path
        return baseDir.appendingPathComponent(trimmed)
    }
    
    /// Exports a playlist and its tracks to an M3U file at `url`.
    static func export(playlist: (name: String, tracks: [Track]), to url: URL, useAbsolutePaths: Bool = true) {
        var lines: [String] = []
        lines.append("#EXTM3U")
        lines.append("#PLAYLIST: \(playlist.name)")
        
        for track in playlist.tracks {
            lines.append("#EXTINF:\(Int(track.duration)),\(track.artist) - \(track.title)")
            
            if useAbsolutePaths {
                lines.append(track.url.path)
            } else {
                let saveDir = url.deletingLastPathComponent()
                let prefix = saveDir.path.hasSuffix("/") ? saveDir.path : saveDir.path + "/"
                if track.url.path.hasPrefix(prefix) {
                    let relative = String(track.url.path.dropFirst(prefix.count))
                    lines.append(relative)
                } else {
                    lines.append(track.url.path)
                }
            }
        }
        
        let content = lines.joined(separator: "\n")
        try? content.write(to: url, atomically: true, encoding: .utf8)
    }
}
