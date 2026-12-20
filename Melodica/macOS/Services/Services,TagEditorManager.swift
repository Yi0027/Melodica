// Services,TagEditorManager.swift
// Observable state manager controlling presentation of the metadata tag editor sheet.

import Foundation
import SwiftUI
import Combine

/// Coordinates opening and closing the tag editor modal for one or more selected tracks.
@MainActor
final class TagEditorManager: ObservableObject {
    static let shared = TagEditorManager()

    @Published var isPresented: Bool = false
    @Published var tracks: [Track] = []

    private init() {}

    func openEditor(for tracks: [Track]) {
        guard !tracks.isEmpty else { return }
        self.tracks = tracks
        self.isPresented = true
    }

    func close() {
        self.isPresented = false
        self.tracks = []
    }
}
