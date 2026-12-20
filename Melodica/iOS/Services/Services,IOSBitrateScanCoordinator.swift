// Services,IOSBitrateScanCoordinator.swift
// Shared iOS coordinator managing batch and single-track FakeDetector bitrate scans across sheets and background progress.

#if os(iOS)
import Foundation
import Combine
import SwiftUI

/// Throttles high-frequency progress callbacks from `BitrateAnalyzer` so the MainActor UI stays fluid.
private nonisolated final class IOSScanEventThrottler: @unchecked Sendable {
    private let minInterval: TimeInterval = 0.05
    private var lastProgressDispatch: CFAbsoluteTime = 0
    private let lock = NSLock()
    private let onApply: @MainActor @Sendable (BitrateAnalyzer.ScanEvent, Int) -> Void

    init(onApply: @escaping @MainActor @Sendable (BitrateAnalyzer.ScanEvent, Int) -> Void) {
        self.onApply = onApply
    }

    func handle(event: BitrateAnalyzer.ScanEvent, indexOffset: Int) {
        switch event {
        case .stageProgress:
            lock.lock()
            let now = CFAbsoluteTimeGetCurrent()
            if now - lastProgressDispatch >= minInterval {
                lastProgressDispatch = now
                lock.unlock()
                Task { @MainActor in
                    self.onApply(event, indexOffset)
                }
            } else {
                lock.unlock()
            }
        default:
            lock.lock()
            lastProgressDispatch = CFAbsoluteTimeGetCurrent()
            lock.unlock()
            Task { @MainActor in
                self.onApply(event, indexOffset)
            }
        }
    }
}

/// Coordinates queued FakeDetector scans using `ScanSession` and allows minimizing the sheet to background.
@MainActor
final class IOSBitrateScanCoordinator: ObservableObject {
    static let shared = IOSBitrateScanCoordinator()

    let session = ScanSession()

    @Published var isPresented: Bool = false {
        didSet {
            if isPresented && session.state == .finished {
                hasUnreadCompletion = false
            }
        }
    }
    @Published var hasUnreadCompletion: Bool = false

    private var scanTask: Task<Void, Never>?
    private var pendingBatches: [(indexOffset: Int, tracks: [Track])] = []
    private var isBatchRunning: Bool = false

    private init() {}

    var overallProgress: Double {
        guard session.total > 0 else { return 0 }
        if session.state == .finished { return 1.0 }
        let completed = Double(session.completedCount)
        let active = session.state == .scanning ? session.currentTrackFraction : 0
        return min(1.0, max(0.0, (completed + active) / Double(session.total)))
    }

    /// Starts or appends tracks into the active scan session and optionally presents the scan sheet.
    func enqueue(tracks: [Track], present: Bool = true) {
        guard !tracks.isEmpty else { return }

        if case .idle = session.state {
            let unique = session.start(tracks: tracks)
            guard !unique.isEmpty else { return }
            hasUnreadCompletion = false
            pendingBatches.append((indexOffset: 0, tracks: unique))
            drainPending()
        } else {
            if let added = session.appendTracks(tracks) {
                hasUnreadCompletion = false
                pendingBatches.append((indexOffset: added.startIndex, tracks: added.filtered))
                drainPending()
            }
        }

        if present {
            isPresented = true
        }
    }

    /// Re-runs analysis on a single failed item when the batch queue is idle/finished.
    func retry(itemID: UUID) {
        guard !isBatchRunning,
              let idx = session.items.firstIndex(where: { $0.id == itemID }),
              session.items[idx].status == .failed else { return }

        let targetTrack = session.items[idx].track
        isBatchRunning = true
        hasUnreadCompletion = false

        let session = self.session
        let throttler = IOSScanEventThrottler { [weak session] event, offset in
            session?.apply(event: event, indexOffset: offset)
        }

        scanTask = Task.detached(priority: .userInitiated) { [weak self] in
            throttler.handle(event: .trackStarted(index: 0, track: targetTrack), indexOffset: idx)
            let result = await BitrateAnalyzer.analyze(
                targetTrack,
                onStage: { stage in
                    throttler.handle(event: .stage(index: 0, stage: stage), indexOffset: idx)
                },
                onStageProgress: { stage, sub in
                    throttler.handle(event: .stageProgress(index: 0, stage: stage, sub: sub), indexOffset: idx)
                }
            )
            if let result {
                throttler.handle(event: .trackFinished(index: 0, result: result), indexOffset: idx)
            } else {
                throttler.handle(event: .trackFailed(index: 0), indexOffset: idx)
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isBatchRunning = false
                self.triggerCompletionFeedbackIfNeeded(lastResult: result)
                self.drainPending()
            }
        }
    }

    /// Cancels active background scanning, resets the session, and closes the sheet.
    func cancelAndReset() {
        scanTask?.cancel()
        scanTask = nil
        isBatchRunning = false
        pendingBatches.removeAll()
        hasUnreadCompletion = false
        session.reset()
        isPresented = false
    }

    private func drainPending() {
        guard !isBatchRunning else { return }

        guard !pendingBatches.isEmpty else {
            if session.state != .idle {
                session.markFinished()
                if !isPresented {
                    hasUnreadCompletion = true
                }
                if session.items.count == 1, let only = session.items.first {
                    triggerCompletionFeedbackIfNeeded(lastResult: only.result)
                } else {
                    HapticFeedbackService.shared.notification(.success)
                }
            }
            return
        }

        let batch = pendingBatches.removeFirst()
        isBatchRunning = true

        let session = self.session
        let throttler = IOSScanEventThrottler { [weak session] event, offset in
            session?.apply(event: event, indexOffset: offset)
        }

        scanTask = Task.detached(priority: .userInitiated) { [weak self] in
            _ = await BitrateAnalyzer.analyze(tracks: batch.tracks) { event in
                throttler.handle(event: event, indexOffset: batch.indexOffset)
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isBatchRunning = false
                self.drainPending()
            }
        }
    }

    private func triggerCompletionFeedbackIfNeeded(lastResult: BitrateAnalyzer.Result?) {
        if let r = lastResult {
            HapticFeedbackService.shared.bitrateScanResult(verdict: r.verdict)
        } else {
            HapticFeedbackService.shared.scanFailed()
        }
    }
}
#endif
