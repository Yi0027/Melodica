// Models,QueueItem.swift
// Wrapper model for an entry in the playback queue with a unique instance identifier.

import Foundation

/// Playback queue item wrapping a Track with its own UUID so duplicate tracks and drag-and-drop reordering have stable identities.
struct QueueItem: Identifiable, Equatable {
    let id: UUID
    let track: Track

    init(id: UUID = UUID(), track: Track) {
        self.id = id
        self.track = track
    }
}
