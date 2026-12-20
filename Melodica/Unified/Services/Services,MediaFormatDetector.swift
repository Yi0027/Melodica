// Services,MediaFormatDetector.swift
// Two-level native media format detection (magic-byte container inspection + cached AVFoundation track classification)
// and symlink alias bridge for files whose container does not match their filename extension.

import AVFoundation
import CoreMedia
import CryptoKit
import Foundation

// MARK: - Models

/// Canonical underlying container format detected from file magic bytes and header atoms.
nonisolated enum MediaContainerFormat: String, Codable, Sendable, Equatable {
    case mp3
    case flac
    case ogg
    case opus
    case mp4
    case m4a
    case m4v
    case mov
    case aac
    case unsupported

    /// Canonical filename extension expected by CoreAudio / AVFoundation for this container.
    var canonicalExtension: String {
        switch self {
        case .mp3: return "mp3"
        case .flac: return "flac"
        case .ogg: return "ogg"
        case .opus: return "opus"
        case .mp4: return "mp4"
        case .m4a: return "m4a"
        case .m4v: return "m4v"
        case .mov: return "mov"
        case .aac: return "aac"
        case .unsupported: return ""
        }
    }

    /// Returns `true` if the container is an ISO Base Media File Format / QuickTime family container.
    var isISOBMFF: Bool {
        switch self {
        case .mp4, .m4a, .m4v, .mov: return true
        default: return false
        }
    }

    /// Returns `true` if Melodica supports this container format.
    var isSupported: Bool {
        self != .unsupported
    }

    /// Returns `true` when the given lowercase filename extension natively opens in CoreAudio / AVFoundation as this container.
    func matchesExtension(_ ext: String) -> Bool {
        let lower = ext.lowercased()
        switch self {
        case .mp3: return lower == "mp3"
        case .flac: return lower == "flac"
        case .ogg: return lower == "ogg" || lower == "oga"
        case .opus: return lower == "opus" || lower == "ogg"
        case .aac: return lower == "aac"
        case .m4a: return lower == "m4a" || lower == "mp4"
        case .mp4: return lower == "mp4" || lower == "m4a" || lower == "m4v"
        case .m4v: return lower == "m4v" || lower == "mp4" || lower == "m4a"
        case .mov: return lower == "mov"
        case .unsupported: return false
        }
    }
}

/// High-level media content classification separating audio-only, video-with-audio, and video-only files.
nonisolated enum MediaContentKind: String, Codable, Sendable, Equatable {
    case audioOnly
    case videoWithAudio
    case videoOnly
    case unsupported

    /// Returns `true` if the file contains a playable audio stream.
    var hasPlayableAudio: Bool {
        self == .audioOnly || self == .videoWithAudio
    }

    /// Returns `true` if the file contains a genuine motion video stream (excluding static cover art).
    var hasRealVideo: Bool {
        self == .videoWithAudio || self == .videoOnly
    }
}

/// Cached two-level inspection record invalidated automatically by file size and modification timestamp.
nonisolated struct MediaInspectionResult: Codable, Sendable, Equatable {
    let container: MediaContainerFormat
    let contentKind: MediaContentKind
    let fileSize: Int64
    let modificationTime: TimeInterval
}

// MARK: - Disk Cache

/// Persistent SQLite3-backed cache for two-level media inspection results.
actor MediaInspectionCache {
    static let shared = MediaInspectionCache()

    private let legacyCacheURL: URL
    private var entries: [String: MediaInspectionResult] = [:]
    private var missingPaths: Set<String> = []
    private var dirtyPaths: Set<String> = []
    private var removedPaths: Set<String> = []
    private var didMigrateLegacyJSON = false
    private var saveTask: Task<Void, Never>?

    private init() {
        self.legacyCacheURL = AppStoragePaths.cachesURL.appendingPathComponent("media_format_cache.json")
    }

    private func migrateLegacyIfNeeded() {
        guard !didMigrateLegacyJSON else { return }
        didMigrateLegacyJSON = true
        let fm = FileManager.default
        guard fm.fileExists(atPath: legacyCacheURL.path) else { return }

        if !MelodicaDatabase.shared.hasMediaFormatRows(),
           let data = try? Data(contentsOf: legacyCacheURL),
           let decoded = try? JSONDecoder().decode([String: MediaInspectionResult].self, from: data),
           !decoded.isEmpty {
            let items = decoded.map { (path: $0.key, result: $0.value) }
            MelodicaDatabase.shared.upsertMediaFormatBatch(items)
            entries = decoded
        }
        try? fm.removeItem(at: legacyCacheURL)
    }

    func get(for path: String, size: Int64, mtime: TimeInterval) -> MediaInspectionResult? {
        migrateLegacyIfNeeded()
        let cached: MediaInspectionResult? = {
            if let hit = entries[path] { return hit }
            if removedPaths.contains(path) || missingPaths.contains(path) { return nil }
            if let fetched = MelodicaDatabase.shared.fetchMediaFormat(forPath: path) {
                entries[path] = fetched
                return fetched
            }
            missingPaths.insert(path)
            return nil
        }()

        guard let cached else { return nil }
        guard cached.fileSize == size && abs(cached.modificationTime - mtime) < 0.5 else {
            return nil
        }
        return cached
    }

    func set(_ result: MediaInspectionResult, for path: String) {
        migrateLegacyIfNeeded()
        if entries[path] == result { return }
        entries[path] = result
        missingPaths.remove(path)
        removedPaths.remove(path)
        dirtyPaths.insert(path)
        scheduleSave()
    }

    func invalidate(for path: String) {
        migrateLegacyIfNeeded()
        entries.removeValue(forKey: path)
        dirtyPaths.remove(path)
        missingPaths.insert(path)
        removedPaths.insert(path)
        scheduleSave()
    }

    func flushNow() {
        saveTask?.cancel()
        saveTask = nil
        persistPending()
    }

    func clear() {
        saveTask?.cancel()
        saveTask = nil
        entries.removeAll()
        missingPaths.removeAll()
        dirtyPaths.removeAll()
        removedPaths.removeAll()
        didMigrateLegacyJSON = true
        MelodicaDatabase.shared.clearMediaFormatCache()
        try? FileManager.default.removeItem(at: legacyCacheURL)
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            await self?.persistPending()
        }
    }

    private func persistPending() {
        let toRemove = Array(removedPaths)
        let toUpsert = dirtyPaths.compactMap { path -> (path: String, result: MediaInspectionResult)? in
            guard let res = entries[path] else { return nil }
            return (path: path, result: res)
        }
        removedPaths.removeAll()
        dirtyPaths.removeAll()

        if !toRemove.isEmpty {
            MelodicaDatabase.shared.deleteMediaFormats(paths: toRemove)
        }
        if !toUpsert.isEmpty {
            MelodicaDatabase.shared.upsertMediaFormatBatch(toUpsert)
        }
    }
}

// MARK: - MediaFormatDetector

/// Provides fast magic-byte container detection, cached AVFoundation video/audio classification,
/// and symlink alias resolution so renamed or mis-extensioned media files work across CoreAudio and AVFoundation.
nonisolated enum MediaFormatDetector {

    // MARK: - Candidate Extension Sets

    static let candidateAudioExtensions: Set<String> = ["mp3", "flac", "m4a", "aac", "opus", "ogg"]
    static let candidateVideoExtensions: Set<String> = ["mp4", "m4v", "mov"]
    static let candidateMediaExtensions: Set<String> = candidateAudioExtensions.union(candidateVideoExtensions)

    private static func fourCC(_ s: StaticString) -> FourCharCode {
        precondition(s.utf8CodeUnitCount == 4)
        let bytes = s.utf8Start
        return (FourCharCode(bytes[0]) << 24)
             | (FourCharCode(bytes[1]) << 16)
             | (FourCharCode(bytes[2]) << 8)
             |  FourCharCode(bytes[3])
    }

    private static let stillImageCodecs: Set<FourCharCode> = [
        kCMVideoCodecType_JPEG,
        kCMVideoCodecType_JPEG_OpenDML,
        fourCC("png "),
        fourCC("tiff"),
        fourCC("gif "),
        fourCC("bmp ")
    ]

    // MARK: - URL Normalization

    /// Strips any virtual `#cue_...` fragment to obtain the backing file URL on disk.
    static func realFileURL(from url: URL) -> URL {
        if let fragment = url.fragment, fragment.hasPrefix("cue_") {
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            components?.fragment = nil
            return components?.url ?? url
        }
        return url
    }

    // MARK: - Level 1: Fast Magic-Byte Detection

    /// Detects the true underlying media container format from file header bytes (~5 us).
    /// Explicitly rejects WAV, AIFF/AIFC, CAF, and Matroska/WebM containers even when renamed.
    static func detectContainer(for url: URL) -> MediaContainerFormat {
        let realURL = realFileURL(from: url)
        guard let fh = try? FileHandle(forReadingFrom: realURL) else { return .unsupported }
        defer { try? fh.close() }
        guard let head = try? fh.read(upToCount: 4096), !head.isEmpty else { return .unsupported }

        // 1. Explicitly excluded containers (no WAV/AIFF/CAF/MKV architecture in Melodica)
        if isExplicitlyExcludedHeader(head) {
            return .unsupported
        }

        // 2. FLAC: "fLaC"
        if head.count >= 4,
           head[0] == 0x66, head[1] == 0x4C, head[2] == 0x61, head[3] == 0x43 {
            return .flac
        }

        // 3. Ogg: "OggS"
        if head.count >= 4,
           head[0] == 0x4F, head[1] == 0x67, head[2] == 0x67, head[3] == 0x53 {
            let scan = head.prefix(512)
            if scan.range(of: Data("OpusHead".utf8)) != nil { return .opus }
            if scan.range(of: Data("vorbis".utf8)) != nil { return .ogg }
            if scan.range(of: Data("fLaC".utf8)) != nil { return .unsupported }
            return realURL.pathExtension.lowercased() == "opus" ? .opus : .ogg
        }

        // 4. ISO-BMFF: "ftyp" at byte 4
        let ext = realURL.pathExtension.lowercased()
        if head.count >= 12,
           head[4] == 0x66, head[5] == 0x74, head[6] == 0x79, head[7] == 0x70 {
            return detectISOBMFFBrand(head: head, pathExtension: ext)
        }

        // 5. Legacy QuickTime (moov/mdat/wide/free/skip/pnot without ftyp)
        if head.count >= 8, ext == "mov" {
            let atomType = String(data: head[4..<8], encoding: .isoLatin1) ?? ""
            if ["moov", "mdat", "wide", "free", "skip", "pnot"].contains(atomType) {
                return .mov
            }
        }

        // 6. ID3v2 header ("ID3") — verify payload right after ID3v2 tag (catches rare ID3-wrapped FLAC or ADTS AAC)
        if head.count >= 10,
           head[0] == 0x49, head[1] == 0x44, head[2] == 0x33,
           head[3] >= 2, head[3] <= 4, head[4] != 0xFF {
            let tagSize = (UInt64(head[6] & 0x7F) << 21)
                        | (UInt64(head[7] & 0x7F) << 14)
                        | (UInt64(head[8] & 0x7F) << 7)
                        |  UInt64(head[9] & 0x7F)
            let footerSize: UInt64 = (head[5] & 0x10) != 0 ? 10 : 0
            let payloadOffset = 10 + tagSize + footerSize

            if (try? fh.seek(toOffset: payloadOffset)) != nil,
               let tail = try? fh.read(upToCount: 16),
               tail.count >= 4 {
                if tail[0] == 0x66, tail[1] == 0x4C, tail[2] == 0x61, tail[3] == 0x43 {
                    return .flac
                }
                if tail[0] == 0xFF, (tail[1] & 0xF6) == 0xF0 {
                    return .aac
                }
            }
            return .mp3
        }

        // 7. Raw ADTS AAC vs raw MPEG Audio (MP3)
        if head.count >= 7, head[0] == 0xFF, (head[1] & 0xF6) == 0xF0 {
            return .aac
        }

        if let mpegContainer = detectRawMPEGContainer(in: head) {
            return mpegContainer
        }

        return .unsupported
    }

    // MARK: - Level 1 Helpers

    private static func isExplicitlyExcludedHeader(_ head: Data) -> Bool {
        // RIFF / WAVE
        if head.count >= 12,
           head[0] == 0x52, head[1] == 0x49, head[2] == 0x46, head[3] == 0x46,
           head[8] == 0x57, head[9] == 0x41, head[10] == 0x56, head[11] == 0x45 {
            return true
        }
        // FORM / AIFF or AIFC
        if head.count >= 12,
           head[0] == 0x46, head[1] == 0x4F, head[2] == 0x52, head[3] == 0x4D,
           head[8] == 0x41, head[9] == 0x49, head[10] == 0x46,
           (head[11] == 0x46 || head[11] == 0x43) {
            return true
        }
        // CoreAudio Format "caff"
        if head.count >= 4,
           head[0] == 0x63, head[1] == 0x61, head[2] == 0x66, head[3] == 0x66 {
            return true
        }
        // EBML (Matroska / WebM)
        if head.count >= 4,
           head[0] == 0x1A, head[1] == 0x45, head[2] == 0xDF, head[3] == 0xA3 {
            return true
        }
        return false
    }

    private static func detectISOBMFFBrand(head: Data, pathExtension ext: String) -> MediaContainerFormat {
        let majorBrand = String(data: head[8..<12], encoding: .isoLatin1) ?? ""

        // Parse compatible brands from ftyp box (bytes 16..<min(boxSize, head.count))
        let boxSize = Int((UInt32(head[0]) << 24) | (UInt32(head[1]) << 16) | (UInt32(head[2]) << 8) | UInt32(head[3]))
        let ftypEnd = min(head.count, max(16, boxSize))
        var compatibleBrands: Set<String> = []
        var offset = 16
        while offset + 4 <= ftypEnd {
            if let brand = String(data: head[offset..<(offset + 4)], encoding: .isoLatin1) {
                compatibleBrands.insert(brand)
            }
            offset += 4
        }

        switch majorBrand {
        case "qt  ":
            return .mov
        case "M4V ", "M4VH", "M4VP":
            return .m4v
        case "M4A ", "M4B ":
            return .m4a
        default:
            if ext == "mov", compatibleBrands.contains("qt  ") {
                return .mov
            }
            if ext == "m4v" {
                return .m4v
            }
            if ext == "m4a", compatibleBrands.contains("M4A ") || compatibleBrands.contains("M4B ") {
                return .m4a
            }
            return .mp4
        }
    }

    private static func detectRawMPEGContainer(in head: Data) -> MediaContainerFormat? {
        // Fast check at offset 0 for valid MPEG Audio Layer I/II/III frame header
        if isValidMPEGFrameHeader(head, at: 0) != nil {
            return .mp3
        }

        // Scan up to 2048 bytes for files with leading zero padding before first MPEG sync
        let limit = min(head.count - 4, 2048)
        guard limit > 0 else { return nil }

        var allPrecedingZero = true
        for i in 0..<limit {
            if let frameLen = isValidMPEGFrameHeader(head, at: i) {
                if allPrecedingZero {
                    return .mp3
                }
                let nextOffset = i + frameLen
                if nextOffset + 4 <= head.count, isValidMPEGFrameHeader(head, at: nextOffset) != nil {
                    return .mp3
                }
            }
            if head[i] != 0 {
                allPrecedingZero = false
            }
        }
        return nil
    }

    /// Validates an MPEG Audio (Layer I/II/III) 4-byte frame header at `offset` and returns its frame byte size if computable.
    private static func isValidMPEGFrameHeader(_ data: Data, at offset: Int) -> Int? {
        guard offset + 4 <= data.count else { return nil }
        let b0 = data[offset]
        let b1 = data[offset + 1]
        let b2 = data[offset + 2]

        guard b0 == 0xFF, (b1 & 0xE0) == 0xE0 else { return nil }
        let versionBits = (b1 >> 3) & 0x03   // 1 = reserved
        let layerBits = (b1 >> 1) & 0x03     // 0 = reserved (ADTS uses 0)
        let bitrateIdx = (b2 >> 4) & 0x0F    // 0 = free, 15 = bad
        let sampleRateIdx = (b2 >> 2) & 0x03 // 3 = reserved

        guard versionBits != 1,
              layerBits != 0,
              bitrateIdx != 0, bitrateIdx != 0x0F,
              sampleRateIdx != 3 else {
            return nil
        }

        // Compute MPEG frame length to allow validating consecutive frames
        let sampleRates: [Int]
        switch versionBits {
        case 3: sampleRates = [44100, 48000, 32000]  // MPEG 1
        case 2: sampleRates = [22050, 24000, 16000]  // MPEG 2
        default: sampleRates = [11025, 12000, 8000]  // MPEG 2.5
        }
        let sampleRate = sampleRates[Int(sampleRateIdx)]
        let padding = Int((b2 >> 1) & 0x01)

        if layerBits == 1 { // Layer III (MP3)
            let bitratesV1 = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320]
            let bitratesV2 = [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160]
            let kbps = (versionBits == 3) ? bitratesV1[Int(bitrateIdx)] : bitratesV2[Int(bitrateIdx)]
            let factor = (versionBits == 3) ? 144 : 72
            return max(4, (factor * kbps * 1000) / sampleRate + padding)
        } else if layerBits == 2 { // Layer II
            let bitratesV1 = [0, 32, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384]
            let bitratesV2 = [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160]
            let kbps = (versionBits == 3) ? bitratesV1[Int(bitrateIdx)] : bitratesV2[Int(bitrateIdx)]
            return max(4, (144 * kbps * 1000) / sampleRate + padding)
        } else { // Layer I
            let bitratesV1 = [0, 32, 64, 96, 128, 160, 192, 224, 256, 288, 320, 352, 384, 416, 448]
            let bitratesV2 = [0, 32, 48, 56, 64, 80, 96, 112, 128, 144, 160, 176, 192, 224, 256]
            let kbps = (versionBits == 3) ? bitratesV1[Int(bitrateIdx)] : bitratesV2[Int(bitrateIdx)]
            return max(4, ((12 * kbps * 1000) / sampleRate + padding) * 4)
        }
    }

    // MARK: - Symlink Alias Bridge

    private static var aliasesDirectoryURL: URL {
        AppStoragePaths.cachesURL.appendingPathComponent("MediaAliases", isDirectory: true)
    }

    /// Returns a URL whose extension matches the file's real container format.
    /// Returns `url` directly when its extension already matches; otherwise creates or reuses
    /// a deterministic symlink in `Caches/Melodica/MediaAliases/` pointing to the original file.
    static func preferredReadableURL(for url: URL, container: MediaContainerFormat? = nil) -> URL {
        let realURL = realFileURL(from: url)
        let detected = container ?? detectContainer(for: realURL)
        guard detected.isSupported else { return realURL }

        let currentExt = realURL.pathExtension.lowercased()
        if detected.matchesExtension(currentExt) {
            return realURL
        }

        return ensureSymlinkAlias(for: realURL, extension: detected.canonicalExtension) ?? realURL
    }

    private static func ensureSymlinkAlias(for realURL: URL, extension targetExt: String) -> URL? {
        guard !targetExt.isEmpty else { return nil }
        let standardized = realURL.standardizedFileURL
        let pathData = Data(standardized.path.utf8)
        let hash = SHA256.hash(data: pathData)
            .prefix(12)
            .map { String(format: "%02x", $0) }
            .joined()

        let dir = aliasesDirectoryURL
        let aliasURL = dir.appendingPathComponent("\(hash).\(targetExt)")
        let fm = FileManager.default

        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

        if let existingDest = try? fm.destinationOfSymbolicLink(atPath: aliasURL.path) {
            let destPath = URL(fileURLWithPath: existingDest, relativeTo: dir).standardizedFileURL.path
            if destPath == standardized.path {
                return aliasURL
            }
            try? fm.removeItem(at: aliasURL)
        } else if fm.fileExists(atPath: aliasURL.path) {
            try? fm.removeItem(at: aliasURL)
        }

        do {
            try fm.createSymbolicLink(at: aliasURL, withDestinationURL: standardized)
            return aliasURL
        } catch {
            return nil
        }
    }

    /// Opens an `AVAudioFile` after verifying container magic bytes and resolving any mismatched extension via symlink alias.
    /// Returns `nil` for explicitly excluded formats (WAV/AIFF/CAF) or unreadable/non-audio files.
    static func openAudioFile(for url: URL) -> AVAudioFile? {
        let realURL = realFileURL(from: url)
        let container = detectContainer(for: realURL)
        guard container.isSupported else { return nil }

        let readableURL = preferredReadableURL(for: realURL, container: container)
        if let file = try? AVAudioFile(forReading: readableURL) {
            return file
        }

        // Edge case: e.g. M4A containing AAC/ALAC with a canonical extension mismatch under ISO-BMFF
        if readableURL == realURL,
           realURL.pathExtension.lowercased() != container.canonicalExtension,
           let strictAlias = ensureSymlinkAlias(for: realURL, extension: container.canonicalExtension),
           let file = try? AVAudioFile(forReading: strictAlias) {
            return file
        }

        return nil
    }

    /// Throwing variant of `openAudioFile(for:)` preserving the underlying error on failure.
    static func openAudioFileThrowing(for url: URL) throws -> AVAudioFile {
        let realURL = realFileURL(from: url)
        let container = detectContainer(for: realURL)
        guard container.isSupported else {
            throw NSError(
                domain: "MediaFormatDetector",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Unsupported media container format"]
            )
        }
        let readableURL = preferredReadableURL(for: realURL, container: container)
        do {
            return try AVAudioFile(forReading: readableURL)
        } catch {
            if readableURL == realURL,
               realURL.pathExtension.lowercased() != container.canonicalExtension,
               let strictAlias = ensureSymlinkAlias(for: realURL, extension: container.canonicalExtension) {
                return try AVAudioFile(forReading: strictAlias)
            }
            throw error
        }
    }

    // MARK: - Level 2: Native AVFoundation Inspection (Cached)

    /// Evaluates whether an `AVAssetTrack` represents real motion video (excluding embedded cover artwork frames).
    static func isRealVideoTrack(_ track: AVAssetTrack) async -> Bool {
        guard (try? await track.load(.isPlayable)) == true else { return false }
        let size = (try? await track.load(.naturalSize)) ?? .zero
        guard size.width > 0 && size.height > 0 else { return false }

        let fps = (try? await track.load(.nominalFrameRate)) ?? 0
        let durationSeconds = (try? await track.load(.timeRange))?.duration.seconds ?? 0
        let descs = (try? await track.load(.formatDescriptions)) ?? []

        if let firstDesc = descs.first {
            let subType = CMFormatDescriptionGetMediaSubType(firstDesc)
            if stillImageCodecs.contains(subType) && (fps <= 1.0 || durationSeconds <= 1.0) {
                return false
            }
        }

        return fps > 0 || (durationSeconds.isFinite && durationSeconds > 0.5)
    }

    /// Inspects a loaded `AVURLAsset` to determine whether it contains real video and/or playable audio tracks.
    static func classifyAssetTracks(_ asset: AVURLAsset) async -> (hasRealVideo: Bool, hasPlayableAudio: Bool) {
        let videoTracks = (try? await asset.loadTracks(withMediaType: .video)) ?? []
        var hasRealVideo = false
        for track in videoTracks {
            if await isRealVideoTrack(track) {
                hasRealVideo = true
                break
            }
        }

        let audioTracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
        var hasPlayableAudio = false
        for track in audioTracks {
            if (try? await track.load(.isPlayable)) == true {
                hasPlayableAudio = true
                break
            }
        }

        return (hasRealVideo, hasPlayableAudio)
    }

    /// Performs full two-level inspection for `url` using Level 1 magic bytes first and cached AVFoundation inspection
    /// only when needed (ISO-BMFF / QuickTime containers or ambiguous candidate headers).
    static func inspect(url: URL) async -> MediaInspectionResult {
        let realURL = realFileURL(from: url)
        let didAccess = SecurityScopeManager.shared.startAccessing(realURL)
        defer { if didAccess { SecurityScopeManager.shared.stopAccessing(realURL) } }

        let standardizedPath = realURL.standardizedFileURL.path
        let attrs = try? FileManager.default.attributesOfItem(atPath: realURL.path)
        let fileSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0

        if fileSize > 0,
           let cached = await MediaInspectionCache.shared.get(for: standardizedPath, size: fileSize, mtime: mtime) {
            return cached
        }

        let container = detectContainer(for: realURL)

        // Level 1 fast path: pure audio formats never contain video tracks
        switch container {
        case .mp3, .flac, .ogg, .opus, .aac:
            let result = MediaInspectionResult(
                container: container,
                contentKind: .audioOnly,
                fileSize: fileSize,
                modificationTime: mtime
            )
            if fileSize > 0 {
                await MediaInspectionCache.shared.set(result, for: standardizedPath)
            }
            return result

        case .unsupported:
            let result = MediaInspectionResult(
                container: .unsupported,
                contentKind: .unsupported,
                fileSize: fileSize,
                modificationTime: mtime
            )
            if fileSize > 0 {
                await MediaInspectionCache.shared.set(result, for: standardizedPath)
            }
            return result

        case .mp4, .m4a, .m4v, .mov:
            // Level 2: inspect AVFoundation tracks (handles video-in-m4a, audio-only mp4/mov, and embedded artwork filtering)
            let readableURL = preferredReadableURL(for: realURL, container: container)
            let asset = AVURLAsset(url: readableURL)
            let (hasRealVideo, hasPlayableAudio) = await classifyAssetTracks(asset)

            let kind: MediaContentKind
            if hasRealVideo && hasPlayableAudio {
                kind = .videoWithAudio
            } else if hasRealVideo {
                kind = .videoOnly
            } else if hasPlayableAudio {
                kind = .audioOnly
            } else {
                kind = .unsupported
            }

            let result = MediaInspectionResult(
                container: container,
                contentKind: kind,
                fileSize: fileSize,
                modificationTime: mtime
            )
            if fileSize > 0 {
                await MediaInspectionCache.shared.set(result, for: standardizedPath)
            }
            return result
        }
    }

    // MARK: - Cache Maintenance

    /// Persists any pending inspection cache updates to disk.
    static func flushCache() async {
        await MediaInspectionCache.shared.flushNow()
    }

    /// Invalidates the cached inspection record for a specific file URL (e.g. after rewriting tags).
    static func invalidateCache(for url: URL) {
        let path = realFileURL(from: url).standardizedFileURL.path
        Task {
            await MediaInspectionCache.shared.invalidate(for: path)
        }
    }

    /// Clears all cached inspection records and removes all symlink aliases (e.g. on full app reset).
    static func resetCaches() {
        Task {
            await MediaInspectionCache.shared.clear()
        }
        try? FileManager.default.removeItem(at: aliasesDirectoryURL)
    }
}
