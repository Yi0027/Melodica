// ViewModels,PlaybackProgress.swift
// Observable state containers for playback progress timing and volume level.

import Foundation
import Combine

/// Publishes high-frequency playback time and duration updates separately from PlayerViewModel.
@MainActor
final class PlaybackProgress: ObservableObject {
    @Published var currentTime: TimeInterval = 0
    @Published var duration: TimeInterval = 0
}

/// Publishes audio output volume level and provides SF Symbol icon names for the current level.
@MainActor
final class PlaybackVolume: ObservableObject {
    @Published var volume: Float = 0.5

    /// Returns the appropriate speaker SF Symbol name for the current volume level.
    func iconName(filled: Bool) -> String {
        if volume <= 0.001 {
            return filled ? "speaker.slash.fill" : "speaker.slash"
        } else if volume < 0.33 {
            return filled ? "speaker.wave.1.fill" : "speaker.wave.1"
        } else if volume < 0.67 {
            return filled ? "speaker.wave.2.fill" : "speaker.wave.2"
        } else {
            return filled ? "speaker.wave.3.fill" : "speaker.wave.3"
        }
    }
}
