// Services,AppResetService.swift
// Full factory-reset service that stops playback, clears caches/UserDefaults, and resets application state.

import Foundation
#if os(macOS)
import AppKit
#endif

/// Coordinates confirmation and execution of a complete application data and state reset.
@MainActor
final class AppResetService {
    static let shared = AppResetService()
    
    private init() {}
    
    func confirmAndResetApplication(playerVM: PlayerViewModel? = nil, libraryVM: LibraryViewModel? = nil) {
        #if os(macOS)
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("debug_reset_player_alert_title", comment: "")
        alert.informativeText = NSLocalizedString("debug_reset_player_alert_message", comment: "")
        alert.alertStyle = .critical
        let confirmBtn = alert.addButton(withTitle: NSLocalizedString("debug_reset_player_alert_confirm", comment: ""))
        confirmBtn.hasDestructiveAction = true
        alert.addButton(withTitle: NSLocalizedString("cancel", comment: ""))
        
        if alert.runModal() == .alertFirstButtonReturn {
            executeFullReset(playerVM: playerVM, libraryVM: libraryVM)
        }
        #elseif os(iOS)
        executeFullReset(playerVM: playerVM, libraryVM: libraryVM)
        #endif
    }
    
    func executeFullReset(playerVM: PlayerViewModel? = nil, libraryVM: LibraryViewModel? = nil) {
        let pVM = playerVM ?? PlayerViewModel.shared
        let lVM = libraryVM ?? LibraryViewModel.shared

        // 1. Immediately stop playback and reset player state
        ClipPlayerCoordinator.shared.dismiss()
        ClipManager.shared.resetSettings()
        pVM?.resetToBlankState()
        #if os(macOS)
        MediaKeysHandler.shared.stopMonitoring()
        #endif
        
        // 2. Stop all folder watchers
        FolderWatcherService.shared.stopAll()
        
        // 3. Clear in-memory library and view models
        lVM?.resetLibraryState()
        
        // 4. Invalidate memory caches and audio presets
        ImageCache.shared.clearMemory()
        EQPresetManager.shared.resetAll()
        SecurityScopeManager.shared.stopAccessingAll()
        ScrollPositionManager.shared.clearAll()
        ArtworkPresetManager.shared.resetAll()
        LibraryStatisticsService.shared.clearCache()
        AutoVolumeLevelingService.shared.clearCache()
        MediaFormatDetector.resetCaches()
        
        // Close SQLite WAL connections cleanly before wiping storage directories
        MelodicaDatabase.shared.resetAll()

        // 5. Invalidate on-disk application data directories
        // Note: AppStoragePaths.documentsURL (including Documents/Music) is intentionally NOT deleted on iOS
        // so user audio files stored in the Files app remain intact.
        let fileManager = FileManager.default
        var targetPaths: [URL] = []
        
        targetPaths.append(AppStoragePaths.applicationSupportURL)
        targetPaths.append(AppStoragePaths.cachesURL)
        
        // Home Application Support/Melodica (legacy)
        #if os(macOS)
        let homeAppSupport = fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent("Library")
            .appendingPathComponent("Application Support")
            .appendingPathComponent("Melodica")
        targetPaths.append(homeAppSupport)
        #endif
        
        // Delete all targeted directories and files
        for path in targetPaths {
            try? fileManager.removeItem(at: path)
        }
        
        // 6. Reset UserDefaults completely
        if let bundleID = Bundle.main.bundleIdentifier {
            UserDefaults.standard.removePersistentDomain(forName: bundleID)
        }
        UserDefaults.standard.removePersistentDomain(forName: "Melodica")
        UserDefaults.standard.removePersistentDomain(forName: "-23.Melodica")
        for key in UserDefaults.standard.dictionaryRepresentation().keys {
            UserDefaults.standard.removeObject(forKey: key)
        }
        UserDefaults.standard.synchronize()

        // 7. Reset in-memory singletons / caches cleanly on iOS & macOS
        #if os(iOS)
        _ = AppStoragePaths.applicationSupportURL
        _ = AppStoragePaths.cachesURL
        let docsMusic = AppStoragePaths.documentsURL.appendingPathComponent("Music", isDirectory: true)
        if !fileManager.fileExists(atPath: docsMusic.path) {
            try? fileManager.createDirectory(at: docsMusic, withIntermediateDirectories: true)
        }
        SettingsManager.shared.resetAllSettingsForIOS()
        SettingsManager.shared.setDeveloperModeEnabled(false)
        #endif
        Task {
            await TrackStatisticsService.shared.resetAll()
            await WaveformCache.shared.clearAll()
            await TrackMetadataCacheService.shared.clearAll()
        }
        NotificationCenter.default.post(name: .appDataDidReset, object: nil)
        
        // 8. Relaunch application fresh (no-op on iOS since memory state was wiped above)
        relaunchApplication()
    }
    
    private func relaunchApplication() {
        #if os(macOS)
        let windows = NSApp.windows
        for window in windows {
            if let sheet = window.attachedSheet {
                window.endSheet(sheet, returnCode: .cancel)
            }
        }
        
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        task.arguments = ["-n", Bundle.main.bundlePath]
        try? task.run()
        exit(0)
        #elseif os(iOS)
        // On iOS memory state is wiped
        #endif
    }
}
