// MelodicaWatch,MelodicaWatchApp.swift
// Main watchOS companion application entry point hosting Player, Library Browser, and Audio DSP tabs.

import SwiftUI

@main
struct MelodicaWatchApp: App {
    @StateObject private var client = WatchSessionClient.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedTab: Int = 0

    var body: some Scene {
        WindowGroup {
            TabView(selection: $selectedTab) {
                WatchNowPlayingView(client: client)
                    .tag(0)

                WatchLibraryBrowserView(client: client) {
                    withAnimation {
                        selectedTab = 0
                    }
                }
                .tag(1)

                WatchAudioControlsView(client: client)
                    .tag(2)
            }
            .tabViewStyle(.page)
            .tint(client.accentColor)
            .environment(\.locale, client.appLocale)
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    client.refreshAll()
                }
            }
        }
    }
}
