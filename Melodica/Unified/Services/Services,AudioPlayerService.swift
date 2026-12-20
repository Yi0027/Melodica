// Services,AudioPlayerService.swift
// Core AVAudioEngine playback service supporting gapless transitions, crossfade, 10-band EQ, reverb/delay, spatial audio, and ReplayGain.

import AVFoundation
import Combine
#if os(macOS)
import AppKit
import CoreAudio
#elseif os(iOS)
import UIKit
import AVFAudio
#endif
import os

private struct SendableAudioFile: @unchecked Sendable {
    let file: AVAudioFile
}

extension Notification.Name {
    static let eqDidChange = Notification.Name("eqDidChange")
    static let progressIntervalChanged = Notification.Name("progressIntervalChanged")
    static let trackChanged = Notification.Name("trackChanged")
    static let prepareNextTrack = Notification.Name("prepareNextTrack")
    static let crossfadeStarted = Notification.Name("crossfadeStarted")
    static let spatialAudioChanged = Notification.Name("spatialAudioChanged")
    static let waveformCacheModeChanged = Notification.Name("waveformCacheModeChanged")
    static let audioOutputSettingsChanged = Notification.Name("audioOutputSettingsChanged")
}

/// Manages dual-slot `AVAudioEngine` playback, DSP effects graph, hardware route changes, and crossfade/gapless transitions.
@MainActor
final class AudioPlayerService: NSObject, ObservableObject {
    @Published var currentTime: TimeInterval = 0
    @Published var isPlaying = false

    private var engine: AVAudioEngine?
    private var displayLink: DispatchSourceTimer?
    private var completionHandler: (() -> Void)?
    private var currentUserVolume: Float = 0.5
    private var effectiveVolume: Float {
        #if os(macOS)
        if settings.directModeEnabled {
            if usingHardwareVolume {
                if currentUserVolume <= 0.001 {
                    return 0.0
                }
                // -1.4 dB (0.85) true-peak headroom on headphones prevents inter-sample DAC clipping at 0 dBFS
                return AudioHardwareManager.shared.isActiveDeviceHeadphones ? 0.85 : 1.0
            }
            if AudioHardwareManager.shared.isActiveDeviceHeadphones {
                return pow(currentUserVolume, 1.35) * 0.70
            }
            return currentUserVolume
        }
        #endif
        // Boost maximum output volume by 1.4x (+3 dB gain amplification) at top of slider
        return currentUserVolume * 1.4
    }
    private var effectiveSpatialEnabled: Bool {
        #if os(macOS)
        return settings.spatialAudioEnabled && !settings.directModeEnabled
        #else
        return settings.spatialAudioEnabled
        #endif
    }
    private var isSeeking = false
    private var isFinishingNormally = false
    private var crossfadeStarted = false
    private var crossfadeTimer: Timer?
    private var crossfadeTimeoutWorkItem: DispatchWorkItem?
    private var crossfadeStartTime: Date?
    private var savedCrossfadeRemaining: TimeInterval = 0

    private var preloadRequested = false

    private var slots: [PlayerSlot] = []
    private var activeSlot: Int = 0
    private var preloadedSlot: Int? = nil
    private var nextCompletion: (() -> Void)?
    private var silenceDetected = false
    private var silenceStartTime: Date?
    private let silenceMinDuration: TimeInterval = 0.5
    private var switchingTrack = false
    private let eqManager = EqualizerManager.shared
    private let settings = SettingsManager.shared
    private var currentEngineSpatial: Bool = false
    private var currentEngineSpatialStereo: Bool = false
    private var blendMixer: AVAudioMixerNode?
    private var environmentNode: AVAudioEnvironmentNode?
    private var leftSpatialMixer: AVAudioMixerNode?
    private var rightSpatialMixer: AVAudioMixerNode?

    private let maxAllowedGain: Float = 4.0
    private let rgReferenceGain: Float = 1.0

    private var seekGeneration = 0
    private var playGeneration = 0
    private var preloadGeneration = 0
    private var lastSeekTime: Date = .distantPast
    private var lastPlayTime: Date = .distantPast
    private var lastPreloadTrackId: UUID?
    private var lastPreloadTime: Date = .distantPast
    private var isSleeping = false
    private var intendedPlaying: Bool = false
    private var recreateWorkItem: DispatchWorkItem?
    private var recreateGeneration = 0
    private var isRecreating = false
    private var suppressRecreateUntil: Date = .distantPast
    private var volumeFadeTask: Task<Void, Never>?
    nonisolated(unsafe) private var notificationObservers: [NSObjectProtocol] = []
    #if os(macOS)
    nonisolated(unsafe) private var workspaceObservers: [NSObjectProtocol] = []
    private var activeEngineDeviceID: AudioDeviceID = 0
    private var activeEngineSampleRate: Double = 0
    private var currentEngineDirectMode: Bool = false
    private var isApplyingHardwareConfig: Bool = false
    private var isPreparingHardwarePlay: Bool = false
    private var pendingPrepareSeekTime: TimeInterval? = nil
    private var savedSoftwareVolumeBeforeDirect: Float? = nil
    private var usingHardwareVolume: Bool = false
    var onExternalVolumeSync: ((Float) -> Void)?
    var isHardwareVolumeActive: Bool { usingHardwareVolume }
    #else
    var onExternalVolumeSync: ((Float) -> Void)?
    var isHardwareVolumeActive: Bool { false }
    #endif

    private struct PlayerSlot {
        let playerNode: AVAudioPlayerNode
        let eqNode: AVAudioUnitEQ
        let reverbNode: AVAudioUnitReverb   // [EFFECTS]
        let delayNode: AVAudioUnitDelay     // [EFFECTS]
        let mixerNode: AVAudioMixerNode
        var track: Track?
        var file: AVAudioFile?
        var fileLength: AVAudioFramePosition = 0
        var sampleRate: Double = 44100
        var rgLinearGain: Float = 1.0
        var isPreloaded = false
        var format: AVAudioFormat?
        var cueSeekTime: TimeInterval?
        var seekOffset: TimeInterval = 0
        var cueBaseTime: TimeInterval = 0
    }

    override init() {
        super.init()
        setupNotifications()
        setupHardwareCallbacks()
        setupEngine()
    }

    /// Builds and connects the dual-slot `AVAudioEngine` node graph (Player -> EQ -> Reverb -> Delay -> Mixer -> Blend -> Spatial/Main).
    private func setupEngine() {
        for slot in slots { slot.playerNode.stop() }
        blendMixer?.removeTap(onBus: 0)
        engine?.mainMixerNode.removeTap(onBus: 0)
        engine?.stop()
        slots.removeAll()
        blendMixer = nil
        environmentNode = nil
        leftSpatialMixer = nil
        rightSpatialMixer = nil
        activeSlot = 0
        preloadedSlot = nil

        let newEngine = AVAudioEngine()
        engine = newEngine

        #if os(macOS)
        let targetID = AudioHardwareManager.shared.resolvedTargetDeviceID(preferredUID: settings.selectedAudioDeviceUID)
        let boundID = bindOutputDevice(targetID, to: newEngine)
        activeEngineDeviceID = boundID
        activeEngineSampleRate = boundID != 0 ? AudioHardwareManager.shared.readNominalSampleRate(on: boundID) : 0
        currentEngineDirectMode = settings.directModeEnabled
        AudioHardwareManager.shared.updateMonitoredDevice(
            boundID,
            hogEnabled: settings.hogModeEnabled,
            directEnabled: settings.directModeEnabled,
            isPlaying: false
        )
        updateDirectVolumeMode(for: boundID)
        #endif

        let blend = AVAudioMixerNode()
        newEngine.attach(blend)
        blendMixer = blend

        for idx in 0..<2 {
            let playerNode = AVAudioPlayerNode()
            let eqNode = AVAudioUnitEQ(numberOfBands: 10)
            let reverbNode = AVAudioUnitReverb()
            let delayNode = AVAudioUnitDelay()
            let mixerNode = AVAudioMixerNode()
            newEngine.attach(playerNode)
            newEngine.attach(eqNode)
            newEngine.attach(reverbNode)
            newEngine.attach(delayNode)
            newEngine.attach(mixerNode)
            newEngine.connect(playerNode, to: eqNode, format: nil)
            newEngine.connect(eqNode, to: reverbNode, format: nil)
            newEngine.connect(reverbNode, to: delayNode, format: nil)
            newEngine.connect(delayNode, to: mixerNode, format: nil)
            newEngine.connect(mixerNode, to: blend, fromBus: 0, toBus: idx, format: nil)
            let slot = PlayerSlot(
                playerNode: playerNode,
                eqNode: eqNode,
                reverbNode: reverbNode,
                delayNode: delayNode,
                mixerNode: mixerNode
            )
            slots.append(slot)
        }

        let rawMainFormat = newEngine.mainMixerNode.outputFormat(forBus: 0)
        let safeSampleRate = rawMainFormat.sampleRate > 0 ? rawMainFormat.sampleRate : 44100.0
        let mainFormat = (rawMainFormat.sampleRate > 0 && rawMainFormat.channelCount > 0)
            ? rawMainFormat
            : (AVAudioFormat(standardFormatWithSampleRate: safeSampleRate, channels: 2) ?? rawMainFormat)

        if effectiveSpatialEnabled {
            let env = AVAudioEnvironmentNode()
            newEngine.attach(env)
            self.environmentNode = env

            env.listenerPosition = AVAudio3DPoint(x: 0, y: 0, z: 0)
            env.listenerAngularOrientation = AVAudio3DAngularOrientation(yaw: 0, pitch: 0, roll: 0)

            if settings.spatialStereoSpeakers {
                let leftMixer = AVAudioMixerNode()
                let rightMixer = AVAudioMixerNode()
                newEngine.attach(leftMixer)
                newEngine.attach(rightMixer)
                self.leftSpatialMixer = leftMixer
                self.rightSpatialMixer = rightMixer
                leftMixer.pan = -1.0
                rightMixer.pan = 1.0

                var leftLayout = AudioChannelLayout()
                leftLayout.mChannelLayoutTag = kAudioChannelLayoutTag_UseChannelDescriptions
                leftLayout.mNumberChannelDescriptions = 1
                leftLayout.mChannelDescriptions = AudioChannelDescription(mChannelLabel: kAudioChannelLabel_Left, mChannelFlags: [], mCoordinates: (0,0,0))
                let leftFmt = AVAudioFormat(standardFormatWithSampleRate: safeSampleRate, channelLayout: AVAudioChannelLayout(layout: &leftLayout))

                var rightLayout = AudioChannelLayout()
                rightLayout.mChannelLayoutTag = kAudioChannelLayoutTag_UseChannelDescriptions
                rightLayout.mNumberChannelDescriptions = 1
                rightLayout.mChannelDescriptions = AudioChannelDescription(mChannelLabel: kAudioChannelLabel_Right, mChannelFlags: [], mCoordinates: (0,0,0))
                let rightFmt = AVAudioFormat(standardFormatWithSampleRate: safeSampleRate, channelLayout: AVAudioChannelLayout(layout: &rightLayout))

                newEngine.connect(blend, to: [
                    AVAudioConnectionPoint(node: leftMixer, bus: 0),
                    AVAudioConnectionPoint(node: rightMixer, bus: 0)
                ], fromBus: 0, format: mainFormat)

                newEngine.connect(leftMixer, to: env, fromBus: 0, toBus: 0, format: leftFmt)
                newEngine.connect(rightMixer, to: env, fromBus: 0, toBus: 1, format: rightFmt)
            } else {
                self.leftSpatialMixer = nil
                self.rightSpatialMixer = nil
                let spatialFormat = AVAudioFormat(standardFormatWithSampleRate: safeSampleRate, channels: 1) ?? mainFormat
                newEngine.connect(blend, to: env, fromBus: 0, toBus: 0, format: spatialFormat)
            }

            applySpatialParameters(to: env, blend: blend)
            newEngine.connect(env, to: newEngine.mainMixerNode, format: mainFormat)
        } else {
            self.leftSpatialMixer = nil
            self.rightSpatialMixer = nil
            newEngine.connect(blend, to: newEngine.mainMixerNode, format: mainFormat)
        }
        newEngine.mainMixerNode.outputVolume = effectiveVolume
        currentEngineSpatial = effectiveSpatialEnabled
        currentEngineSpatialStereo = settings.spatialStereoSpeakers
        updateAllEffects()
        updateAllEQs()
    }

    private func setupNotifications() {
        notificationObservers.append(
            NotificationCenter.default.addObserver(forName: .audioEffectsDidChange, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.updateAllEffects()
                }
            }
        )
        notificationObservers.append(
            NotificationCenter.default.addObserver(forName: .eqDidChange, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.updateAllEQs()
                }
            }
        )
        notificationObservers.append(
            NotificationCenter.default.addObserver(forName: .progressIntervalChanged, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.restartDisplayLink()
                }
            }
        )
        notificationObservers.append(
            NotificationCenter.default.addObserver(forName: NSNotification.Name("gaplessOrCrossfadeDisabled"), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleGaplessOrCrossfadeDisabled()
                }
            }
        )
        notificationObservers.append(
            NotificationCenter.default.addObserver(forName: NSNotification.Name("crossfadeDisabled"), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self = self else { return }
                    self.settings.crossfadeEnabled = false
                    self.handleGaplessOrCrossfadeDisabled()
                }
            }
        )
        notificationObservers.append(
            NotificationCenter.default.addObserver(forName: NSNotification.Name("rgModeChanged"), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.applyCurrentRG()
                }
            }
        )

        notificationObservers.append(
            NotificationCenter.default.addObserver(
                forName: Notification.Name.AVAudioEngineConfigurationChange,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                let senderEngineID = (notification.object as? AVAudioEngine).map(ObjectIdentifier.init)
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let senderEngineID, let currentEngine = self.engine, senderEngineID != ObjectIdentifier(currentEngine) {
                        return
                    }
                    self.handleDeviceOrConfigurationChanged(reason: "configChange")
                }
            }
        )

        notificationObservers.append(
            NotificationCenter.default.addObserver(forName: NSNotification.Name("visualizationModeChanged"), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.updateMainMixerTap()
                }
            }
        )
        notificationObservers.append(
            NotificationCenter.default.addObserver(forName: NSNotification.Name("silenceSkipChanged"), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.updateMainMixerTap()
                }
            }
        )
        notificationObservers.append(
            NotificationCenter.default.addObserver(forName: .spatialAudioChanged, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.reapplySpatialSettings()
                }
            }
        )
        #if os(macOS)
        notificationObservers.append(
            NotificationCenter.default.addObserver(forName: .audioOutputSettingsChanged, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleAudioOutputSettingsChanged()
                }
            }
        )
        #endif

        // MARK: - Sleep / Wake
        #if os(macOS)
        let workspaceCenter = NSWorkspace.shared.notificationCenter

        workspaceObservers.append(
            workspaceCenter.addObserver(
                forName: NSWorkspace.willSleepNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.isSleeping = true
                    for slot in self.slots { slot.playerNode.pause() }
                    self.engine?.pause()
                    self.stopDisplayLink()
                    AudioHardwareManager.shared.releaseAllSynchronously()
                }
            }
        )

        workspaceObservers.append(
            workspaceCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.isSleeping = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                        MainActor.assumeIsolated {
                            guard let self, !self.isSleeping else { return }
                            self.scheduleRecreateEngine(reason: "wake")
                        }
                    }
                }
            }
        )
        #endif

        setupAudioDeviceListeners()
    }

    deinit {
        for token in notificationObservers {
            NotificationCenter.default.removeObserver(token)
        }
        #if os(macOS)
        for token in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
        }
        #endif
        #if os(macOS)
        if let block = defaultDeviceListenerBlock {
            var defaultDeviceAddress = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &defaultDeviceAddress,
                DispatchQueue.main,
                block
            )
        }
        if currentListenedDeviceID != 0, let dsBlock = dataSourceListenerBlock {
            var dsAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDataSource,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(currentListenedDeviceID, &dsAddress, DispatchQueue.main, dsBlock)
        }
        #endif
    }

    // MARK: - Device Type & Monitoring

    enum AudioDeviceType {
        case headphones
        case speakers
        case unknown
    }

    private var currentDeviceType: AudioDeviceType = .unknown
    #if os(macOS)
    private var currentOutputDeviceID: AudioDeviceID = 0
    nonisolated(unsafe) private var defaultDeviceListenerBlock: AudioObjectPropertyListenerBlock?
    nonisolated(unsafe) private var dataSourceListenerBlock: AudioObjectPropertyListenerBlock?
    nonisolated(unsafe) private var currentListenedDeviceID: AudioDeviceID = 0
    #endif

    #if os(macOS)
    private func setupHardwareCallbacks() {
        let hal = AudioHardwareManager.shared
        hal.onExternalHardwareVolumeChanged = { [weak self] hwVolume in
            guard let self, self.settings.directModeEnabled, self.usingHardwareVolume else { return }
            guard abs(self.currentUserVolume - hwVolume) >= 0.002 else { return }
            self.currentUserVolume = hwVolume
            self.applyVolume()
            self.onExternalVolumeSync?(hwVolume)
        }
        hal.onActiveDeviceDisconnected = { [weak self] in
            guard let self else { return }
            self.handleActiveDeviceDisconnected()
        }
        hal.onPreferredDeviceReconnected = { [weak self] in
            guard let self else { return }
            self.handlePreferredDeviceReconnected()
        }
    }

    @discardableResult
    private func bindOutputDevice(_ deviceID: AudioDeviceID, to targetEngine: AVAudioEngine) -> AudioDeviceID {
        let hal = AudioHardwareManager.shared
        let defID = hal.readDefaultOutputDeviceID()
        let resolvedID = deviceID != 0 ? deviceID : defID
        guard resolvedID != 0 else {
            return 0
        }
        do {
            try targetEngine.outputNode.auAudioUnit.setDeviceID(resolvedID)
            return resolvedID
        } catch {
            let fallbackID = hal.readDefaultOutputDeviceID()
            if fallbackID != 0 && fallbackID != resolvedID {
                try? targetEngine.outputNode.auAudioUnit.setDeviceID(fallbackID)
                return fallbackID
            }
            return resolvedID
        }
    }

    private func updateDirectVolumeMode(for deviceID: AudioDeviceID) {
        let hal = AudioHardwareManager.shared
        let wantsDirect = settings.directModeEnabled
        let hwSupported = wantsDirect && deviceID != 0 && hal.supportsHardwareVolume(on: deviceID)

        if hwSupported {
            if !usingHardwareVolume && savedSoftwareVolumeBeforeDirect == nil {
                savedSoftwareVolumeBeforeDirect = currentUserVolume
            }
            usingHardwareVolume = true
            hal.beginDirectHardwareVolumeSession(on: deviceID)
            if let hwVol = hal.readHardwareVolume(on: deviceID) {
                currentUserVolume = hwVol
                onExternalVolumeSync?(hwVol)
            }
            applyVolume()
        } else {
            let wasUsingHW = usingHardwareVolume
            usingHardwareVolume = false
            hal.endDirectHardwareVolumeSession()
            if !wantsDirect {
                if wasUsingHW || savedSoftwareVolumeBeforeDirect != nil {
                    let restored = min(max(savedSoftwareVolumeBeforeDirect ?? currentUserVolume, 0), 1)
                    savedSoftwareVolumeBeforeDirect = nil
                    currentUserVolume = restored
                    onExternalVolumeSync?(restored)
                }
            } else if wasUsingHW {
                let restored = min(max(savedSoftwareVolumeBeforeDirect ?? currentUserVolume, 0), 1)
                currentUserVolume = restored
                onExternalVolumeSync?(restored)
            }
            applyVolume()
        }
    }

    func syncFromHardwareVolumeIfActive() {
        let targetID = activeEngineDeviceID != 0
            ? activeEngineDeviceID
            : AudioHardwareManager.shared.resolvedTargetDeviceID(preferredUID: settings.selectedAudioDeviceUID)
        updateDirectVolumeMode(for: targetID)
    }

    func seedSavedSoftwareVolume(_ vol: Float) {
        let clamped = min(max(vol, 0), 1)
        if usingHardwareVolume {
            savedSoftwareVolumeBeforeDirect = clamped
        } else {
            currentUserVolume = clamped
            applyVolume()
        }
    }

    func releaseExclusiveAccessImmediately() {
        AudioHardwareManager.shared.cancelDelayedHogRelease()
        for slot in slots { slot.playerNode.pause() }
        engine?.pause()
        isPlaying = false
        intendedPlaying = false
        stopDisplayLink()
        suppressRecreateUntil = Date().addingTimeInterval(1.5)
        AudioHardwareManager.shared.releaseHogMode()
        AudioHardwareManager.shared.restoreOriginalSampleRate()
    }

    func shutdownHardwareSync() {
        AudioHardwareManager.shared.cancelDelayedHogRelease()
        for slot in slots { slot.playerNode.stop() }
        engine?.stop()
        isPlaying = false
        intendedPlaying = false
        stopDisplayLink()
        AudioHardwareManager.shared.releaseAllSynchronously()
    }

    private func handleActiveDeviceDisconnected() {
        AudioHardwareManager.shared.cancelDelayedHogRelease()
        for slot in slots { slot.playerNode.pause() }
        engine?.pause()
        stopDisplayLink()
        isPlaying = false
        intendedPlaying = false
        suppressRecreateUntil = Date().addingTimeInterval(2.0)
        scheduleRecreateEngine(reason: "activeDeviceDisconnected", resumePlaying: false)
    }

    private func handlePreferredDeviceReconnected() {
        handleAudioOutputSettingsChanged()
    }

    private func handleAudioOutputSettingsChanged() {
        let hal = AudioHardwareManager.shared
        let wasHoggedBeforeChange = hal.currentlyHoggedDeviceID != nil

        if settings.directModeEnabled {
            cancelActiveCrossfade()
        }

        if !settings.hogModeEnabled && !isPlaying {
            isApplyingHardwareConfig = true
            suppressRecreateUntil = Date().addingTimeInterval(1.0)
            hal.releaseHogMode()
            isApplyingHardwareConfig = false
        }

        var didRestoreRate = false
        if !settings.autoSampleRateEnabled {
            let beforeRate = activeEngineSampleRate
            isApplyingHardwareConfig = true
            suppressRecreateUntil = Date().addingTimeInterval(1.0)
            hal.restoreOriginalSampleRate()
            isApplyingHardwareConfig = false
            let resolvedID = hal.resolvedTargetDeviceID(preferredUID: settings.selectedAudioDeviceUID)
            let afterRate = resolvedID != 0 ? hal.readNominalSampleRate(on: resolvedID) : beforeRate
            didRestoreRate = beforeRate > 0 && abs(afterRate - beforeRate) > 1.0
        }

        let targetID = hal.resolvedTargetDeviceID(preferredUID: settings.selectedAudioDeviceUID)
        if let uid = settings.selectedAudioDeviceUID,
           !uid.isEmpty,
           !(settings.hogModeEnabled && isPlaying) {
            isApplyingHardwareConfig = true
            suppressRecreateUntil = Date().addingTimeInterval(1.0)
            hal.syncSystemDefaultToDeviceIfNeeded(targetID)
            isApplyingHardwareConfig = false
        }
        currentOutputDeviceID = targetID
        currentDeviceType = getAudioDeviceType(for: targetID)
        updateDataSourceListener(for: targetID)

        hal.updateMonitoredDevice(
            targetID,
            hogEnabled: settings.hogModeEnabled,
            directEnabled: settings.directModeEnabled,
            isPlaying: isPlaying
        )
        updateDirectVolumeMode(for: targetID)
        updateAllEQs()
        updateAllEffects()
        applyCurrentRG()

        let deviceChanged = targetID != activeEngineDeviceID
        let spatialChanged = effectiveSpatialEnabled != currentEngineSpatial ||
            (currentEngineSpatial && settings.spatialStereoSpeakers != currentEngineSpatialStereo)

        let supportsHogOnTarget = hal.deviceInfo(for: targetID)?.supportsHogMode ?? false
        let hogNeedsAcquire = isPlaying && settings.hogModeEnabled && supportsHogOnTarget && hal.currentlyHoggedDeviceID != targetID
        let hogNeedsRelease = isPlaying && !settings.hogModeEnabled && wasHoggedBeforeChange
        let rateNeedsChange: Bool = {
            if didRestoreRate && isPlaying { return true }
            guard isPlaying,
                  settings.autoSampleRateEnabled,
                  !slots.isEmpty,
                  activeSlot >= 0, activeSlot < slots.count else {
                return false
            }
            let slot = slots[activeSlot]
            let trackRate = slot.file?.fileFormat.sampleRate ?? slot.sampleRate
            let desiredRate = hal.resolveBestSampleRate(for: trackRate, on: targetID)
            let currentRate = hal.readNominalSampleRate(on: targetID)
            return abs(currentRate - desiredRate) > 1.0
        }()

        guard deviceChanged || spatialChanged || hogNeedsAcquire || hogNeedsRelease || rateNeedsChange else {
            currentEngineDirectMode = settings.directModeEnabled
            return
        }

        if !slots.isEmpty,
           activeSlot >= 0, activeSlot < slots.count,
           let track = slots[activeSlot].track {
            let wasPlaying = isPlaying
            let pos = currentTime
            let absPos = (track.cueStartTime ?? 0) + pos
            let savedCompletion = completionHandler

            play(track, startTime: absPos, duration: track.cueStartTime != nil ? track.duration : nil, autoplay: wasPlaying) {
                savedCompletion?()
            }
        } else {
            setupEngine()
        }
    }
    #else
    private func setupHardwareCallbacks() {}
    func syncFromHardwareVolumeIfActive() {}
    func seedSavedSoftwareVolume(_ vol: Float) {
        currentUserVolume = min(max(vol, 0), 1)
        applyVolume()
    }
    #endif

    #if os(macOS)
    private func currentDefaultOutputDeviceID() -> AudioDeviceID {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address, 0, nil, &size, &deviceID
        )
        return status == noErr ? deviceID : 0
    }

    private func getAudioDeviceType(for deviceID: AudioDeviceID) -> AudioDeviceType {
        guard deviceID != 0 else { return .unknown }

        // 1. Check data source (e.g. built-in 3.5mm jack vs internal speakers)
        var dsAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDataSource,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSource: UInt32 = 0
        var dsSize = UInt32(MemoryLayout<UInt32>.size)
        if AudioObjectGetPropertyData(deviceID, &dsAddress, 0, nil, &dsSize, &dataSource) == noErr {
            let code = String(format: "%c%c%c%c",
                              (dataSource >> 24) & 0xff,
                              (dataSource >> 16) & 0xff,
                              (dataSource >> 8) & 0xff,
                              dataSource & 0xff)
            if code == "hdpn" || code == "head" {
                return .headphones
            }
            if code == "ispk" || code == "spkr" {
                return .speakers
            }
        }

        // 2. Check transport type
        var transAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var transport: UInt32 = 0
        var transSize = UInt32(MemoryLayout<UInt32>.size)
        AudioObjectGetPropertyData(deviceID, &transAddress, 0, nil, &transSize, &transport)

        if transport == kAudioDeviceTransportTypeHDMI ||
           transport == kAudioDeviceTransportTypeDisplayPort ||
           transport == kAudioDeviceTransportTypeAirPlay {
            return .speakers
        }

        // 3. Check device name
        var nameAddress = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var nameCF: CFString = "" as CFString
        var nameSize = UInt32(MemoryLayout<CFString>.size)
        let nameStatus = withUnsafeMutablePointer(to: &nameCF) { ptr in
            AudioObjectGetPropertyData(deviceID, &nameAddress, 0, nil, &nameSize, ptr)
        }

        guard nameStatus == noErr else { return .unknown }
        let name = (nameCF as String).lowercased()

        let headphoneKeywords = [
            "headphone", "headset", "earphone", "airpods", "buds",
            "freeclip", "freebuds", "wh-", "wf-", "quietcomfort",
            "наушник", "навушн", "kopfhörer", "écouteur", "auricular", "cuffie",
            "in-ear", "over-ear", "earbuds", "beats", "galaxy buds", "pixel buds"
        ]
        for kw in headphoneKeywords {
            if name.contains(kw) { return .headphones }
        }

        let speakerKeywords = [
            "speaker", "динамик", "колонк", "soundbar", "lautsprecher",
            "haut-parleur", "altavoz", "altoparlante", "homepod", "echo",
            "tv", "display", "monitor", "audio output", "line out", "jbl flip", "sonos"
        ]
        for kw in speakerKeywords {
            if name.contains(kw) { return .speakers }
        }

        if transport == kAudioDeviceTransportTypeBuiltIn {
            return .speakers
        }

        return .unknown
    }

    private func setupAudioDeviceListeners() {
        let initialDeviceID = AudioHardwareManager.shared.resolvedTargetDeviceID(preferredUID: settings.selectedAudioDeviceUID)
        currentOutputDeviceID = initialDeviceID
        currentDeviceType = getAudioDeviceType(for: initialDeviceID)

        var defaultDeviceAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.handleDeviceOrConfigurationChanged(reason: "defaultDeviceChanged")
                }
            }
        }
        defaultDeviceListenerBlock = block
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &defaultDeviceAddress,
            DispatchQueue.main,
            block
        )

        updateDataSourceListener(for: initialDeviceID)
    }

    private func updateDataSourceListener(for deviceID: AudioDeviceID) {
        if currentListenedDeviceID != 0, let oldBlock = dataSourceListenerBlock {
            var oldAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDataSource,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(currentListenedDeviceID, &oldAddress, DispatchQueue.main, oldBlock)
            dataSourceListenerBlock = nil
            currentListenedDeviceID = 0
        }

        guard deviceID != 0 else { return }

        var dsAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDataSource,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.handleDeviceOrConfigurationChanged(reason: "dataSourceChanged")
                }
            }
        }
        dataSourceListenerBlock = block
        currentListenedDeviceID = deviceID
        AudioObjectAddPropertyListenerBlock(deviceID, &dsAddress, DispatchQueue.main, block)
    }
    #elseif os(iOS)
    private func setupAudioDeviceListeners() {
        setupAudioSessionIOS()
    }

    /// Ensures the iOS `AVAudioSession` playback category is configured and active before engine start/resume.
    @discardableResult
    private func activateAudioSessionIfNeeded() -> Bool {
        let session = AVAudioSession.sharedInstance()
        do {
            do {
                try session.setCategory(.playback, mode: .default, options: [.allowBluetoothA2DP])
            } catch {
                try session.setCategory(.playback, mode: .default, options: [])
            }
            try session.setActive(true)
            return true
        } catch {
            print("Failed to activate AVAudioSession: \(error)")
            return false
        }
    }

    /// Configures the iOS `AVAudioSession` playback category before engine initialization and registers route/interruption observers.
    private func setupAudioSessionIOS() {
        activateAudioSessionIfNeeded()

        notificationObservers.append(
            NotificationCenter.default.addObserver(
                forName: AVAudioSession.routeChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                let reasonValue = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                MainActor.assumeIsolated {
                    guard let self else { return }
                    guard let reasonValue,
                          let reason = AVAudioSession.RouteChangeReason(rawValue: reasonValue) else { return }
                    if reason == .oldDeviceUnavailable {
                        for slot in self.slots { slot.playerNode.pause() }
                        self.engine?.pause()
                        VisualizationEngine.shared.decayToSilence()
                        self.intendedPlaying = false
                        self.isPlaying = false
                        self.stopDisplayLink()
                        self.scheduleRecreateEngine(reason: "routeChange_oldDeviceUnavailable", resumePlaying: false)
                    }
                }
            }
        )

        notificationObservers.append(
            NotificationCenter.default.addObserver(
                forName: AVAudioSession.interruptionNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                let typeValue = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                let optionsValue = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
                MainActor.assumeIsolated {
                    guard let self else { return }
                    guard let typeValue,
                          let type = AVAudioSession.InterruptionType(rawValue: typeValue) else { return }
                    if type == .began {
                        self.isPlaying = false
                        for slot in self.slots { slot.playerNode.pause() }
                        self.engine?.pause()
                        VisualizationEngine.shared.decayToSilence()
                        self.stopDisplayLink()
                    } else if type == .ended {
                        if let optionsValue,
                           AVAudioSession.InterruptionOptions(rawValue: optionsValue).contains(.shouldResume),
                           self.intendedPlaying {
                            self.activateAudioSessionIfNeeded()
                            self.resume()
                        } else {
                            self.intendedPlaying = false
                            self.isPlaying = false
                        }
                    }
                }
            }
        )

        notificationObservers.append(
            NotificationCenter.default.addObserver(
                forName: AVAudioSession.mediaServicesWereResetNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.intendedPlaying = false
                    self.isPlaying = false
                    self.stopDisplayLink()
                    VisualizationEngine.shared.decayToSilence()
                    self.activateAudioSessionIfNeeded()
                    self.scheduleRecreateEngine(reason: "mediaServicesWereReset", resumePlaying: false)
                }
            }
        )
    }
    #endif

    /// Handles audio output route or hardware configuration changes, pausing playback when headphones are unplugged.
    private func handleDeviceOrConfigurationChanged(reason: String) {
        #if os(macOS)
        if isApplyingHardwareConfig || isPreparingHardwarePlay {
            return
        }
        let now = Date()
        if now < suppressRecreateUntil {
            let engineStoppedDuringConfigChange = reason == "configChange" && engine?.isRunning == false && (isPlaying || intendedPlaying)
            if !engineStoppedDuringConfigChange {
                return
            }
        }

        let hal = AudioHardwareManager.shared
        let targetDeviceID = hal.resolvedTargetDeviceID(preferredUID: settings.selectedAudioDeviceUID)
        if reason == "defaultDeviceChanged" {
            if hal.isWithinHogTransitionWindow,
               activeEngineDeviceID != 0,
               hal.isDeviceAlive(activeEngineDeviceID) {
                return
            }
            if targetDeviceID != 0,
               targetDeviceID == activeEngineDeviceID,
               hal.isDeviceAlive(targetDeviceID) {
                // Active device remains alive (explicit selection or currently hogged); ignore system default changes
                return
            }
        }

        let newDeviceID = targetDeviceID
        let newDeviceType = getAudioDeviceType(for: newDeviceID)
        let oldDeviceType = currentDeviceType

        let shouldResume: Bool
        if newDeviceType == .headphones {
            // Preserve previous playback state when headphones are connected
            shouldResume = intendedPlaying
        } else if oldDeviceType == .headphones && newDeviceType == .speakers {
            // Always pause when headphones are unplugged and output switches to speakers
            shouldResume = false
        } else if newDeviceType == .unknown {
            // Pause when switching to an unknown output device
            shouldResume = false
        } else {
            shouldResume = intendedPlaying
        }

        currentOutputDeviceID = newDeviceID
        currentDeviceType = newDeviceType
        updateDataSourceListener(for: newDeviceID)

        if !shouldResume {
            intendedPlaying = false
            isPlaying = false
            AudioHardwareManager.shared.releaseHogMode()
        }

        // Immediately stop displayLink and mute mixer to prevent CoreAudio glitches
        stopDisplayLink()
        engine?.mainMixerNode.outputVolume = 0

        scheduleRecreateEngine(reason: reason, resumePlaying: shouldResume)
        #elseif os(iOS)
        stopDisplayLink()
        engine?.mainMixerNode.outputVolume = 0
        scheduleRecreateEngine(reason: reason, resumePlaying: intendedPlaying)
        #endif
    }

    // MARK: - RG Helper

    private var rgRampTask: Task<Void, Never>?

    private func computeRGGain(for track: Track) -> Float {
        #if os(macOS)
        if settings.directModeEnabled { return 1.0 }
        #endif
        var rgValue: Float?
        var peak: Float?

        if settings.rgMode == "off" {
            // When RG mode is off: if auto-volume leveling is enabled, all tracks use auto calculation
            if settings.autoVolumeLevelingEnabled {
                if let autoResult = AutoVolumeLevelingService.shared.getCachedLoudness(for: track) {
                    rgValue = autoResult.gain
                    peak = autoResult.peak
                }
            } else {
                return 1.0
            }
        } else {
            // When RG mode is track or album: prefer embedded ReplayGain
            switch settings.rgMode {
            case "track":
                rgValue = track.replayGain ?? track.replayGainAlbum
                peak = track.replayGainPeak ?? track.replayGainAlbumPeak
            case "album":
                rgValue = track.replayGainAlbum ?? track.replayGain
                peak = track.replayGainAlbumPeak ?? track.replayGainPeak
            default:
                break
            }
            
            // Fallback to auto-volume leveling if track lacks embedded ReplayGain
            if rgValue == nil && settings.autoVolumeLevelingEnabled {
                if let autoResult = AutoVolumeLevelingService.shared.getCachedLoudness(for: track) {
                    rgValue = autoResult.gain
                    peak = autoResult.peak
                }
            }
        }
        
        let rgGain = rgValue.map { pow(10, $0 / 20.0) } ?? 1.0
        let safeGain = peak.map { min(rgGain, 1.0 / $0) } ?? rgGain
        return min(safeGain, maxAllowedGain) * rgReferenceGain
    }

    private func triggerAutoVolumeLevelingIfNeeded(for track: Track) {
        guard settings.autoVolumeLevelingEnabled else { return }
        
        if settings.rgMode != "off" {
            let hasRG = (settings.rgMode == "album" ? (track.replayGainAlbum ?? track.replayGain) : (track.replayGain ?? track.replayGainAlbum)) != nil
            if hasRG { return }
        }
        
        if AutoVolumeLevelingService.shared.getCachedLoudness(for: track) == nil {
            let trackId = track.id
            AutoVolumeLevelingService.shared.requestLoudness(for: track) { [weak self] result in
                guard let self = self, let _ = result else { return }
                guard !self.slots.isEmpty, self.activeSlot >= 0, self.activeSlot < self.slots.count else { return }
                guard self.slots[self.activeSlot].track?.id == trackId else { return }
                let targetGain = self.computeRGGain(for: track)
                self.rampRGGain(to: targetGain)
            }
        }
    }

    private func rampRGGain(to targetGain: Float, duration: TimeInterval = 0.3) {
        rgRampTask?.cancel()
        rgRampTask = nil
        
        guard !slots.isEmpty, activeSlot >= 0, activeSlot < slots.count else { return }
        let startGain = slots[activeSlot].rgLinearGain
        if abs(startGain - targetGain) < 0.005 {
            slots[activeSlot].rgLinearGain = targetGain
            applySlotGain()
            return
        }
        
        let steps = 15
        let stepIntervalNanos = UInt64((duration / Double(steps)) * 1_000_000_000)
        
        rgRampTask = Task { @MainActor [weak self] in
            for step in 1...steps {
                try? await Task.sleep(nanoseconds: stepIntervalNanos)
                guard !Task.isCancelled, let self = self else { return }
                guard !self.slots.isEmpty, self.activeSlot >= 0, self.activeSlot < self.slots.count else { return }
                
                let progress = Float(step) / Float(steps)
                let currentGain = startGain + (targetGain - startGain) * progress
                self.slots[self.activeSlot].rgLinearGain = currentGain
                self.applySlotGain()
            }
            
            guard !Task.isCancelled, let self = self else { return }
            if !self.slots.isEmpty, self.activeSlot >= 0, self.activeSlot < self.slots.count {
                self.slots[self.activeSlot].rgLinearGain = targetGain
                self.applySlotGain()
            }
            self.rgRampTask = nil
        }
    }

    // MARK: - Device readiness

    /// Verifies that the active audio output device is alive, has a valid sample rate, and exposes output streams.
    private func isDefaultOutputDeviceReady() -> Bool {
        #if os(macOS)
        let deviceID = AudioHardwareManager.shared.resolvedTargetDeviceID(preferredUID: settings.selectedAudioDeviceUID)
        guard deviceID != 0 else { return false }

        // 1. Device must be alive
        var isAlive: UInt32 = 0
        var aliveSize = UInt32(MemoryLayout<UInt32>.size)
        var aliveAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectGetPropertyData(deviceID, &aliveAddress, 0, nil, &aliveSize, &isAlive) == noErr {
            guard isAlive == 1 else { return false }
        }

        // 2. Hardware sample rate must be configured (> 0)
        var sampleRate: Float64 = 0
        var srSize = UInt32(MemoryLayout<Float64>.size)
        var srAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectGetPropertyData(deviceID, &srAddress, 0, nil, &srSize, &sampleRate) == noErr {
            guard sampleRate > 0 else { return false }
        }

        // 3. Available output streams must exist
        var streamAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var streamSize: UInt32 = 0
        let streamStatus = AudioObjectGetPropertyDataSize(
            deviceID, &streamAddress, 0, nil, &streamSize
        )
        return streamStatus == noErr && streamSize > 0
        #elseif os(iOS)
        return AVAudioSession.sharedInstance().currentRoute.outputs.isEmpty == false
        #endif
    }

    // MARK: - Recreate Engine

    /// Schedules an asynchronous rebuild of the `AVAudioEngine` after a hardware route or sleep/wake event.
    private func scheduleRecreateEngine(reason: String, resumePlaying: Bool? = nil) {
        // Avoid interrupting an active track transition
        if crossfadeStarted || isRecreating {
            return
        }
        let now = Date()
        if now < suppressRecreateUntil {
            let engineStoppedDuringConfigChange = reason == "configChange" && engine?.isRunning == false && (isPlaying || intendedPlaying)
            if !engineStoppedDuringConfigChange {
                return
            }
        }
        recreateWorkItem?.cancel()
        recreateGeneration += 1
        let myGen = recreateGeneration
        let targetPlaying = resumePlaying ?? intendedPlaying
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isSleeping, self.recreateGeneration == myGen else { return }
                self.recreateEngine(gen: myGen, reason: reason, resumePlaying: targetPlaying)
            }
        }
        recreateWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: item)
    }

    private func recreateEngine(gen: Int, reason: String, resumePlaying: Bool? = nil) {
        guard !isSleeping, !isRecreating, recreateGeneration == gen else {
            return
        }
        guard !slots.isEmpty,
              activeSlot >= 0, activeSlot < slots.count,
              let restoreTrack = slots[activeSlot].track else {
            return
        }

        isRecreating = true
        suppressRecreateUntil = Date().addingTimeInterval(3.0)

        let restoreTime = currentTime
        let restorePlaying = resumePlaying ?? intendedPlaying
        let restoreVolume = currentUserVolume > 0 ? currentUserVolume : 0.5
        let savedCompletion = completionHandler ?? { }

        engine?.mainMixerNode.outputVolume = 0

        stopCrossfade()
        stopDisplayLink()

        // Safely remove taps before stopping nodes
        blendMixer?.removeTap(onBus: 0)
        engine?.mainMixerNode.removeTap(onBus: 0)

        for slot in slots {
            slot.playerNode.stop()
            // Do not call slot.playerNode.reset() here because on disconnected hardware
            // AudioUnitReset can throw an uncatchable CoreAudio NSException.
        }
        engine?.stop()
        engine = nil
        blendMixer = nil
        environmentNode = nil
        leftSpatialMixer = nil
        rightSpatialMixer = nil
        slots.removeAll()
        activeSlot = 0
        preloadedSlot = nil
        nextCompletion = nil
        preloadRequested = false

        isPlaying = false
        silenceDetected = false
        silenceStartTime = nil
        isFinishingNormally = false

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            MainActor.assumeIsolated {
                self?.attemptRestore(
                    gen: gen,
                    track: restoreTrack,
                    time: restoreTime,
                    playing: restorePlaying,
                    volume: restoreVolume,
                    completion: savedCompletion,
                    attempt: 0
                )
            }
        }
    }

    private func attemptRestore(gen: Int,
                                track: Track,
                                time: TimeInterval,
                                playing: Bool,
                                volume: Float,
                                completion: @escaping () -> Void,
                                attempt: Int) {
        guard recreateGeneration == gen, !isSleeping else {
            isRecreating = false
            return
        }

        #if os(macOS)
        if isPreparingHardwarePlay {
            if attempt < 15 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                    MainActor.assumeIsolated {
                        self?.attemptRestore(
                            gen: gen,
                            track: track,
                            time: time,
                            playing: playing,
                            volume: volume,
                            completion: completion,
                            attempt: attempt + 1
                        )
                    }
                }
            } else {
                isRecreating = false
            }
            return
        }
        #endif

        guard isDefaultOutputDeviceReady() else {
            if attempt < 10 {
                let delay = 0.5 + 0.2 * Double(attempt)
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    MainActor.assumeIsolated {
                        self?.attemptRestore(
                            gen: gen,
                            track: track,
                            time: time,
                            playing: playing,
                            volume: volume,
                            completion: completion,
                            attempt: attempt + 1
                        )
                    }
                }
            } else {
                #if os(macOS)
                if !usingHardwareVolume {
                    self.currentUserVolume = volume
                }
                #else
                self.currentUserVolume = volume
                #endif
                isRecreating = false
            }
            return
        }

        let absStart = (track.cueStartTime ?? 0) + max(0, time)
        #if os(macOS)
        let restoreVolArg: Float? = usingHardwareVolume ? nil : volume
        #else
        let restoreVolArg: Float? = volume
        #endif

        play(
            track,
            volume: restoreVolArg,
            startTime: absStart,
            duration: track.cueStartTime != nil ? track.duration : nil,
            autoplay: playing,
            completion: completion
        )

        #if os(macOS)
        if isPreparingHardwarePlay {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.recreateGeneration == gen, !self.isSleeping else { return }
                    self.verifyRestoreAfterPlay(gen: gen, playing: playing, volume: volume, track: track, time: time, completion: completion, attempt: attempt)
                }
            }
            return
        }
        #endif

        verifyRestoreAfterPlay(gen: gen, playing: playing, volume: volume, track: track, time: time, completion: completion, attempt: attempt)
    }

    private func verifyRestoreAfterPlay(
        gen: Int,
        playing: Bool,
        volume: Float,
        track: Track,
        time: TimeInterval,
        completion: @escaping () -> Void,
        attempt: Int
    ) {
        guard recreateGeneration == gen, !isSleeping else {
            isRecreating = false
            return
        }

        #if os(macOS)
        if isPreparingHardwarePlay && attempt < 15 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                MainActor.assumeIsolated {
                    self?.verifyRestoreAfterPlay(gen: gen, playing: playing, volume: volume, track: track, time: time, completion: completion, attempt: attempt + 1)
                }
            }
            return
        }
        #endif

        guard let engine = self.engine, engine.isRunning else {
            if attempt < 10 {
                let delay = 0.5 + 0.2 * Double(attempt)
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    MainActor.assumeIsolated {
                        self?.attemptRestore(
                            gen: gen,
                            track: track,
                            time: time,
                            playing: playing,
                            volume: volume,
                            completion: completion,
                            attempt: attempt + 1
                        )
                    }
                }
            } else {
                #if os(macOS)
                if !usingHardwareVolume {
                    self.currentUserVolume = volume
                }
                #else
                self.currentUserVolume = volume
                #endif
                isRecreating = false
            }
            return
        }

        self.applySlotGain()
        self.applyVolume()
        self.isRecreating = false

        if playing {
            let checkGen = gen
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.recreateGeneration == checkGen, !self.isSleeping else { return }
                    let engineOK = self.engine?.isRunning == true
                    let playingOK = (self.activeSlot < self.slots.count)
                        ? self.slots[self.activeSlot].playerNode.isPlaying
                        : (self.slots.first?.playerNode.isPlaying ?? false)
                    if !engineOK || !playingOK {
                        self.scheduleRecreateEngine(reason: "watchdog")
                    }
                }
            }
        }
    }

    private func handleGaplessOrCrossfadeDisabled() {
        cancelActiveCrossfade()
        clearPreload()
    }

    func clearPreload() {
        if crossfadeStarted {
            cancelActiveCrossfade()
            return
        }
        if let idx = preloadedSlot, idx < slots.count {
            slots[idx].playerNode.stop()
            slots[idx].mixerNode.outputVolume = 0
            slots[idx].isPreloaded = false
            preloadedSlot = nil
            nextCompletion = nil
            preloadRequested = false
        }
        if isFinishingNormally && isPlaying,
           activeSlot >= 0, activeSlot < slots.count {
            isFinishingNormally = false
            let slot = slots[activeSlot]
            let maxTime = (slot.track?.duration ?? 0) > 0 ? slot.track!.duration : (Double(slot.fileLength) / slot.sampleRate)
            if currentTime >= maxTime - 0.5 { handlePlaybackComplete() }
        }
    }

    func play(_ track: Track, volume: Float? = nil, startTime: TimeInterval? = nil, duration: TimeInterval? = nil, autoplay: Bool = true, completion: @escaping () -> Void) {
        playGeneration += 1
        let myPlayGen = playGeneration
        lastPlayTime = Date()

        cancelActiveCrossfade()
        stopDisplayLink()

        #if os(macOS)
        isPreparingHardwarePlay = false
        pendingPrepareSeekTime = nil
        AudioHardwareManager.shared.cancelDelayedHogRelease()
        if let vol = volume, !usingHardwareVolume {
            currentUserVolume = vol
            applyVolume()
        }
        #else
        if let vol = volume { currentUserVolume = vol; applyVolume() }
        #endif

        let finalGain = computeRGGain(for: track)
        triggerAutoVolumeLevelingIfNeeded(for: track)

        let effectiveStartTime = startTime ?? (track.cueStartTime)
        let effectiveDuration = duration ?? (track.cueStartTime != nil ? track.duration : nil)
        let cueRelativeStart: TimeInterval = {
            if let cueStart = track.cueStartTime {
                return max(0, (effectiveStartTime ?? cueStart) - cueStart)
            }
            return effectiveStartTime ?? 0
        }()

        #if os(macOS)
        let targetDeviceID = AudioHardwareManager.shared.resolvedTargetDeviceID(preferredUID: settings.selectedAudioDeviceUID)
        let wantsHogNow = settings.hogModeEnabled && autoplay
        #endif

        // MARK: - FAST PATH 1: Preloaded Slot
        // If the requested track was already preloaded into the secondary slot, switch immediately!
        if let engine = self.engine,
           engine.isRunning,
           slots.count == 2,
           currentEngineSpatial == effectiveSpatialEnabled,
           let preloadedIdx = preloadedSlot,
           preloadedIdx < slots.count,
           slots[preloadedIdx].track?.id == track.id,
           slots[preloadedIdx].isPreloaded,
           effectiveStartTime == nil || effectiveStartTime == 0 || effectiveStartTime == track.cueStartTime {

            #if os(macOS)
            let preFileRate = slots[preloadedIdx].file?.fileFormat.sampleRate ?? slots[preloadedIdx].sampleRate
            let desiredRate1 = settings.autoSampleRateEnabled
                ? AudioHardwareManager.shared.resolveBestSampleRate(for: preFileRate, on: targetDeviceID)
                : activeEngineSampleRate
            let hwMatches1 = activeEngineDeviceID == targetDeviceID
                && currentEngineDirectMode == settings.directModeEnabled
                && (!settings.autoSampleRateEnabled || abs(activeEngineSampleRate - desiredRate1) <= 1.0)
                && (!wantsHogNow || AudioHardwareManager.shared.currentlyHoggedDeviceID == targetDeviceID)
            #else
            let hwMatches1 = true
            #endif

            if hwMatches1 {
                let oldIndex = activeSlot
                let newSlot = slots[preloadedIdx]

                newSlot.playerNode.volume = 1.0
                newSlot.mixerNode.outputVolume = newSlot.rgLinearGain
                currentTime = cueRelativeStart
                if autoplay {
                    newSlot.playerNode.play()
                    isPlaying = true
                    intendedPlaying = true
                    startDisplayLink()
                } else {
                    isPlaying = false
                    intendedPlaying = false
                }

                // Smoothly mute & stop the old slot without click
                if oldIndex >= 0 && oldIndex < slots.count && oldIndex != preloadedIdx {
                    slots[oldIndex].mixerNode.outputVolume = 0
                    let savedOldTrackId = slots[oldIndex].track?.id
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in
                        MainActor.assumeIsolated {
                            guard let self else { return }
                            guard oldIndex < self.slots.count else { return }
                            if let savedOldTrackId, self.slots[oldIndex].track?.id != savedOldTrackId { return }
                            self.slots[oldIndex].playerNode.stop()
                        }
                    }
                }

                activeSlot = preloadedIdx
                preloadedSlot = nil
                lastPlayTime = Date()
                completionHandler = completion
                nextCompletion = nil
                isSeeking = false
                isFinishingNormally = false
                crossfadeStarted = false
                preloadRequested = false
                silenceDetected = false
                silenceStartTime = nil
                lastPreloadTrackId = nil
                switchingTrack = false

                #if os(macOS)
                AudioHardwareManager.shared.updateMonitoredDevice(
                    targetDeviceID,
                    trackSampleRate: preFileRate,
                    hogEnabled: settings.hogModeEnabled,
                    directEnabled: settings.directModeEnabled,
                    isPlaying: autoplay
                )
                #endif

                if let file = newSlot.file {
                    VisualizationEngine.shared.setAudioFile(file)
                }
                VisualizationEngine.shared.loadWaveformForTrack(track)
                return
            }
        }

        let realURL: URL = {
            if track.url.fragment?.hasPrefix("cue_") == true {
                var components = URLComponents(url: track.url, resolvingAgainstBaseURL: false)
                components?.fragment = nil
                return components?.url ?? track.url
            }
            return track.url
        }()

        guard let audioFile = MediaFormatDetector.openAudioFile(for: realURL) else { completion(); return }
        let format = audioFile.processingFormat
        let nativeFileRate = audioFile.fileFormat.sampleRate > 0 ? audioFile.fileFormat.sampleRate : format.sampleRate

        // MARK: - FAST PATH 2: Running Engine Reuse
        // If the engine is already running and configured, reuse it without rebuilding nodes or restarting CoreAudio!
        #if os(macOS)
        let desiredRate2 = settings.autoSampleRateEnabled
            ? AudioHardwareManager.shared.resolveBestSampleRate(for: nativeFileRate, on: targetDeviceID)
            : activeEngineSampleRate
        let hwMatches2 = activeEngineDeviceID == targetDeviceID
            && currentEngineDirectMode == settings.directModeEnabled
            && (!settings.autoSampleRateEnabled || abs(activeEngineSampleRate - desiredRate2) <= 1.0)
            && (!wantsHogNow || AudioHardwareManager.shared.currentlyHoggedDeviceID == targetDeviceID)
        #else
        let hwMatches2 = true
        #endif

        if let engine = self.engine,
           engine.isRunning,
           slots.count == 2,
           currentEngineSpatial == effectiveSpatialEnabled,
           hwMatches2 {

            let targetIdx = (activeSlot == 0) ? 1 : 0
            let oldIndex = activeSlot

            var targetSlot = slots[targetIdx]
            targetSlot.playerNode.stop()
            targetSlot.playerNode.reset()
            targetSlot.eqNode.reset()
            targetSlot.reverbNode.reset()
            targetSlot.delayNode.reset()

            targetSlot.track = track
            targetSlot.file = audioFile
            targetSlot.fileLength = audioFile.length
            targetSlot.sampleRate = format.sampleRate
            targetSlot.rgLinearGain = finalGain
            targetSlot.isPreloaded = true
            targetSlot.format = format
            targetSlot.cueSeekTime = (track.cueStartTime != nil) ? cueRelativeStart : 0
            targetSlot.cueBaseTime = 0

            setupEQBands(targetSlot.eqNode)
            setupEffects(&targetSlot)

            if let start = effectiveStartTime {
                let startFrame = AVAudioFramePosition(start * format.sampleRate)
                let maxFrame: AVAudioFramePosition
                if let dur = effectiveDuration, dur > 0, track.cueStartTime == nil {
                    maxFrame = min(startFrame + AVAudioFramePosition(dur * format.sampleRate), audioFile.length)
                } else {
                    maxFrame = audioFile.length
                }
                let remaining = maxFrame - startFrame
                if remaining > 0 {
                    targetSlot.playerNode.scheduleSegment(audioFile, startingFrame: startFrame, frameCount: AVAudioFrameCount(remaining), at: nil)
                    targetSlot.seekOffset = start
                } else {
                    targetSlot.playerNode.scheduleFile(audioFile, at: nil)
                    targetSlot.seekOffset = 0
                }
            } else {
                targetSlot.playerNode.scheduleFile(audioFile, at: nil)
                targetSlot.seekOffset = 0
            }

            targetSlot.playerNode.volume = 1.0
            targetSlot.mixerNode.outputVolume = finalGain
            slots[targetIdx] = targetSlot

            currentTime = cueRelativeStart
            if autoplay {
                targetSlot.playerNode.play()
                isPlaying = true
                intendedPlaying = true
                startDisplayLink()
            } else {
                isPlaying = false
                intendedPlaying = false
            }

            // Smoothly mute & stop the old slot without click
            if oldIndex >= 0 && oldIndex < slots.count && oldIndex != targetIdx {
                slots[oldIndex].mixerNode.outputVolume = 0
                let savedOldTrackId = slots[oldIndex].track?.id
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        guard oldIndex < self.slots.count else { return }
                        if let savedOldTrackId, self.slots[oldIndex].track?.id != savedOldTrackId { return }
                        self.slots[oldIndex].playerNode.stop()
                    }
                }
            }

            activeSlot = targetIdx
            preloadedSlot = nil
            lastPlayTime = Date()
            completionHandler = completion
            nextCompletion = nil
            isSeeking = false
            isFinishingNormally = false
            crossfadeStarted = false
            preloadRequested = false
            silenceDetected = false
            silenceStartTime = nil
            lastPreloadTrackId = nil
            switchingTrack = false

            #if os(macOS)
            AudioHardwareManager.shared.updateMonitoredDevice(
                targetDeviceID,
                trackSampleRate: nativeFileRate,
                hogEnabled: settings.hogModeEnabled,
                directEnabled: settings.directModeEnabled,
                isPlaying: autoplay
            )
            #endif

            VisualizationEngine.shared.setAudioFile(audioFile)
            VisualizationEngine.shared.loadWaveformForTrack(track)
            return
        }

        // MARK: - COLD START / GRAPH REBUILD PATH
        teardownCurrentEngineForReconfigure()

        VisualizationEngine.shared.setAudioFile(audioFile)
        VisualizationEngine.shared.loadWaveformForTrack(track)

        #if os(macOS)
        let currentHWRate = targetDeviceID != 0 ? AudioHardwareManager.shared.readNominalSampleRate(on: targetDeviceID) : 0
        let targetHWRate = settings.autoSampleRateEnabled
            ? AudioHardwareManager.shared.resolveBestSampleRate(for: nativeFileRate, on: targetDeviceID)
            : currentHWRate
        let needsSampleRateSwitch = settings.autoSampleRateEnabled && targetDeviceID != 0 && abs(currentHWRate - targetHWRate) > 1.0
        let currentHogOwner = targetDeviceID != 0 ? AudioHardwareManager.shared.readHogModeOwner(on: targetDeviceID) : -1
        let needsHogAcquire = wantsHogNow && targetDeviceID != 0 && currentHogOwner != getpid()
        let needsHogRelease = !wantsHogNow && AudioHardwareManager.shared.currentlyHoggedDeviceID != nil
        let needsAsyncHardwarePrep = needsSampleRateSwitch || needsHogAcquire || needsHogRelease

        if needsAsyncHardwarePrep {
            intendedPlaying = autoplay
            isPreparingHardwarePlay = true
            isApplyingHardwareConfig = true
            suppressRecreateUntil = Date().addingTimeInterval(2.5)
            completionHandler = completion

            Task { @MainActor [weak self] in
                guard let self else { return }
                let prep = await AudioHardwareManager.shared.prepareDeviceForTrack(
                    deviceID: targetDeviceID,
                    trackSampleRate: nativeFileRate,
                    wantsAutoSampleRate: self.settings.autoSampleRateEnabled,
                    wantsHogMode: self.settings.hogModeEnabled && autoplay
                )
                guard self.playGeneration == myPlayGen, !self.isSleeping else {
                    self.isPreparingHardwarePlay = false
                    self.isApplyingHardwareConfig = false
                    self.pendingPrepareSeekTime = nil
                    return
                }
                let deferredSeek = self.pendingPrepareSeekTime
                self.pendingPrepareSeekTime = nil
                let resolvedStartTime: TimeInterval? = deferredSeek.map { (track.cueStartTime ?? 0) + $0 } ?? effectiveStartTime
                let resolvedCueRel: TimeInterval = deferredSeek ?? cueRelativeStart

                self.buildAndStartEngine(
                    track: track,
                    audioFile: audioFile,
                    nativeFileRate: nativeFileRate,
                    targetDeviceID: prep.deviceID,
                    effectiveStartTime: resolvedStartTime,
                    effectiveDuration: effectiveDuration,
                    cueRelativeStart: resolvedCueRel,
                    finalGain: finalGain,
                    autoplay: autoplay,
                    completion: completion
                )
                self.isPreparingHardwarePlay = false
                self.isApplyingHardwareConfig = false
                self.suppressRecreateUntil = Date().addingTimeInterval(1.0)
            }
            return
        }

        isApplyingHardwareConfig = true
        suppressRecreateUntil = Date().addingTimeInterval(1.5)
        if wantsHogNow {
            _ = AudioHardwareManager.shared.acquireHogMode(on: targetDeviceID)
        } else {
            AudioHardwareManager.shared.releaseHogMode()
        }
        defer {
            isApplyingHardwareConfig = false
        }

        buildAndStartEngine(
            track: track,
            audioFile: audioFile,
            nativeFileRate: nativeFileRate,
            targetDeviceID: targetDeviceID,
            effectiveStartTime: effectiveStartTime,
            effectiveDuration: effectiveDuration,
            cueRelativeStart: cueRelativeStart,
            finalGain: finalGain,
            autoplay: autoplay,
            completion: completion
        )
        #else
        buildAndStartEngine(
            track: track,
            audioFile: audioFile,
            nativeFileRate: nativeFileRate,
            targetDeviceID: 0,
            effectiveStartTime: effectiveStartTime,
            effectiveDuration: effectiveDuration,
            cueRelativeStart: cueRelativeStart,
            finalGain: finalGain,
            autoplay: autoplay,
            completion: completion
        )
        #endif
    }

    private func teardownCurrentEngineForReconfigure() {
        volumeFadeTask?.cancel()
        volumeFadeTask = nil
        completionHandler = nil
        nextCompletion = nil
        switchingTrack = false

        engine?.mainMixerNode.outputVolume = 0
        for slot in slots {
            slot.mixerNode.outputVolume = 0
            slot.playerNode.volume = 0
            slot.playerNode.stop()
        }
        blendMixer?.removeTap(onBus: 0)
        engine?.mainMixerNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        blendMixer = nil
        environmentNode = nil
        leftSpatialMixer = nil
        rightSpatialMixer = nil
        slots.removeAll()

        isPlaying = false
        isSeeking = false
        isFinishingNormally = false
        crossfadeStarted = false
        preloadRequested = false
        preloadedSlot = nil
        silenceDetected = false
        silenceStartTime = nil
        lastPreloadTrackId = nil
    }

    private func buildAndStartEngine(
        track: Track,
        audioFile: AVAudioFile,
        nativeFileRate: Double,
        targetDeviceID: UInt32,
        effectiveStartTime: TimeInterval?,
        effectiveDuration: TimeInterval?,
        cueRelativeStart: TimeInterval,
        finalGain: Float,
        autoplay: Bool,
        completion: @escaping () -> Void
    ) {
        let format = audioFile.processingFormat
        let newEngine = AVAudioEngine()

        #if os(macOS)
        let boundDeviceID = bindOutputDevice(targetDeviceID, to: newEngine)
        activeEngineDeviceID = boundDeviceID
        activeEngineSampleRate = boundDeviceID != 0 ? AudioHardwareManager.shared.readNominalSampleRate(on: boundDeviceID) : 0
        currentEngineDirectMode = settings.directModeEnabled
        AudioHardwareManager.shared.updateMonitoredDevice(
            boundDeviceID,
            trackSampleRate: nativeFileRate,
            hogEnabled: settings.hogModeEnabled,
            directEnabled: settings.directModeEnabled,
            isPlaying: autoplay
        )
        updateDirectVolumeMode(for: boundDeviceID)
        #endif

        func makeSlot() -> PlayerSlot {
            let p = AVAudioPlayerNode()
            let e = AVAudioUnitEQ(numberOfBands: 10)
            let r = AVAudioUnitReverb()
            let d = AVAudioUnitDelay()
            let m = AVAudioMixerNode()
            newEngine.attach(p)
            newEngine.attach(e)
            newEngine.attach(r)
            newEngine.attach(d)
            newEngine.attach(m)
            newEngine.connect(p, to: e, format: nil)
            newEngine.connect(e, to: r, format: nil)
            newEngine.connect(r, to: d, format: nil)
            newEngine.connect(d, to: m, format: nil)
            return PlayerSlot(playerNode: p, eqNode: e, reverbNode: r, delayNode: d, mixerNode: m)
        }

        var slot = makeSlot()
        let slot2 = makeSlot()

        let blend = AVAudioMixerNode()
        newEngine.attach(blend)
        newEngine.connect(slot.mixerNode, to: blend, fromBus: 0, toBus: 0, format: nil)
        newEngine.connect(slot2.mixerNode, to: blend, fromBus: 0, toBus: 1, format: nil)
        self.blendMixer = blend

        let rawMainFormat = newEngine.mainMixerNode.outputFormat(forBus: 0)
        let safeSampleRate = rawMainFormat.sampleRate > 0 ? rawMainFormat.sampleRate : 44100.0
        let mainFormat = (rawMainFormat.sampleRate > 0 && rawMainFormat.channelCount > 0)
            ? rawMainFormat
            : (AVAudioFormat(standardFormatWithSampleRate: safeSampleRate, channels: 2) ?? rawMainFormat)

        if effectiveSpatialEnabled {
            let env = AVAudioEnvironmentNode()
            newEngine.attach(env)
            self.environmentNode = env

            env.listenerPosition = AVAudio3DPoint(x: 0, y: 0, z: 0)
            env.listenerAngularOrientation = AVAudio3DAngularOrientation(yaw: 0, pitch: 0, roll: 0)

            if settings.spatialStereoSpeakers {
                let leftMixer = AVAudioMixerNode()
                let rightMixer = AVAudioMixerNode()
                newEngine.attach(leftMixer)
                newEngine.attach(rightMixer)
                self.leftSpatialMixer = leftMixer
                self.rightSpatialMixer = rightMixer
                leftMixer.pan = -1.0
                rightMixer.pan = 1.0

                var leftLayout = AudioChannelLayout()
                leftLayout.mChannelLayoutTag = kAudioChannelLayoutTag_UseChannelDescriptions
                leftLayout.mNumberChannelDescriptions = 1
                leftLayout.mChannelDescriptions = AudioChannelDescription(mChannelLabel: kAudioChannelLabel_Left, mChannelFlags: [], mCoordinates: (0,0,0))
                let leftFmt = AVAudioFormat(standardFormatWithSampleRate: safeSampleRate, channelLayout: AVAudioChannelLayout(layout: &leftLayout))

                var rightLayout = AudioChannelLayout()
                rightLayout.mChannelLayoutTag = kAudioChannelLayoutTag_UseChannelDescriptions
                rightLayout.mNumberChannelDescriptions = 1
                rightLayout.mChannelDescriptions = AudioChannelDescription(mChannelLabel: kAudioChannelLabel_Right, mChannelFlags: [], mCoordinates: (0,0,0))
                let rightFmt = AVAudioFormat(standardFormatWithSampleRate: safeSampleRate, channelLayout: AVAudioChannelLayout(layout: &rightLayout))

                newEngine.connect(blend, to: [
                    AVAudioConnectionPoint(node: leftMixer, bus: 0),
                    AVAudioConnectionPoint(node: rightMixer, bus: 0)
                ], fromBus: 0, format: mainFormat)

                newEngine.connect(leftMixer, to: env, fromBus: 0, toBus: 0, format: leftFmt)
                newEngine.connect(rightMixer, to: env, fromBus: 0, toBus: 1, format: rightFmt)
            } else {
                self.leftSpatialMixer = nil
                self.rightSpatialMixer = nil
                let spatialFormat = AVAudioFormat(standardFormatWithSampleRate: safeSampleRate, channels: 1) ?? mainFormat
                newEngine.connect(blend, to: env, fromBus: 0, toBus: 0, format: spatialFormat)
            }

            applySpatialParameters(to: env, blend: blend)
            newEngine.connect(env, to: newEngine.mainMixerNode, format: mainFormat)
        } else {
            self.leftSpatialMixer = nil
            self.rightSpatialMixer = nil
            newEngine.connect(blend, to: newEngine.mainMixerNode, format: mainFormat)
        }
        newEngine.mainMixerNode.outputVolume = 0.0
        currentEngineSpatial = effectiveSpatialEnabled
        currentEngineSpatialStereo = settings.spatialStereoSpeakers
        slots = [slot, slot2]
        activeSlot = 0

        slot.track = track
        slot.file = audioFile
        slot.fileLength = audioFile.length
        slot.sampleRate = format.sampleRate
        slot.rgLinearGain = finalGain
        slot.isPreloaded = true
        slot.format = format
        slot.cueSeekTime = (track.cueStartTime != nil) ? cueRelativeStart : 0
        slot.cueBaseTime = 0
        slots[0] = slot

        setupEQBands(slots[0].eqNode)
        setupEQBands(slots[1].eqNode)
        setupEffects(&slots[0])
        setupEffects(&slots[1])
        slots[1].mixerNode.outputVolume = 0

        if let start = effectiveStartTime {
            let startFrame = AVAudioFramePosition(start * format.sampleRate)
            let maxFrame: AVAudioFramePosition
            if let dur = effectiveDuration, dur > 0, track.cueStartTime == nil {
                maxFrame = min(startFrame + AVAudioFramePosition(dur * format.sampleRate), audioFile.length)
            } else {
                maxFrame = audioFile.length
            }
            let remaining = maxFrame - startFrame
            if remaining > 0 {
                slots[0].playerNode.scheduleSegment(audioFile, startingFrame: startFrame, frameCount: AVAudioFrameCount(remaining), at: nil)
                slots[0].seekOffset = start
            } else {
                slots[0].playerNode.scheduleFile(audioFile, at: nil)
                slots[0].seekOffset = 0
            }
        } else {
            slots[0].playerNode.scheduleFile(audioFile, at: nil)
            slots[0].seekOffset = 0
        }

        slots[0].playerNode.volume = 1.0
        slots[0].mixerNode.outputVolume = finalGain

        do {
            #if os(iOS)
            if autoplay {
                activateAudioSessionIfNeeded()
            }
            #endif
            try newEngine.start()
            currentTime = cueRelativeStart
            lastPlayTime = Date()
            completionHandler = completion
            engine = newEngine
            if autoplay {
                slots[0].playerNode.play()
                isPlaying = true
                intendedPlaying = true
                startDisplayLink()
            } else {
                isPlaying = false
                intendedPlaying = false
            }

            installTapOnce()

            #if os(iOS)
            if !autoplay {
                newEngine.pause()
            }
            #endif

            let expectedEngineID = ObjectIdentifier(newEngine)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self,
                          let currentEngine = self.engine,
                          ObjectIdentifier(currentEngine) == expectedEngineID else {
                        return
                    }
                    if autoplay && self.intendedPlaying && self.isPlaying {
                        self.rampMainMixerVolume(from: 0.0, to: self.effectiveVolume, steps: 5, stepDurationNanos: 7_000_000)
                    } else {
                        self.applyVolume()
                    }
                }
            }

            #if os(macOS)
            let myPlayGen = self.playGeneration
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self,
                          self.playGeneration == myPlayGen,
                          !self.isPreparingHardwarePlay,
                          !self.isRecreating,
                          self.intendedPlaying,
                          let currentEngine = self.engine,
                          !currentEngine.isRunning else {
                        return
                    }
                    if !self.slots.isEmpty,
                       self.activeSlot >= 0,
                       self.activeSlot < self.slots.count,
                       let currentTrack = self.slots[self.activeSlot].track {
                        let absPos = (currentTrack.cueStartTime ?? 0) + self.currentTime
                        let savedCompletion = self.completionHandler ?? {}
                        self.play(
                            currentTrack,
                            startTime: absPos,
                            duration: currentTrack.cueStartTime != nil ? currentTrack.duration : nil,
                            autoplay: true,
                            completion: savedCompletion
                        )
                    }
                }
            }
            #endif
        } catch {
            for s in slots { s.playerNode.stop() }
            newEngine.stop()
            slots.removeAll()
            engine = nil
            completion()
            return
        }
    }

    private func installTapOnce() {
        guard let engine = engine, engine.isRunning else { return }
        guard let blend = blendMixer else { return }

        blend.removeTap(onBus: 0)
        engine.mainMixerNode.removeTap(onBus: 0)

        let needVis = VisualizationEngine.shared.mode != .off
        let needSil = settings.silenceSkipEnabled
        guard needVis || needSil else { return }

        let format = blend.outputFormat(forBus: 0)
        // Guard: sampleRate and channelCount must be strictly positive,
        // otherwise CoreAudio throws an NSException inside installTap.
        guard format.sampleRate > 0, format.channelCount > 0 else { return }

        VisualizationEngine.shared.currentSampleRate = format.sampleRate

        // @Sendable is required so the closure does not inherit @MainActor isolation
        // from installTapOnce when invoked on the real-time audio rendering thread.
        let isProcessing = OSAllocatedUnfairLock(initialState: false)
        blend.installTap(
            onBus: 0,
            bufferSize: 4096,
            format: format
        ) { @Sendable [weak self, isProcessing] buffer, _ in
            let acquired = isProcessing.withLock { busy -> Bool in
                if busy { return false }
                busy = true
                return true
            }
            guard acquired else { return }
            guard let samples = AudioPlayerService.extractMonoSamples(from: buffer) else {
                isProcessing.withLock { $0 = false }
                return
            }
            DispatchQueue.main.async { [weak self] in
                defer { isProcessing.withLock { $0 = false } }
                MainActor.assumeIsolated {
                    self?.handleAudioSamples(samples)
                }
            }
        }
    }
    private func applySpatialParameters(to env: AVAudioEnvironmentNode, blend: AVAudioMixerNode) {
        let algorithm: AVAudio3DMixingRenderingAlgorithm = {
            switch settings.spatialAlgorithm {
            case "equalPower": return .equalPowerPanning
            case "spherical":  return .sphericalHead
            case "hrtf":
                #if os(iOS)
                // On iOS, the legacy .HRTF implementation requires external 3D impulse response files
                // that Apple does not bundle in iOS, causing CoreAudio to fail with "ERROR : opening 3D files..."
                // and completely mute output. .HRTFHQ uses modern self-contained DSP filters and works properly.
                return .HRTFHQ
                #else
                return .HRTF
                #endif
            case "hrtfHQ":     return .HRTFHQ
            case "soundField": return .soundField
            default:
                #if os(iOS)
                return .HRTFHQ
                #else
                return .HRTF
                #endif
            }
        }()

        let halfSpread = max(0.2, settings.spatialSpeakerSpread / 2.0)
        let zPos = -max(0.1, settings.spatialDistance)

        if settings.spatialStereoSpeakers,
           let leftNode = leftSpatialMixer,
           let rightNode = rightSpatialMixer {
            if let destL = leftNode.destination(forMixer: env, bus: 0) {
                destL.renderingAlgorithm = algorithm
                destL.position = AVAudio3DPoint(
                    x: settings.spatialPan - halfSpread,
                    y: settings.spatialElevation,
                    z: zPos
                )
                destL.reverbBlend = settings.spatialReverbBlend / 100.0
                destL.obstruction = settings.spatialObstruction
                destL.occlusion = settings.spatialOcclusion
            }
            if let destR = rightNode.destination(forMixer: env, bus: 1) {
                destR.renderingAlgorithm = algorithm
                destR.position = AVAudio3DPoint(
                    x: settings.spatialPan + halfSpread,
                    y: settings.spatialElevation,
                    z: zPos
                )
                destR.reverbBlend = settings.spatialReverbBlend / 100.0
                destR.obstruction = settings.spatialObstruction
                destR.occlusion = settings.spatialOcclusion
            }
        } else if let dest = blend.destination(forMixer: env, bus: 0) {
            dest.renderingAlgorithm = algorithm
            dest.position = AVAudio3DPoint(
                x: settings.spatialPan,
                y: settings.spatialElevation,
                z: zPos
            )
            dest.reverbBlend = settings.spatialReverbBlend / 100.0
            dest.obstruction = settings.spatialObstruction
            dest.occlusion = settings.spatialOcclusion
        }

        env.distanceAttenuationParameters.distanceAttenuationModel = .inverse
        env.distanceAttenuationParameters.referenceDistance = 1.0
        env.distanceAttenuationParameters.maximumDistance = 50.0
        env.distanceAttenuationParameters.rolloffFactor = settings.spatialRolloff

        if settings.spatialRoomPreset != "off", let preset = parseSpatialReverbPreset(settings.spatialRoomPreset) {
            env.reverbParameters.enable = true
            env.reverbParameters.loadFactoryReverbPreset(preset)
            env.reverbParameters.level = 0
        } else {
            env.reverbParameters.enable = false
        }
    }

    private func parseSpatialReverbPreset(_ name: String) -> AVAudioUnitReverbPreset? {
        switch name {
        case "smallRoom": return .smallRoom
        case "mediumRoom": return .mediumRoom
        case "largeRoom": return .largeRoom
        case "mediumHall": return .mediumHall
        case "largeHall": return .largeHall
        case "longHall": return .largeHall2
        case "cathedral": return .cathedral
        case "plate": return .plate
        default: return nil
        }
    }

    private func reapplySpatialSettings() {
        let spatialNeedsRebuild = effectiveSpatialEnabled != currentEngineSpatial ||
            (currentEngineSpatial && settings.spatialStereoSpeakers != currentEngineSpatialStereo)

        if !spatialNeedsRebuild {
            if currentEngineSpatial,
               let blend = blendMixer,
               let env = environmentNode {
                applySpatialParameters(to: env, blend: blend)
            }
            return
        }

        guard !slots.isEmpty,
              activeSlot >= 0, activeSlot < slots.count,
              let track = slots[activeSlot].track else {
            currentEngineSpatial = effectiveSpatialEnabled
            currentEngineSpatialStereo = settings.spatialStereoSpeakers
            setupEngine()
            return
        }

        let wasPlaying = isPlaying
        let pos = currentTime
        let absPos = (track.cueStartTime ?? 0) + pos
        // Preserve the current completionHandler so playback advances normally after the track ends
        let savedCompletion = completionHandler

        play(track, startTime: absPos, duration: track.cueStartTime != nil ? track.duration : nil, autoplay: wasPlaying) {
            savedCompletion?()
        }
    }

    /// Downmixes a multi-channel PCM buffer to a mono `Sendable` float array on the audio tap thread.
    nonisolated private static func extractMonoSamples(from buffer: AVAudioPCMBuffer) -> [Float]? {
        guard let channelData = buffer.floatChannelData else { return nil }
        let frameLength = Int(buffer.frameLength)
        let channelCount = Int(buffer.format.channelCount)
        guard frameLength > 0, channelCount > 0 else { return nil }

        var mono = [Float](repeating: 0, count: frameLength)
        for i in 0..<frameLength {
            var sum: Float = 0
            for ch in 0..<channelCount {
                sum += channelData[ch][i]
            }
            mono[i] = sum / Float(channelCount)
        }
        return mono
    }

    ///Forwards extracted mono samples on the main actor to `VisualizationEngine` and silence detection.
    private func handleAudioSamples(_ samples: [Float]) {
        guard isPlaying else { return }
        if VisualizationEngine.shared.isRunning {
            VisualizationEngine.shared.processSamples(samples)
        }
        if settings.silenceSkipEnabled {
            analyzeSamples(samples)
        }
    }

    /// Updates the audio tap on the blend mixer when visualization or silence skip settings change.
    func updateMainMixerTap() {
        guard !crossfadeStarted, !isRecreating else { return }
        guard engine != nil, engine?.isRunning == true else { return }
        installTapOnce()
    }

    private func rampMainMixerVolume(
        from startVol: Float,
        to targetVol: Float,
        steps: Int = 4,
        stepDurationNanos: UInt64 = 6_000_000,
        onComplete: (@MainActor () -> Void)? = nil
    ) {
        volumeFadeTask?.cancel()
        volumeFadeTask = nil

        let clampedStart = min(max(startVol, 0), 2.0)
        let clampedTarget = min(max(targetVol, 0), 2.0)
        engine?.mainMixerNode.outputVolume = clampedStart

        guard steps > 0 else {
            engine?.mainMixerNode.outputVolume = clampedTarget > 0.001 ? effectiveVolume : clampedTarget
            onComplete?()
            return
        }

        volumeFadeTask = Task { @MainActor [weak self] in
            for step in 1...steps {
                try? await Task.sleep(nanoseconds: stepDurationNanos)
                guard !Task.isCancelled, let self else { return }
                let progress = Float(step) / Float(steps)
                let interpolated = clampedStart + (clampedTarget - clampedStart) * progress
                self.engine?.mainMixerNode.outputVolume = interpolated
            }
            guard !Task.isCancelled, let self else { return }
            self.engine?.mainMixerNode.outputVolume = clampedTarget > 0.001 ? self.effectiveVolume : clampedTarget
            self.volumeFadeTask = nil
            onComplete?()
        }
    }

    func pause() {
        crossfadeTimer?.invalidate()
        crossfadeTimer = nil
        if crossfadeStarted, let startTime = crossfadeStartTime {
            let elapsed = Date().timeIntervalSince(startTime)
            savedCrossfadeRemaining = max(0.1, settings.crossfadeDuration - elapsed)
        }
        isPlaying = false
        intendedPlaying = false
        stopDisplayLink()

        #if os(macOS)
        let startVol = engine?.mainMixerNode.outputVolume ?? effectiveVolume
        if startVol > 0.001, engine?.isRunning == true, !slots.isEmpty {
            rampMainMixerVolume(from: startVol, to: 0.0, steps: 3, stepDurationNanos: 5_000_000) { [weak self] in
                guard let self, !self.intendedPlaying else { return }
                for slot in self.slots { slot.playerNode.pause() }
                self.scheduleHogReleaseAfterPauseIfNeeded()
            }
        } else {
            volumeFadeTask?.cancel()
            volumeFadeTask = nil
            engine?.mainMixerNode.outputVolume = 0
            for slot in slots { slot.playerNode.pause() }
            scheduleHogReleaseAfterPauseIfNeeded()
        }
        #else
        for slot in slots { slot.playerNode.pause() }
        engine?.pause()
        VisualizationEngine.shared.decayToSilence()
        #endif
    }

    #if os(macOS)
    /// Releases exclusive CoreAudio Hog Mode back to macOS shortly after pausing so system and other apps regain audio output.
    private func scheduleHogReleaseAfterPauseIfNeeded() {
        guard !intendedPlaying,
              AudioHardwareManager.shared.currentlyHoggedDeviceID != nil else {
            return
        }
        AudioHardwareManager.shared.scheduleDelayedHogRelease(delay: 1.5) { [weak self] in
            guard let self, !self.intendedPlaying else { return false }
            for slot in self.slots { slot.playerNode.pause() }
            self.engine?.stop()
            VisualizationEngine.shared.decayToSilence()
            return true
        }
    }
    #endif

    func resume() {
        volumeFadeTask?.cancel()
        volumeFadeTask = nil
        #if os(iOS)
        activateAudioSessionIfNeeded()
        if let engine = engine {
            if !engine.isRunning {
                do {
                    try engine.start()
                } catch {
                    print("Failed to start engine on resume: \(error)")
                    if !slots.isEmpty,
                       activeSlot >= 0,
                       activeSlot < slots.count,
                       let track = slots[activeSlot].track {
                        let absTime = (track.cueStartTime ?? 0) + currentTime
                        let savedCompletion = completionHandler ?? {}
                        play(
                            track,
                            volume: nil,
                            startTime: absTime,
                            duration: track.cueStartTime != nil ? track.duration : nil,
                            autoplay: true,
                            completion: savedCompletion
                        )
                        return
                    }
                    isPlaying = false
                    intendedPlaying = false
                    return
                }
            }
        } else {
            if !slots.isEmpty,
               activeSlot >= 0,
               activeSlot < slots.count,
               let track = slots[activeSlot].track {
                let absTime = (track.cueStartTime ?? 0) + currentTime
                let savedCompletion = completionHandler ?? {}
                play(
                    track,
                    volume: nil,
                    startTime: absTime,
                    duration: track.cueStartTime != nil ? track.duration : nil,
                    autoplay: true,
                    completion: savedCompletion
                )
                return
            }
            isPlaying = false
            intendedPlaying = false
            return
        }
        #else
        guard let engine = engine else { return }
        AudioHardwareManager.shared.cancelDelayedHogRelease()
        if !slots.isEmpty,
           activeSlot >= 0,
           activeSlot < slots.count,
           let track = slots[activeSlot].track {
            let slot = slots[activeSlot]
            let targetID = AudioHardwareManager.shared.resolvedTargetDeviceID(preferredUID: settings.selectedAudioDeviceUID)
            let trackRate = slot.file?.fileFormat.sampleRate ?? slot.sampleRate
            let desiredRate = settings.autoSampleRateEnabled
                ? AudioHardwareManager.shared.resolveBestSampleRate(for: trackRate, on: targetID)
                : AudioHardwareManager.shared.readNominalSampleRate(on: targetID)
            let currentRate = AudioHardwareManager.shared.readNominalSampleRate(on: targetID)
            let needRateRestore = settings.autoSampleRateEnabled && targetID != 0 && abs(currentRate - desiredRate) > 1.0
            let needHogAcquire = settings.hogModeEnabled && targetID != 0 && AudioHardwareManager.shared.currentlyHoggedDeviceID != targetID
            let needDeviceSwitch = targetID != activeEngineDeviceID

            if !engine.isRunning || needRateRestore || needHogAcquire || needDeviceSwitch {
                let absTime = (track.cueStartTime ?? 0) + currentTime
                let savedCompletion = completionHandler ?? {}
                play(
                    track,
                    volume: nil,
                    startTime: absTime,
                    duration: track.cueStartTime != nil ? track.duration : nil,
                    autoplay: true,
                    completion: savedCompletion
                )
                return
            }
        }
        guard engine.isRunning else { return }
        #endif

        if crossfadeStarted {
            applyVolume()
            resumeCrossfade()
        } else {
            guard activeSlot >= 0, activeSlot < slots.count else { return }
            #if os(macOS)
            engine.mainMixerNode.outputVolume = 0.0
            slots[activeSlot].playerNode.play()
            isPlaying = true
            intendedPlaying = true
            startDisplayLink()
            rampMainMixerVolume(from: 0.0, to: effectiveVolume, steps: 4, stepDurationNanos: 6_000_000)
            #else
            slots[activeSlot].playerNode.play()
            isPlaying = true
            intendedPlaying = true
            startDisplayLink()
            applyVolume()
            #endif
        }
    }

    #if os(iOS)
    /// Reconciles `isPlaying` with the actual `AVAudioEngine` and active player node state.
    func reconcilePlaybackStateWithEngine() {
        guard isPlaying else { return }
        let engineRunning = engine?.isRunning == true
        let nodeRunning = crossfadeStarted || (activeSlot >= 0 && activeSlot < slots.count && slots[activeSlot].playerNode.isPlaying)
        if !engineRunning || !nodeRunning {
            isPlaying = false
            intendedPlaying = false
            stopDisplayLink()
            VisualizationEngine.shared.decayToSilence()
        }
    }
    #endif

    func stop() {
        volumeFadeTask?.cancel()
        volumeFadeTask = nil
        rgRampTask?.cancel()
        rgRampTask = nil
        stopCrossfade()
        stopDisplayLink()
        for slot in slots {
            slot.playerNode.stop()
            slot.playerNode.reset()
            slot.reverbNode.reset()
            slot.delayNode.reset()
            slot.mixerNode.outputVolume = 0
        }
        engine?.mainMixerNode.removeTap(onBus: 0)
        engine?.stop()
        #if os(macOS)
        AudioHardwareManager.shared.releaseAllSynchronously()
        #endif
        isPlaying = false
        intendedPlaying = false
        VisualizationEngine.shared.decayToSilence()
        currentTime = 0
        silenceDetected = false
        silenceStartTime = nil
        isSeeking = false
        isFinishingNormally = false
        lastPreloadTrackId = nil
    }

    func seek(to time: TimeInterval) {
        guard time.isFinite, time >= 0 else { return }
        #if os(macOS)
        if isPreparingHardwarePlay {
            pendingPrepareSeekTime = time
            currentTime = time
            return
        }
        #endif
        commitCrossfadeForSeek()
        lastSeekTime = Date()

        guard !slots.isEmpty,
              activeSlot >= 0,
              activeSlot < slots.count else { return }

        let slot = slots[activeSlot]
        guard let file = slot.file else { return }
        let wasPlaying = isPlaying
        isSeeking = true
        seekGeneration += 1
        let myGen = seekGeneration

        let effectiveTime: Double
        if let cueStart = slot.track?.cueStartTime {
            effectiveTime = max(0, cueStart + time)
        } else {
            effectiveTime = max(0, time)
        }

        let frame = AVAudioFramePosition(max(0, effectiveTime * slot.sampleRate))
        let startFrame = max(0, min(frame, slot.fileLength))

        let maxFrame: AVAudioFramePosition
        if let t = slot.track, t.cueStartTime == nil, t.duration > 0 {
            let endFrame = AVAudioFramePosition(t.duration * slot.sampleRate)
            maxFrame = min(endFrame, slot.fileLength)
        } else {
            maxFrame = slot.fileLength
        }
        let remaining = maxFrame - startFrame

        guard remaining > 0 else {
            isSeeking = false
            handlePlaybackComplete()
            return
        }

        currentTime = time

        var updatedSlot = slots[activeSlot]
        updatedSlot.cueSeekTime = time
        updatedSlot.cueBaseTime = 0
        updatedSlot.seekOffset = effectiveTime
        slots[activeSlot] = updatedSlot

        silenceDetected = false
        silenceStartTime = nil
        lastPreloadTrackId = nil

        slot.playerNode.stop()
        slot.playerNode.reset()
        slot.reverbNode.reset()
        slot.delayNode.reset()
        slot.playerNode.scheduleSegment(file, startingFrame: startFrame, frameCount: AVAudioFrameCount(remaining), at: nil)
        // [PATCH] raw + mixer
        slot.playerNode.volume = 1.0
        slot.mixerNode.outputVolume = slot.rgLinearGain

        if wasPlaying { slot.playerNode.play() }
        isFinishingNormally = false

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            MainActor.assumeIsolated {
                guard let self = self, self.seekGeneration == myGen else { return }
                self.isSeeking = false
            }
        }
    }

    func setVolume(_ volume: Float, allowHardwareWrite: Bool = true) {
        let clamped = min(max(volume, 0), 1)
        #if os(macOS)
        if settings.directModeEnabled && usingHardwareVolume {
            currentUserVolume = clamped
            applyVolume()
            if allowHardwareWrite {
                let devID = activeEngineDeviceID != 0
                    ? activeEngineDeviceID
                    : AudioHardwareManager.shared.resolvedTargetDeviceID(preferredUID: settings.selectedAudioDeviceUID)
                AudioHardwareManager.shared.writeHardwareVolume(clamped, on: devID)
            }
            return
        }
        #endif
        currentUserVolume = clamped
        applyVolume()
    }

    private func applyVolume() {
        engine?.mainMixerNode.outputVolume = effectiveVolume
    }

    private func applySlotGain() {
        guard !slots.isEmpty,
              activeSlot >= 0,
              activeSlot < slots.count else { return }
        guard !crossfadeStarted else { return }
        slots[activeSlot].playerNode.volume = 1.0
        slots[activeSlot].mixerNode.outputVolume = slots[activeSlot].rgLinearGain
    }

    func applyCurrentRG() {
        guard !crossfadeStarted else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                MainActor.assumeIsolated {
                    self?.applyCurrentRG()
                }
            }
            return
        }
        guard !slots.isEmpty, activeSlot >= 0, activeSlot < slots.count else { return }
        guard let track = slots[activeSlot].track else { return }
        let newGain = computeRGGain(for: track)
        slots[activeSlot].rgLinearGain = newGain
        applySlotGain()
        if let preIdx = preloadedSlot, preIdx < slots.count, let preTrack = slots[preIdx].track {
            slots[preIdx].rgLinearGain = computeRGGain(for: preTrack)
        }
        triggerAutoVolumeLevelingIfNeeded(for: track)
    }

    // MARK: - Preload

    func preloadNextTrack(_ track: Track, volume: Float? = nil, completion: @escaping () -> Void) {
        guard !crossfadeStarted,
              !isSeeking,
              !isFinishingNormally,
              !switchingTrack else { return }

        guard engine?.isRunning == true, slots.count == 2 else {
            completion()
            return
        }

        let nextIndex = activeSlot == 0 ? 1 : 0
        if let preIdx = preloadedSlot, preIdx == nextIndex, slots[nextIndex].isPreloaded, slots[nextIndex].track?.id == track.id {
            return
        }
        
        let now = Date()
        if lastPreloadTrackId == track.id && now.timeIntervalSince(lastPreloadTime) < 0.5 {
            return
        }
        lastPreloadTrackId = track.id
        lastPreloadTime = now
        
        let myPlayGen = playGeneration

        let realURL: URL
        let preloadStartTime: TimeInterval?
        if track.url.fragment?.hasPrefix("cue_") == true {
            var components = URLComponents(url: track.url, resolvingAgainstBaseURL: false)
            components?.fragment = nil
            realURL = components?.url ?? track.url
            preloadStartTime = track.cueStartTime
        } else {
            realURL = track.url
            preloadStartTime = nil
        }

        if settings.autoVolumeLevelingEnabled {
            let needsAuto: Bool
            if settings.rgMode == "off" {
                needsAuto = true
            } else {
                let hasRG = (settings.rgMode == "album" ? (track.replayGainAlbum ?? track.replayGain) : (track.replayGain ?? track.replayGainAlbum)) != nil
                needsAuto = !hasRG
            }

            if needsAuto && AutoVolumeLevelingService.shared.getCachedLoudness(for: track) == nil {
                let trackId = track.id
                AutoVolumeLevelingService.shared.requestLoudness(for: track) { [weak self] _ in
                    guard let self = self else { return }
                    if let preIdx = self.preloadedSlot, preIdx < self.slots.count, self.slots[preIdx].track?.id == trackId {
                        self.slots[preIdx].rgLinearGain = self.computeRGGain(for: track)
                    }
                }
            }
        }

        Task { @MainActor [weak self] in
            let boxed: SendableAudioFile? = await Task.detached(priority: .userInitiated) {
                guard let file = MediaFormatDetector.openAudioFile(for: realURL) else { return nil }
                return SendableAudioFile(file: file)
            }.value

            guard let self = self, let boxed = boxed else {
                self?.preloadRequested = false
                return
            }

            self.applyPreload(
                audioFile: boxed.file,
                track: track,
                preloadStartTime: preloadStartTime,
                myPlayGen: myPlayGen,
                volume: volume,
                completion: completion
            )
        }
    }

    private func applyPreload(
        audioFile: AVAudioFile,
        track: Track,
        preloadStartTime: TimeInterval?,
        myPlayGen: Int,
        volume: Float?,
        completion: @escaping () -> Void
    ) {
        guard playGeneration == myPlayGen,
              let engine = self.engine,
              engine.isRunning,
              slots.count == 2,
              !crossfadeStarted,
              !switchingTrack,
              !isFinishingNormally else {
            preloadRequested = false
            return
        }

        let nextIndex = activeSlot == 0 ? 1 : 0
        if let preIdx = preloadedSlot, preIdx == nextIndex, slots[nextIndex].isPreloaded, slots[nextIndex].track?.id == track.id {
            preloadRequested = false
            return
        }
        let newFormat = audioFile.processingFormat
        
        var slot = slots[nextIndex]
        
        slot.playerNode.stop()
        slot.playerNode.reset()
        
        slot.eqNode.reset()
        slot.reverbNode.reset()
        slot.delayNode.reset()
        
        let finalGain = computeRGGain(for: track)
        
        slot.format = newFormat
        slot.track = track
        slot.file = audioFile
        slot.fileLength = audioFile.length
        slot.sampleRate = newFormat.sampleRate
        slot.rgLinearGain = finalGain
        slot.isPreloaded = true
        slot.cueSeekTime = 0
        setupEQBands(slot.eqNode)
        setupEffects(&slot)
        
        if let start = preloadStartTime {
            let startFrame = AVAudioFramePosition(start * newFormat.sampleRate)
            let frameCount: AVAudioFrameCount
            if track.duration > 0 {
                frameCount = AVAudioFrameCount(track.duration * newFormat.sampleRate)
            } else {
                frameCount = AVAudioFrameCount(audioFile.length - startFrame)
            }
            let safeFrameCount = min(frameCount, AVAudioFrameCount(audioFile.length - startFrame))
            if safeFrameCount > 0 {
                slot.playerNode.scheduleSegment(audioFile, startingFrame: startFrame, frameCount: safeFrameCount, at: nil, completionHandler: nil)
                slot.seekOffset = start
            } else {
                slot.playerNode.scheduleFile(audioFile, at: nil, completionHandler: nil)
                slot.seekOffset = 0
            }
        } else {
            slot.playerNode.scheduleFile(audioFile, at: nil, completionHandler: nil)
            slot.seekOffset = 0
        }
        
        // Keep playerNode at unity gain and mute mixerNode until transition starts
        slot.playerNode.volume = 1.0
        slot.mixerNode.outputVolume = 0
        
        slots[nextIndex] = slot
        
        preloadedSlot = nextIndex
        nextCompletion = completion
        preloadRequested = false
        #if os(macOS)
        if let vol = volume, !usingHardwareVolume { currentUserVolume = vol; applyVolume() }
        #else
        if let vol = volume { currentUserVolume = vol; applyVolume() }
        #endif
    }

    // MARK: - Crossfade

    @discardableResult
    private func startCrossfade() -> Bool {
        #if os(macOS)
        if settings.directModeEnabled { return false }
        if settings.autoSampleRateEnabled,
           let nextIdx = preloadedSlot,
           nextIdx < slots.count,
           let nextFile = slots[nextIdx].file {
            let targetID = activeEngineDeviceID != 0
                ? activeEngineDeviceID
                : AudioHardwareManager.shared.resolvedTargetDeviceID(preferredUID: settings.selectedAudioDeviceUID)
            let nextRate = nextFile.fileFormat.sampleRate > 0 ? nextFile.fileFormat.sampleRate : slots[nextIdx].sampleRate
            let desiredNextRate = AudioHardwareManager.shared.resolveBestSampleRate(for: nextRate, on: targetID)
            if abs(desiredNextRate - activeEngineSampleRate) > 1.0 {
                return false
            }
        }
        #endif
        guard !crossfadeStarted,
              let nextIndex = preloadedSlot,
              nextIndex < slots.count,
              let engine = engine,
              engine.isRunning,
              activeSlot >= 0, activeSlot < slots.count else {
            return false
        }

        let oldIndex = activeSlot
        let oldSlot = slots[oldIndex]
        let newSlot = slots[nextIndex]

        let oldMaxTime: Double = {
            if let t = oldSlot.track, t.cueStartTime != nil, t.duration > 0 {
                return t.duration
            }
            return Double(oldSlot.fileLength) / oldSlot.sampleRate
        }()
        let remainingOld = oldMaxTime - currentTime

        guard remainingOld > 0.5,
              remainingOld <= settings.crossfadeDuration + 1.0,
              currentTime >= min(2.0, oldMaxTime * 0.2) else {
            slots[nextIndex].playerNode.stop()
            slots[nextIndex].mixerNode.outputVolume = 0
            slots[nextIndex].isPreloaded = false
            preloadedSlot = nil
            nextCompletion = nil
            preloadRequested = false
            return false
        }

        crossfadeTimer?.invalidate()
        crossfadeTimer = nil
        crossfadeTimeoutWorkItem?.cancel()
        crossfadeTimeoutWorkItem = nil

        let nextMaxTime: Double = {
            if let t = newSlot.track, t.cueStartTime != nil, t.duration > 0 {
                return t.duration
            }
            return Double(newSlot.fileLength) / newSlot.sampleRate
        }()
        let maxByNext = max(0.3, nextMaxTime / 3)
        let duration = min(settings.crossfadeDuration, remainingOld, maxByNext)

        crossfadeStarted = true
        isFinishingNormally = true
        switchingTrack = true
        let savedNextIndex = nextIndex

        if let newTrack = newSlot.track {
            NotificationCenter.default.post(name: .crossfadeStarted, object: newTrack)
        }

        self.currentTime = 0

        newSlot.playerNode.volume = 1.0
        newSlot.mixerNode.outputVolume = 0
        newSlot.playerNode.play()

        let startTime = Date()
        crossfadeStartTime = startTime

        let timer = Timer(timeInterval: 0.016, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.crossfadeStarted else {
                    self?.crossfadeTimer?.invalidate()
                    return
                }
                guard oldIndex < self.slots.count,
                      savedNextIndex < self.slots.count else {
                    self.crossfadeTimer?.invalidate()
                    return
                }

                let oldSlot = self.slots[oldIndex]
                let newSlot = self.slots[savedNextIndex]

                let oldTarget = oldSlot.rgLinearGain
                let newTarget = newSlot.rgLinearGain

                let elapsed = Date().timeIntervalSince(startTime)
                let progress = Float(min(elapsed / duration, 1.0))

                oldSlot.playerNode.volume = 1.0
                newSlot.playerNode.volume = 1.0
                oldSlot.mixerNode.outputVolume = oldTarget * (1.0 - progress)
                newSlot.mixerNode.outputVolume = newTarget * progress

                if progress >= 1.0 {
                    self.crossfadeTimer?.invalidate()
                    self.crossfadeTimer = nil
                    oldSlot.playerNode.stop()
                    oldSlot.mixerNode.outputVolume = 0

                    self.activeSlot = savedNextIndex
                    self.preloadedSlot = nil
                    self.crossfadeStarted = false
                    self.isFinishingNormally = false
                    self.switchingTrack = false
                    self.lastPlayTime = Date()
                    self.completionHandler = self.nextCompletion
                    self.nextCompletion = nil

                    if let newTrack = newSlot.track {
                        NotificationCenter.default.post(name: .trackChanged, object: newTrack)
                    }

                    self.applyVolume()
                    if !self.slots[self.activeSlot].playerNode.isPlaying {
                        self.slots[self.activeSlot].playerNode.play()
                    }
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        crossfadeTimer = timer

        crossfadeTimeoutWorkItem?.cancel()
        let timeoutItem = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self,
                      self.crossfadeStarted,
                      self.isPlaying else { return }
                self.forceCompleteCrossfade(oldIndex: oldIndex, newIndex: savedNextIndex)
            }
        }
        crossfadeTimeoutWorkItem = timeoutItem
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + 1.0, execute: timeoutItem)

        return true
    }

    private func resumeCrossfade() {
        guard crossfadeStarted else { return }

        guard let newIndex = preloadedSlot, newIndex < slots.count else { return }
        let oldIndex = activeSlot
        guard oldIndex >= 0, oldIndex < slots.count else { return }

        let oldSlot = slots[oldIndex]
        let newSlot = slots[newIndex]

        oldSlot.playerNode.play()
        newSlot.playerNode.play()
        isPlaying = true
        startDisplayLink()

        let newVolumeAtStart = newSlot.mixerNode.outputVolume
        let newTargetVolume = newSlot.rgLinearGain

        let remainingProgress = newTargetVolume > 0 ? 1.0 - (newVolumeAtStart / newTargetVolume) : 0
        let remainingDuration = savedCrossfadeRemaining > 0
            ? savedCrossfadeRemaining
            : max(0.1, settings.crossfadeDuration * Double(remainingProgress))

        let startTime = Date()
        crossfadeStartTime = startTime

        if newTargetVolume > 0 {
            let frac = newVolumeAtStart / newTargetVolume
            self.currentTime = max(0, settings.crossfadeDuration * Double(frac))
        } else {
            self.currentTime = 0
        }

        crossfadeTimer?.invalidate()

        let timer = Timer(timeInterval: 0.016, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.crossfadeStarted else {
                    self?.crossfadeTimer?.invalidate()
                    return
                }
                guard oldIndex < self.slots.count,
                      newIndex < self.slots.count else {
                    self.crossfadeTimer?.invalidate()
                    return
                }

                let oldSlot = self.slots[oldIndex]
                let newSlot = self.slots[newIndex]

                let oldTarget = oldSlot.rgLinearGain
                let newTarget = newSlot.rgLinearGain

                let elapsed = Date().timeIntervalSince(startTime)
                let progress = Float(min(elapsed / remainingDuration, 1.0))

                oldSlot.playerNode.volume = 1.0
                newSlot.playerNode.volume = 1.0
                oldSlot.mixerNode.outputVolume = oldTarget * (1.0 - progress)
                newSlot.mixerNode.outputVolume = newVolumeAtStart + (newTarget - newVolumeAtStart) * progress

                if progress >= 1.0 {
                    self.crossfadeTimer?.invalidate()
                    self.crossfadeTimer = nil
                    oldSlot.playerNode.stop()
                    oldSlot.mixerNode.outputVolume = 0
                    self.activeSlot = newIndex
                    self.preloadedSlot = nil
                    self.crossfadeStarted = false
                    self.isFinishingNormally = false
                    self.switchingTrack = false
                    self.completionHandler = self.nextCompletion
                    self.nextCompletion = nil

                    self.lastPlayTime = Date()

                    if let newTrack = newSlot.track {
                        NotificationCenter.default.post(name: .trackChanged, object: newTrack)
                    }

                    self.applyVolume()
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        crossfadeTimer = timer
    }

    private func commitCrossfadeForSeek() {
        guard crossfadeStarted else {
            if let idx = preloadedSlot, idx < slots.count {
                slots[idx].playerNode.stop()
                slots[idx].mixerNode.outputVolume = 0
                slots[idx].isPreloaded = false
                preloadedSlot = nil
                nextCompletion = nil
                preloadRequested = false
            }
            return
        }

        crossfadeTimer?.invalidate()
        crossfadeTimer = nil
        crossfadeTimeoutWorkItem?.cancel()
        crossfadeTimeoutWorkItem = nil

        let nextIdx = preloadedSlot ?? (activeSlot == 0 ? 1 : 0)

        if activeSlot >= 0, activeSlot < slots.count {
            slots[activeSlot].playerNode.stop()
            slots[activeSlot].mixerNode.outputVolume = 0
        }

        activeSlot = nextIdx
        if nextIdx >= 0, nextIdx < slots.count {
            // [PATCH] raw + mixer
            slots[nextIdx].playerNode.volume = 1.0
            slots[nextIdx].mixerNode.outputVolume = slots[nextIdx].rgLinearGain
            if !slots[nextIdx].playerNode.isPlaying {
                slots[nextIdx].playerNode.play()
            }
        }
        currentTime = 0

        let savedCompletion = nextCompletion

        crossfadeStarted = false
        crossfadeStartTime = nil
        savedCrossfadeRemaining = 0
        switchingTrack = false
        isFinishingNormally = false
        preloadedSlot = nil
        preloadRequested = false
        completionHandler = savedCompletion
        nextCompletion = nil

        if nextIdx >= 0, nextIdx < slots.count, let track = slots[nextIdx].track {
            NotificationCenter.default.post(name: .trackChanged, object: track)
        }
    }

    private func stopCrossfade() {
        cancelActiveCrossfade()
    }

    /// Cancels any active crossfade and restores the active slot to its full target gain.
    func cancelActiveCrossfade() {
        rgRampTask?.cancel()
        rgRampTask = nil
        crossfadeTimer?.invalidate()
        crossfadeTimer = nil
        crossfadeTimeoutWorkItem?.cancel()
        crossfadeTimeoutWorkItem = nil
        crossfadeStarted = false
        crossfadeStartTime = nil
        savedCrossfadeRemaining = 0
        switchingTrack = false
        isFinishingNormally = false

        // Ensure active slot is restored to full target volume
        if activeSlot >= 0, activeSlot < slots.count {
            let active = slots[activeSlot]
            active.playerNode.volume = 1.0
            active.mixerNode.outputVolume = active.rgLinearGain
        }

        // Clean up secondary slot if it was preloaded or crossfading
        if let nextIdx = preloadedSlot, nextIdx < slots.count, nextIdx != activeSlot {
            slots[nextIdx].playerNode.stop()
            slots[nextIdx].mixerNode.outputVolume = 0
            slots[nextIdx].isPreloaded = false
        }
        preloadedSlot = nil
        preloadRequested = false
        nextCompletion = nil
    }

    private func forceCompleteCrossfade(oldIndex: Int, newIndex: Int) {
        crossfadeTimer?.invalidate()
        crossfadeTimer = nil
        crossfadeTimeoutWorkItem?.cancel()
        crossfadeTimeoutWorkItem = nil

        if oldIndex >= 0, oldIndex < slots.count {
            slots[oldIndex].playerNode.stop()
            slots[oldIndex].mixerNode.outputVolume = 0
        }
        if newIndex >= 0, newIndex < slots.count {
            slots[newIndex].playerNode.volume = 1.0
            slots[newIndex].mixerNode.outputVolume = slots[newIndex].rgLinearGain
        }

        activeSlot = newIndex
        currentTime = 0
        preloadedSlot = nil
        crossfadeStarted = false
        isFinishingNormally = false
        switchingTrack = false
        lastPlayTime = Date()
        completionHandler = nextCompletion
        nextCompletion = nil
        crossfadeStartTime = nil
        savedCrossfadeRemaining = 0

        if newIndex >= 0, newIndex < slots.count, let newTrack = slots[newIndex].track {
            NotificationCenter.default.post(name: .trackChanged, object: newTrack)
        }
    }

    // MARK: - EQ
    private func setupEffects(_ slot: inout PlayerSlot) {
        let effects = AudioEffectsManager.shared
        #if os(macOS)
        let direct = settings.directModeEnabled
        #else
        let direct = false
        #endif

        // Reverb
        if direct || effects.reverbPreset == "off" || effects.reverbWetDry <= 0 {
            slot.reverbNode.wetDryMix = 0
            slot.reverbNode.bypass = true
        } else {
            if let preset = Self.reverbPreset(from: effects.reverbPreset) {
                slot.reverbNode.loadFactoryPreset(preset)
            }
            slot.reverbNode.wetDryMix = effects.reverbWetDry
            slot.reverbNode.bypass = false
        }

        // Delay
        if direct || !effects.delayEnabled || effects.delayWetDry <= 0 {
            slot.delayNode.wetDryMix = 0
            slot.delayNode.bypass = true
        } else {
            slot.delayNode.delayTime = TimeInterval(effects.delayTime)
            slot.delayNode.feedback = effects.delayFeedback
            slot.delayNode.lowPassCutoff = effects.delayLowPassCutoff
            slot.delayNode.wetDryMix = effects.delayWetDry
            slot.delayNode.bypass = false
        }
    }

    private func updateAllEffects() {
        for i in slots.indices {
            setupEffects(&slots[i])
        }
    }

    private static func reverbPreset(from id: String) -> AVAudioUnitReverbPreset? {
        switch id {
        case "smallRoom":     return .smallRoom
        case "mediumRoom":    return .mediumRoom
        case "largeRoom":     return .largeRoom
        case "mediumHall":    return .mediumHall
        case "largeHall":     return .largeHall
        case "mediumChamber": return .mediumChamber
        case "largeChamber":  return .largeChamber
        case "plate":         return .plate
        case "cathedral":     return .cathedral
        default:              return nil
        }
    }

    private func setupEQBands(_ eq: AVAudioUnitEQ) {
        let bands = eqManager.bands
        #if os(macOS)
        let direct = settings.directModeEnabled
        #else
        let direct = false
        #endif
        let enabled = eqManager.isEnabled && !direct
        eq.bypass = !enabled
        for (index, band) in bands.enumerated() {
            guard index < eq.bands.count else { break }
            let p = eq.bands[index]
            p.filterType = .parametric
            p.frequency = Float(band.frequency)
            p.bandwidth = 1.0
            p.gain = enabled ? band.gain : 0
            p.bypass = !enabled
        }
    }

    private func updateAllEQs() { for slot in slots { setupEQBands(slot.eqNode) } }

    // MARK: - Display Link

    private func startDisplayLink() {
        stopDisplayLink()
        let interval = Int(settings.progressUpdateInterval)
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: .milliseconds(interval))

        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self = self, self.engine?.isRunning == true, self.isPlaying else { return }

                let readingIndex: Int
                let isCrossfading = self.crossfadeStarted
                if isCrossfading,
                   let nextIdx = self.preloadedSlot,
                   nextIdx >= 0, nextIdx < self.slots.count {
                    readingIndex = nextIdx
                } else {
                    readingIndex = self.activeSlot
                }
                guard readingIndex >= 0, readingIndex < self.slots.count else { return }
                let readingSlot = self.slots[readingIndex]

                let rawTime: TimeInterval? = {
                    guard let nodeTime = readingSlot.playerNode.lastRenderTime,
                          let playerTime = readingSlot.playerNode.playerTime(forNodeTime: nodeTime) else {
                        return nil
                    }
                    guard playerTime.sampleRate > 0 else { return nil }
                    let segmentTime = Double(playerTime.sampleTime) / playerTime.sampleRate
                    if segmentTime.isNaN || segmentTime.isInfinite { return nil }
                    if segmentTime < 0 { return nil }

                    if isCrossfading {
                        return segmentTime
                    }
                    if readingSlot.track?.cueStartTime != nil {
                        return (readingSlot.cueSeekTime ?? 0) + max(0, segmentTime - readingSlot.cueBaseTime)
                    }
                    return readingSlot.seekOffset + segmentTime
                }()

                guard let rawTime else { return }

                let timeSincePlay = Date().timeIntervalSince(self.lastPlayTime)
                let timeSinceSeek = Date().timeIntervalSince(self.lastSeekTime)
                let transitionGraceActive = timeSincePlay < 1.0 || timeSinceSeek < 1.2

                // Filter out stale CoreAudio render timestamps during rapid transitions
                if timeSincePlay < 0.6 && readingSlot.seekOffset == 0 && readingSlot.cueSeekTime == 0 && rawTime > 2.0 {
                    return
                }

                let maxTimeForSlot: Double = {
                    if let t = readingSlot.track, t.cueStartTime != nil, t.duration > 0 {
                        return t.duration
                    }
                    return Double(readingSlot.fileLength) / readingSlot.sampleRate
                }()

                let currentTimeValue = max(0, min(rawTime, maxTimeForSlot))
                self.currentTime = currentTimeValue

                if !self.crossfadeStarted && !self.isSeeking && self.isPlaying && !transitionGraceActive {
                    let activeSlot = self.slots[self.activeSlot]
                    let maxTime: Double
                    if let track = activeSlot.track, track.cueStartTime != nil, track.duration > 0 {
                        maxTime = track.duration
                    } else {
                        maxTime = Double(activeSlot.fileLength) / activeSlot.sampleRate
                    }
                    let remaining = maxTime - currentTimeValue

                    #if os(macOS)
                    let allowCrossfade = self.settings.crossfadeEnabled && !self.settings.directModeEnabled
                    #else
                    let allowCrossfade = self.settings.crossfadeEnabled
                    #endif
                    if allowCrossfade && remaining <= (self.settings.crossfadeDuration + 5.0) && self.preloadedSlot == nil && !self.preloadRequested {
                        self.preloadRequested = true
                        NotificationCenter.default.post(name: .prepareNextTrack, object: nil)
                    }
                    if self.settings.gaplessEnabled && remaining <= 3.0 && self.preloadedSlot == nil && !self.preloadRequested {
                        self.preloadRequested = true
                        NotificationCenter.default.post(name: .prepareNextTrack, object: nil)
                    }
                    if allowCrossfade &&
                       remaining <= self.settings.crossfadeDuration &&
                       currentTimeValue >= min(2.0, maxTime * 0.2) &&
                       self.preloadedSlot != nil {
                        self.startCrossfade()
                    }

                    if currentTimeValue >= maxTime - 0.02 && self.isPlaying && !self.isSeeking && !self.isFinishingNormally {
                        self.handlePlaybackComplete()
                    }
                }
            }
        }
        timer.resume()
        displayLink = timer
    }

    private func stopDisplayLink() {
        displayLink?.cancel()
        displayLink = nil
    }

    private func restartDisplayLink() {
        guard isPlaying else { return }
        stopDisplayLink()
        startDisplayLink()
    }


    private func isConsecutiveCUE(current: Track?, next: Track?) -> Bool {
        guard let current, let next else { return false }
        guard let curCue = current.cueStartTime, let nextCue = next.cueStartTime else { return false }
        let curPath = current.url.deletingPathExtension().path
        let nextPath = next.url.deletingPathExtension().path
        guard current.url.path == next.url.path || curPath == nextPath else { return false }
        return abs((curCue + current.duration) - nextCue) < 0.25
    }

    private func handlePlaybackComplete() {
        guard !isFinishingNormally else { return }
        isFinishingNormally = true

        if let nextIndex = preloadedSlot, nextIndex < slots.count, slots[nextIndex].isPreloaded {
            #if os(macOS)
            let allowCrossfade = settings.crossfadeEnabled && !settings.directModeEnabled
            let requiresSampleRateSwitch: Bool = {
                guard settings.autoSampleRateEnabled,
                      let nextFile = slots[nextIndex].file else { return false }
                let targetID = activeEngineDeviceID != 0
                    ? activeEngineDeviceID
                    : AudioHardwareManager.shared.resolvedTargetDeviceID(preferredUID: settings.selectedAudioDeviceUID)
                let nextRate = nextFile.fileFormat.sampleRate > 0 ? nextFile.fileFormat.sampleRate : slots[nextIndex].sampleRate
                let desiredNextRate = AudioHardwareManager.shared.resolveBestSampleRate(for: nextRate, on: targetID)
                return abs(desiredNextRate - activeEngineSampleRate) > 1.0
            }()
            #else
            let allowCrossfade = settings.crossfadeEnabled
            #endif

            if allowCrossfade {
                if startCrossfade() { return }
            } else {
                #if os(macOS)
                if requiresSampleRateSwitch {
                    slots[nextIndex].playerNode.stop()
                    slots[nextIndex].mixerNode.outputVolume = 0
                    slots[nextIndex].isPreloaded = false
                    preloadedSlot = nil
                    nextCompletion = nil
                    preloadRequested = false
                } else {
                    performGaplessTransition(to: nextIndex)
                    return
                }
                #else
                performGaplessTransition(to: nextIndex)
                return
                #endif
            }
        }

        if let handler = completionHandler {
            completionHandler = nil
            currentTime = 0
            isFinishingNormally = false
            stopDisplayLink()
            handler()
        } else {
            if activeSlot >= 0, activeSlot < slots.count {
                slots[activeSlot].playerNode.stop()
                slots[activeSlot].reverbNode.reset()
                slots[activeSlot].delayNode.reset()
                slots[activeSlot].mixerNode.outputVolume = 0
            }
            isPlaying = false
            intendedPlaying = false
            currentTime = 0
            isFinishingNormally = false
        }
    }

    private func performGaplessTransition(to nextIndex: Int) {
        let oldIndex = activeSlot
        let oldSlot = slots[oldIndex]
        let newSlot = slots[nextIndex]
        guard let engine = engine, engine.isRunning else { return }

        if isConsecutiveCUE(current: oldSlot.track, next: newSlot.track) {
            let currentSegmentTime: Double = {
                if let nodeTime = engine.outputNode.lastRenderTime,
                   let playerTime = oldSlot.playerNode.playerTime(forNodeTime: nodeTime) {
                    let seg = Double(playerTime.sampleTime) / playerTime.sampleRate
                    if !seg.isNaN && !seg.isInfinite && seg >= 0 {
                        return seg
                    }
                }
                return oldSlot.cueBaseTime + (oldSlot.track?.duration ?? 0)
            }()

            var updatedOldSlot = oldSlot
            guard let nextTrack = newSlot.track else { return }
            updatedOldSlot.track = nextTrack
            updatedOldSlot.cueBaseTime = currentSegmentTime
            updatedOldSlot.cueSeekTime = 0
            let finalGain = computeRGGain(for: nextTrack)
            updatedOldSlot.rgLinearGain = finalGain
            updatedOldSlot.mixerNode.outputVolume = finalGain
            slots[oldIndex] = updatedOldSlot

            slots[nextIndex].playerNode.stop()
            slots[nextIndex].mixerNode.outputVolume = 0
            slots[nextIndex].isPreloaded = false
            preloadedSlot = nil
            preloadRequested = false
            lastPreloadTrackId = nil

            currentTime = 0
            isPlaying = true
            intendedPlaying = true
            isFinishingNormally = false
            completionHandler = nextCompletion
            nextCompletion = nil

            NotificationCenter.default.post(name: .trackChanged, object: nextTrack)
            return
        }

        // Seamless gapless switch using preloaded secondary player node
        newSlot.playerNode.volume = 1.0
        newSlot.mixerNode.outputVolume = newSlot.rgLinearGain
        newSlot.playerNode.play()

        // Stop the old node after 20 ms once the new node is actively rendering
        let savedOldTrackId = oldSlot.track?.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard oldIndex >= 0, oldIndex < self.slots.count else { return }
                if let savedOldTrackId, self.slots[oldIndex].track?.id != savedOldTrackId { return }
                self.slots[oldIndex].playerNode.stop()
                self.slots[oldIndex].mixerNode.outputVolume = 0
            }
        }

        activeSlot = nextIndex
        preloadedSlot = nil
        preloadRequested = false
        lastPreloadTrackId = nil
        currentTime = 0
        lastPlayTime = Date()
        isPlaying = true
        intendedPlaying = true
        isFinishingNormally = false
        completionHandler = nextCompletion
        nextCompletion = nil

        #if os(macOS)
        let targetID = activeEngineDeviceID != 0
            ? activeEngineDeviceID
            : AudioHardwareManager.shared.resolvedTargetDeviceID(preferredUID: settings.selectedAudioDeviceUID)
        let nextFileRate = newSlot.file?.fileFormat.sampleRate ?? newSlot.sampleRate
        AudioHardwareManager.shared.updateMonitoredDevice(
            targetID,
            trackSampleRate: nextFileRate,
            hogEnabled: settings.hogModeEnabled,
            directEnabled: settings.directModeEnabled,
            isPlaying: true
        )
        #endif

        if let newTrack = newSlot.track {
            NotificationCenter.default.post(name: .trackChanged, object: newTrack)
        }
    }

    // MARK: - Silence Detection

    private func analyzeSamples(_ samples: [Float]) {
        guard settings.silenceSkipEnabled || VisualizationEngine.shared.isRunning else { return }
        guard settings.silenceSkipEnabled, isPlaying, !isSeeking, !crossfadeStarted, !settings.gaplessEnabled else { return }

        let count = samples.count
        guard count > 0 else { return }

        var sum: Float = 0
        for s in samples {
            sum += s * s
        }
        let rms = sqrt(sum / Float(count))
        let db = 20 * log10(max(rms, 0.000001))
        let threshold = Float(settings.silenceSkipThreshold)

        // Already running on MainActor via handleAudioSamples
        if db < threshold {
            if !silenceDetected {
                silenceDetected = true
                silenceStartTime = Date()
            } else if let start = silenceStartTime {
                let duration = Date().timeIntervalSince(start)
                if duration >= silenceMinDuration { handleSilenceDetected() }
            }
        } else {
            if silenceDetected {
                silenceDetected = false
                silenceStartTime = nil
            }
        }
    }

    private func handleSilenceDetected() {
        guard silenceDetected else { return }
        silenceDetected = false
        silenceStartTime = nil
        guard !slots.isEmpty, activeSlot >= 0, activeSlot < slots.count else { return }
        let slot = slots[activeSlot]
        let maxTime: Double = {
            if let track = slot.track, track.cueStartTime != nil, track.duration > 0 {
                return track.duration
            }
            return Double(slot.fileLength) / slot.sampleRate
        }()
        let remaining = maxTime - currentTime
        guard remaining > 1.0 && remaining <= 10.0 else { return }
        slot.mixerNode.outputVolume = 0
        self.seek(to: maxTime - 0.01)
    }
}
