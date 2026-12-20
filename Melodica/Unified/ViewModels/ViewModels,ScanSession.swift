// ViewModels,ScanSession.swift
// Manages track queue, progress, and stage updates for a bitrate analysis scan session.

import SwiftUI
import Observation

/// Represents the state of a single bitrate scanning session.
/// Holds the track queue and current progress, mutated exclusively on the MainActor.
@MainActor
@Observable
final class ScanSession {

    /// Represents a single track item in the scan queue.
    struct Item: Identifiable {
        let id = UUID()
        let track: Track
        var status: Status = .queued
        var stageLabel: String = ""
        var result: BitrateAnalyzer.Result? = nil

        enum Status { case queued, scanning, done, failed }
    }

    enum State { case idle, scanning, finished }

    private(set) var items: [Item] = []
    private(set) var state: State = .idle
    private(set) var currentIndex: Int = -1
    private(set) var currentTrackFraction: Double = 0
    private(set) var currentStageLabel: String = ""

    var total: Int { items.count }
    var completedCount: Int {
        items.filter { $0.status == .done || $0.status == .failed }.count
    }
    var remainingCount: Int { total - completedCount }

    // MARK: - Deduplication Key

    /// Returns a normalized file path key matching BitrateAnalyzer deduplication logic.
    static func trackKey(_ track: Track) -> String {
        if track.url.fragment?.hasPrefix("cue_") == true {
            var c = URLComponents(url: track.url, resolvingAgainstBaseURL: false)
            c?.fragment = nil
            return (c?.url ?? track.url).path
        }
        return track.url.path
    }

    // MARK: - Lifecycle

    /// Starts a new scan session with track deduplication and returns the filtered track list.
    @discardableResult
    func start(tracks: [Track]) -> [Track] {
        var seen = Set<String>()
        var unique: [Track] = []
        for t in tracks {
            let key = ScanSession.trackKey(t)
            if !seen.contains(key) {
                seen.insert(key)
                unique.append(t)
            }
        }
        items = unique.map { Item(track: $0) }
        state = .scanning
        currentIndex = -1
        currentTrackFraction = 0
        currentStageLabel = ""
        return unique
    }

    /// Appends unique tracks to the end of the queue and returns the first new index and filtered tracks.
    /// Returns `nil` if all tracks are already present in the queue.
    @discardableResult
    func appendTracks(_ tracks: [Track]) -> (startIndex: Int, filtered: [Track])? {
        var existingKeys = Set(items.map { ScanSession.trackKey($0.track) })
        var newTracks: [Track] = []
        for t in tracks {
            let key = ScanSession.trackKey(t)
            if !existingKeys.contains(key) {
                existingKeys.insert(key)
                newTracks.append(t)
            }
        }
        guard !newTracks.isEmpty else { return nil }

        let startIndex = items.count
        items.append(contentsOf: newTracks.map { Item(track: $0) })

        // Revive the session if it was already marked finished.
        if case .finished = state { state = .scanning }
        return (startIndex, newTracks)
    }

    /// Marks the scan batch as finished once the pending queue is empty.
    func markFinished() {
        state = .finished
        currentIndex = -1
        currentTrackFraction = 0
        currentStageLabel = ""
    }

    /// Resets the scan session back to an idle, empty state.
    func reset() {
        items = []
        state = .idle
        currentIndex = -1
        currentTrackFraction = 0
        currentStageLabel = ""
    }

    // MARK: - Event application

    /// Applies a scan progress event from BitrateAnalyzer, shifting batch-local indices by `indexOffset`.
    func apply(event: BitrateAnalyzer.ScanEvent, indexOffset: Int = 0) {
        switch event {
        case .trackStarted(let index, _):
            let globalIndex = index + indexOffset
            guard globalIndex < items.count else { return }
            items[globalIndex].status = .scanning
            currentIndex = globalIndex
            currentTrackFraction = 0
            currentStageLabel = BitrateAnalyzer.ScanStage.opened.label

        case .stage(let index, let stage):
            let globalIndex = index + indexOffset
            guard globalIndex == currentIndex, globalIndex < items.count else { return }
            currentTrackFraction = stage.base
            currentStageLabel = stage.label
            items[globalIndex].stageLabel = stage.label

        case .stageProgress(let index, let stage, let sub):
            let globalIndex = index + indexOffset
            guard globalIndex == currentIndex, globalIndex < items.count else { return }
            currentTrackFraction = stage.fullProgress(sub: sub)

        case .trackFinished(let index, let result):
            let globalIndex = index + indexOffset
            guard globalIndex < items.count else { return }
            items[globalIndex].status = .done
            items[globalIndex].result = result
            items[globalIndex].stageLabel = ""
            currentTrackFraction = 1.0

        case .trackFailed(let index):
            let globalIndex = index + indexOffset
            guard globalIndex < items.count else { return }
            items[globalIndex].status = .failed
            items[globalIndex].stageLabel = ""
            currentTrackFraction = 1.0

        case .finished:
            // Batch completed, though pending items may remain; controller calls markFinished when empty.
            break
        }
    }
}
