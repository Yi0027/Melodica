// Models,LyricsLine.swift
// Data models for time-synced LRC lyrics lines, word-level timestamps, groups, and metadata.

import Foundation
import CoreGraphics

// MARK: - Word with Timestamp (Word-by-Word LRC)

/// Represents a single timed word within a synchronized lyrics line.
nonisolated struct LyricsWord: Identifiable, Hashable, Sendable {
    let id = UUID()
    var time: TimeInterval
    var text: String
    var endTime: TimeInterval?   // nil only during parsing; always non-nil after calculateWordDurations
    var textWidth: CGFloat = 0   // measured glyph width (without slot padding) for fill mask
    
    var duration: TimeInterval {
        guard let endTime else { return 0 }
        return max(0, endTime - time)
    }
    
    init(time: TimeInterval, text: String, endTime: TimeInterval? = nil) {
        self.time = time
        self.text = text
        self.endTime = endTime
    }
    
    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
    
    static func == (lhs: LyricsWord, rhs: LyricsWord) -> Bool {
        lhs.id == rhs.id
    }
}

// MARK: - LRC Line

/// Represents a single synchronized lyrics line with optional word-level timing and speaker tag.
nonisolated struct LyricsLine: Identifiable, Sendable {
    let id = UUID()
    let time: TimeInterval
    var endTime: TimeInterval?            // line end boundary (timestamp of next [] line); nil if last
    let text: String
    var words: [LyricsWord] = []
    let tag: String?
    let isSpecial: Bool
    var isMain: Bool = false
    var pauseUntil: TimeInterval?
    
    var hasWords: Bool { !words.isEmpty }
    
    init(
        time: TimeInterval,
        endTime: TimeInterval? = nil,
        text: String,
        words: [LyricsWord] = [],
        tag: String? = nil,
        isSpecial: Bool = false,
        isMain: Bool = false,
        pauseUntil: TimeInterval? = nil
    ) {
        self.time = time
        self.endTime = endTime
        self.text = text
        self.words = words
        self.tag = tag
        self.isSpecial = isSpecial
        self.isMain = isMain
        self.pauseUntil = pauseUntil
    }
}

// MARK: - Grouped Lines Sharing the Same Timestamp

/// Groups multiple LRC lines (e.g. original + translation or duet vocals) at the same timestamp.
nonisolated struct LyricsGroup: Identifiable {
    let id = UUID()
    let time: TimeInterval
    var lines: [LyricsLine]
    var pauseUntil: TimeInterval?
    
    init(time: TimeInterval, lines: [LyricsLine], pauseUntil: TimeInterval? = nil) {
        self.time = time
        self.lines = lines
        self.pauseUntil = pauseUntil
    }
}

// MARK: - LRC Metadata

/// Stores header metadata tags parsed from an LRC file (title, artist, offset, etc.).
nonisolated struct LyricsMetadata {
    var title: String?
    var artist: String?
    var album: String?
    var author: String?
    var creator: String?
    var length: String?
    var offset: Int?
    var other: [String: String] = [:]
}

// MARK: - Line Layout Model for Liquid Glass

/// Precomputed vertical layout geometry for a lyrics line group in the Liquid Glass view.
nonisolated struct LyricsLineLayout {
    let lines: [LyricsLine]
    let yPosition: CGFloat
    let height: CGFloat
    var isCurrent: Bool = false
    
    init(lines: [LyricsLine], yPosition: CGFloat, height: CGFloat, isCurrent: Bool = false) {
        self.lines = lines
        self.yPosition = yPosition
        self.height = height
        self.isCurrent = isCurrent
    }
}
