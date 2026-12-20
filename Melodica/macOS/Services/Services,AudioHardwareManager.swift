// Services,AudioHardwareManager.swift
// CoreAudio HAL controller for macOS output device selection, automatic sample rate switching, Hog Mode ownership, and hardware volume.

#if os(macOS)
import AppKit
import AudioToolbox
import Combine
import CoreAudio
import Foundation

/// Transport bus type of a macOS CoreAudio output device.
enum AudioDeviceTransport: String, Sendable {
    case usb
    case builtIn
    case bluetooth
    case airPlay
    case hdmi
    case displayPort
    case thunderbolt
    case pci
    case virtual
    case aggregate
    case unknown

    init(coreAudioTransport: UInt32) {
        switch coreAudioTransport {
        case kAudioDeviceTransportTypeUSB:
            self = .usb
        case kAudioDeviceTransportTypeBuiltIn:
            self = .builtIn
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            self = .bluetooth
        case kAudioDeviceTransportTypeAirPlay:
            self = .airPlay
        case kAudioDeviceTransportTypeHDMI:
            self = .hdmi
        case kAudioDeviceTransportTypeDisplayPort:
            self = .displayPort
        case kAudioDeviceTransportTypeThunderbolt, kAudioDeviceTransportTypeFireWire, kAudioDeviceTransportTypeAVB:
            self = .thunderbolt
        case kAudioDeviceTransportTypePCI:
            self = .pci
        case kAudioDeviceTransportTypeAggregate, kAudioDeviceTransportTypeAutoAggregate:
            self = .aggregate
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeRemoteScreen, kAudioDeviceTransportTypeRemoteStreaming:
            self = .virtual
        default:
            self = .unknown
        }
    }

    var iconName: String {
        switch self {
        case .usb: return "cable.connector"
        case .builtIn: return "hifispeaker"
        case .bluetooth: return "airpodspro"
        case .airPlay: return "airplayaudio"
        case .hdmi: return "tv"
        case .displayPort: return "display"
        case .thunderbolt: return "bolt.horizontal.circle"
        case .pci: return "cpu"
        case .virtual: return "waveform.badge.magnifyingglass"
        case .aggregate: return "square.stack.3d.up"
        case .unknown: return "speaker.wave.2"
        }
    }

    /// True when the transport runs over wireless compression or virtual mixing where exclusive Hog Mode is unsupported or counterproductive.
    var isWirelessOrVirtual: Bool {
        switch self {
        case .bluetooth, .airPlay, .virtual, .aggregate:
            return true
        default:
            return false
        }
    }

    var displayLabel: String {
        switch self {
        case .usb: return "USB"
        case .builtIn: return "Built-in"
        case .bluetooth: return "Bluetooth"
        case .airPlay: return "AirPlay"
        case .hdmi: return "HDMI"
        case .displayPort: return "DisplayPort"
        case .thunderbolt: return "Thunderbolt"
        case .pci: return "PCI"
        case .virtual: return "Virtual"
        case .aggregate: return "Aggregate"
        case .unknown: return "Audio"
        }
    }
}

/// Snapshot metadata and hardware capabilities for a CoreAudio output device.
struct AudioOutputDeviceInfo: Identifiable, Equatable, Sendable {
    let id: AudioDeviceID
    let uid: String
    let name: String
    let transport: AudioDeviceTransport
    let currentSampleRate: Double
    let supportedSampleRateRanges: [ClosedRange<Double>]
    let discreteSampleRates: [Double]
    let supportsHogMode: Bool
    let hogModeUnsupportedReason: String?
    let supportsHardwareVolume: Bool
    let isDefault: Bool
}

/// Current ownership state of `kAudioDevicePropertyHogMode`.
enum HogModeState: Equatable, Sendable {
    case inactive
    case armedWaitingForPlayback
    case active(deviceID: AudioDeviceID, deviceName: String)
    case unsupported(reason: String)
    case busyByAnotherApp(pid: pid_t)
    case failed(status: OSStatus)

    var isActive: Bool {
        if case .active = self { return true }
        return false
    }
}

/// Effective volume control strategy shown in the sound UI.
enum ActiveVolumeMode: Equatable, Sendable {
    case standard
    case directHardware(deviceName: String)
    case directSoftware
}

/// Result returned after preparing hardware device, sample rate, and Hog Mode before starting audio playback.
struct HardwarePrepareResult: Sendable {
    let deviceID: AudioDeviceID
    let appliedSampleRate: Double
    let trackSampleRate: Double
    let hogActive: Bool
}

/// Manages CoreAudio HAL output devices, sample rate switching, exclusive Hog Mode, and hardware volume synchronization.
@MainActor
final class AudioHardwareManager: ObservableObject {
    static let shared = AudioHardwareManager()

    @Published private(set) var outputDevices: [AudioOutputDeviceInfo] = []
    @Published private(set) var defaultOutputDeviceID: AudioDeviceID = 0
    @Published private(set) var activeDeviceID: AudioDeviceID = 0
    @Published private(set) var activeDeviceName: String = ""
    @Published private(set) var activeHardwareSampleRate: Double = 0
    @Published private(set) var activeTrackSampleRate: Double = 0
    @Published private(set) var hogModeState: HogModeState = .inactive
    @Published private(set) var activeVolumeMode: ActiveVolumeMode = .standard
    @Published private(set) var selectedDeviceOfflineUID: String? = nil
    @Published private(set) var lastHardwareNotice: String? = nil
    @Published private(set) var isActiveDeviceHeadphones: Bool = false

    // Callbacks consumed by AudioPlayerService
    var onExternalHardwareVolumeChanged: ((Float) -> Void)?
    var onActiveDeviceDisconnected: (() -> Void)?
    var onPreferredDeviceReconnected: (() -> Void)?

    /// Device ID that currently holds a non-nil hog ownership acquired by this process.
    private(set) var currentlyHoggedDeviceID: AudioDeviceID?
    /// System default output device ID captured before this process hogged it, used to avoid misinterpreting CoreAudio's default shift and to restore default on release.
    private(set) var preHogDefaultOutputDeviceID: AudioDeviceID?
    /// Timestamp of the last programmatic Hog Mode acquisition/release to ignore transient CoreAudio default-device bounce notifications.
    private(set) var lastHogActionTimestamp: Date = .distantPast
    /// Tracks initial nominal sample rates per device before Melodica modifies them so they can be restored cleanly.
    private var savedOriginalSampleRates: [AudioDeviceID: Double] = [:]
    /// Stores each device's pre-Direct Mode raw hardware volume so macOS system volume is restored when Direct Mode ends.
    private var savedHardwareVolumesBeforeDirect: [AudioDeviceID: Float] = [:]
    /// Stores safe maximum raw scalar volume ceilings for headphone devices in Direct Mode.
    private var adaptiveHeadphoneCeilings: [AudioDeviceID: Float] = [:]

    private var monitoredDeviceID: AudioDeviceID = 0
    private var monitoredVolumeSelector: AudioObjectPropertySelector?
    private var monitoredVolumeElements: [AudioObjectPropertyElement] = []
    private var monitoredMuteElements: [AudioObjectPropertyElement] = []

    private var delayedHogReleaseWorkItem: DispatchWorkItem?
    private var lastProgrammaticHardwareVolumeWriteTime: Date = .distantPast
    private var isPerformingInternalHogChange = false

    var isWithinHogTransitionWindow: Bool {
        isPerformingInternalHogChange || Date().timeIntervalSince(lastHogActionTimestamp) < 1.5
    }

    nonisolated(unsafe) private var devicesListListenerBlock: AudioObjectPropertyListenerBlock?
    nonisolated(unsafe) private var defaultDeviceListenerBlock: AudioObjectPropertyListenerBlock?
    nonisolated(unsafe) private var sampleRateListenerBlock: AudioObjectPropertyListenerBlock?
    nonisolated(unsafe) private var hogOwnerListenerBlock: AudioObjectPropertyListenerBlock?
    nonisolated(unsafe) private var deviceAliveListenerBlock: AudioObjectPropertyListenerBlock?
    nonisolated(unsafe) private var volumeListenerBlock: AudioObjectPropertyListenerBlock?

    private static let standardSampleRateGrid: [Double] = [
        44100, 48000, 88200, 96000, 176400, 192000, 352800, 384000, 705600, 768000
    ]

    private init() {
        refreshDevices()
        installSystemListeners()
    }

    deinit {
        if let block = devicesListListenerBlock {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDevices,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, DispatchQueue.main, block)
        }
        if let block = defaultDeviceListenerBlock {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, DispatchQueue.main, block)
        }
    }

    // MARK: - Formatting

    static func formatSampleRate(_ hz: Double) -> String {
        guard hz > 0, hz.isFinite else { return "—" }
        let khz = hz / 1000.0
        if abs(khz - khz.rounded()) < 0.05 {
            return String(format: "%.0f kHz", khz.rounded())
        }
        return String(format: "%.1f kHz", khz)
    }

    // MARK: - Device Enumeration & Resolution

    func refreshDevices() {
        let defID = readDefaultOutputDeviceID()
        if defaultOutputDeviceID != defID {
            defaultOutputDeviceID = defID
        }

        var devicesAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &devicesAddress,
            0,
            nil,
            &dataSize
        ) == noErr,
        dataSize >= UInt32(MemoryLayout<AudioDeviceID>.stride) else {
            outputDevices = []
            return
        }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.stride
        var allIDs = [AudioDeviceID](repeating: 0, count: count)
        var actualSize = dataSize
        let status = allIDs.withUnsafeMutableBytes { rawBuffer in
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &devicesAddress,
                0,
                nil,
                &actualSize,
                rawBuffer.baseAddress!
            )
        }
        guard status == noErr else {
            outputDevices = []
            return
        }

        var result: [AudioOutputDeviceInfo] = []
        result.reserveCapacity(allIDs.count)

        if let savedUID = SettingsManager.shared.selectedAudioDeviceUID,
           savedUID.contains("CADefaultDeviceAggregate") {
            SettingsManager.shared.setSelectedAudioDeviceUID(nil)
        }

        for deviceID in allIDs {
            guard deviceID != 0 else { continue }
            guard isDeviceAlive(deviceID), hasOutputStreams(deviceID), !isDeviceHidden(deviceID) else {
                continue
            }

            let uid = readDeviceUID(on: deviceID) ?? "dev-\(deviceID)"
            let name = readDeviceName(on: deviceID) ?? "Audio Device \(deviceID)"
            let rawTransport = readRawTransportType(on: deviceID)
            if rawTransport == kAudioDeviceTransportTypeAutoAggregate ||
               uid.contains("CADefaultDeviceAggregate") ||
               name.contains("CADefaultDeviceAggregate") {
                continue
            }
            let transport = AudioDeviceTransport(coreAudioTransport: rawTransport)
            let rate = readNominalSampleRate(on: deviceID)
            let ranges = readAvailableSampleRateRanges(on: deviceID)
            let discrete = extractDiscreteSampleRates(from: ranges)
            let (hogOK, hogReason) = evaluateHogSupport(on: deviceID, transport: transport)
            let hwVolume = supportsHardwareVolume(on: deviceID)

            result.append(AudioOutputDeviceInfo(
                id: deviceID,
                uid: uid,
                name: name,
                transport: transport,
                currentSampleRate: rate,
                supportedSampleRateRanges: ranges,
                discreteSampleRates: discrete,
                supportsHogMode: hogOK,
                hogModeUnsupportedReason: hogReason,
                supportsHardwareVolume: hwVolume,
                isDefault: deviceID == defID
            ))
        }

        // Put default device first, then alphabetical
        result.sort { lhs, rhs in
            if lhs.isDefault != rhs.isDefault { return lhs.isDefault }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }

        if outputDevices != result {
            outputDevices = result
        }
        refreshPublishedSnapshot()
    }

    func resolvedTargetDeviceID(preferredUID: String?, allowRefresh: Bool = true) -> AudioDeviceID {
        let defID = readDefaultOutputDeviceID()
        if defaultOutputDeviceID != defID {
            defaultOutputDeviceID = defID
        }

        if let uid = preferredUID, !uid.isEmpty {
            if let match = outputDevices.first(where: { $0.uid == uid }) {
                if selectedDeviceOfflineUID != nil { selectedDeviceOfflineUID = nil }
                return match.id
            }
            if allowRefresh {
                refreshDevices()
                if let match = outputDevices.first(where: { $0.uid == uid }) {
                    if selectedDeviceOfflineUID != nil { selectedDeviceOfflineUID = nil }
                    return match.id
                }
            }
            if selectedDeviceOfflineUID != uid { selectedDeviceOfflineUID = uid }
            if let preHogDef = preHogDefaultOutputDeviceID,
               let hogID = currentlyHoggedDeviceID,
               preHogDef == hogID,
               isDeviceAlive(hogID) {
                return hogID
            }
            return defID
        }

        if selectedDeviceOfflineUID != nil { selectedDeviceOfflineUID = nil }
        if let preHogDef = preHogDefaultOutputDeviceID,
           let hogID = currentlyHoggedDeviceID,
           preHogDef == hogID,
           isDeviceAlive(hogID) {
            return hogID
        }
        return defID
    }

    func deviceInfo(for deviceID: AudioDeviceID) -> AudioOutputDeviceInfo? {
        outputDevices.first { $0.id == deviceID }
    }

    func updateMonitoredDevice(
        _ deviceID: AudioDeviceID,
        trackSampleRate: Double? = nil,
        hogEnabled: Bool,
        directEnabled: Bool,
        isPlaying: Bool
    ) {
        if let trackSampleRate {
            activeTrackSampleRate = trackSampleRate
        }
        if deviceID != monitoredDeviceID {
            installDeviceListeners(for: deviceID)
        }
        activeDeviceID = deviceID
        activeDeviceName = deviceInfo(for: deviceID)?.name ?? readDeviceName(on: deviceID) ?? ""
        activeHardwareSampleRate = deviceID != 0 ? readNominalSampleRate(on: deviceID) : 0
        let isHP = deviceID != 0 && isHeadphoneDevice(deviceID)
        if isActiveDeviceHeadphones != isHP {
            isActiveDeviceHeadphones = isHP
        }

        if !directEnabled {
            activeVolumeMode = .standard
        } else if deviceID != 0 && supportsHardwareVolume(on: deviceID) {
            activeVolumeMode = .directHardware(deviceName: activeDeviceName)
        } else {
            activeVolumeMode = .directSoftware
        }

        if !hogEnabled {
            if currentlyHoggedDeviceID == nil {
                hogModeState = .inactive
            }
        } else if currentlyHoggedDeviceID == deviceID && readHogModeOwner(on: deviceID) == getpid() {
            hogModeState = .active(deviceID: deviceID, deviceName: activeDeviceName)
        } else if let info = deviceInfo(for: deviceID), !info.supportsHogMode {
            hogModeState = .unsupported(reason: info.hogModeUnsupportedReason ?? NSLocalizedString("audio_hog_status_unsupported_driver", comment: ""))
        } else if !isPlaying {
            hogModeState = .armedWaitingForPlayback
        }
    }

    func refreshPublishedSnapshot() {
        let targetID = resolvedTargetDeviceID(preferredUID: SettingsManager.shared.selectedAudioDeviceUID, allowRefresh: false)
        let resolvedActiveID: AudioDeviceID
        if let hogID = currentlyHoggedDeviceID,
           outputDevices.contains(where: { $0.id == hogID }),
           isDeviceAlive(hogID) {
            resolvedActiveID = hogID
        } else if activeDeviceID == 0 || !outputDevices.contains(where: { $0.id == activeDeviceID }) {
            resolvedActiveID = targetID
        } else {
            resolvedActiveID = activeDeviceID
        }
        if activeDeviceID != resolvedActiveID {
            activeDeviceID = resolvedActiveID
        }

        let isHP = activeDeviceID != 0 && isHeadphoneDevice(activeDeviceID)
        if isActiveDeviceHeadphones != isHP {
            isActiveDeviceHeadphones = isHP
        }

        let newName: String
        let newRate: Double
        if activeDeviceID != 0 {
            newName = deviceInfo(for: activeDeviceID)?.name ?? readDeviceName(on: activeDeviceID) ?? ""
            newRate = readNominalSampleRate(on: activeDeviceID)
        } else {
            newName = ""
            newRate = 0
        }
        if activeDeviceName != newName {
            activeDeviceName = newName
        }
        if activeHardwareSampleRate != newRate {
            activeHardwareSampleRate = newRate
        }

        let settings = SettingsManager.shared
        let newVolumeMode: ActiveVolumeMode
        if !settings.directModeEnabled {
            newVolumeMode = .standard
        } else if activeDeviceID != 0 && supportsHardwareVolume(on: activeDeviceID) {
            newVolumeMode = .directHardware(deviceName: newName)
        } else {
            newVolumeMode = .directSoftware
        }
        if activeVolumeMode != newVolumeMode {
            activeVolumeMode = newVolumeMode
        }

        let newHogState: HogModeState
        if !settings.hogModeEnabled {
            newHogState = currentlyHoggedDeviceID == nil ? .inactive : hogModeState
        } else if let hogID = currentlyHoggedDeviceID, hogID == activeDeviceID, readHogModeOwner(on: hogID) == getpid() {
            newHogState = .active(deviceID: hogID, deviceName: newName)
        } else if let info = deviceInfo(for: activeDeviceID), !info.supportsHogMode {
            newHogState = .unsupported(reason: info.hogModeUnsupportedReason ?? NSLocalizedString("audio_hog_status_unsupported_driver", comment: ""))
        } else if case .busyByAnotherApp = hogModeState {
            newHogState = hogModeState
        } else if case .failed = hogModeState {
            newHogState = hogModeState
        } else {
            newHogState = .armedWaitingForPlayback
        }
        if hogModeState != newHogState {
            hogModeState = newHogState
        }
    }

    // MARK: - Sample Rate Resolution & Switching

    func resolveBestSampleRate(for trackRate: Double, on deviceID: AudioDeviceID) -> Double {
        let currentRate = readNominalSampleRate(on: deviceID)
        guard trackRate > 0, trackRate.isFinite, deviceID != 0 else {
            return currentRate > 0 ? currentRate : 44100.0
        }

        let ranges = readAvailableSampleRateRanges(on: deviceID)
        guard !ranges.isEmpty else {
            return currentRate > 0 ? currentRate : trackRate
        }

        // Check continuous range direct hit
        if ranges.contains(where: { $0.upperBound > $0.lowerBound + 1.0 && $0.contains(trackRate) }) {
            return trackRate
        }

        let candidates = extractDiscreteSampleRates(from: ranges)
        guard !candidates.isEmpty else {
            return currentRate > 0 ? currentRate : trackRate
        }

        // 1. Exact match
        if let exact = candidates.first(where: { abs($0 - trackRate) <= 1.0 }) {
            return exact
        }

        // 2. Same clock family (44.1k vs 48k base)
        let is44kFamily = Self.belongsToBaseFamily(trackRate, base: 44100.0)
        let is48kFamily = Self.belongsToBaseFamily(trackRate, base: 48000.0)

        if is44kFamily || is48kFamily {
            let base = is44kFamily ? 44100.0 : 48000.0
            let sameFamily = candidates.filter { Self.belongsToBaseFamily($0, base: base) }
            if !sameFamily.isEmpty {
                if let smallestMultipleUp = sameFamily
                    .filter({ $0 >= trackRate - 1.0 && ($0 / trackRate).truncatingRemainder(dividingBy: 1.0) < 0.01 })
                    .min() {
                    return smallestMultipleUp
                }
                if let largestDivisorDown = sameFamily
                    .filter({ $0 < trackRate && (trackRate / $0).truncatingRemainder(dividingBy: 1.0) < 0.01 })
                    .max() {
                    return largestDivisorDown
                }
                if let nearestAbove = sameFamily.filter({ $0 >= trackRate }).min() {
                    return nearestAbove
                }
                if let highestSameFamily = sameFamily.max() {
                    return highestSameFamily
                }
            }
        }

        // 3. Nearest supported rate >= trackRate, else highest supported rate
        if let nearestAbove = candidates.filter({ $0 >= trackRate }).min() {
            return nearestAbove
        }
        return candidates.max() ?? (currentRate > 0 ? currentRate : trackRate)
    }

    private static func belongsToBaseFamily(_ rate: Double, base: Double) -> Bool {
        guard rate >= base - 1.0 else { return false }
        let ratio = rate / base
        let rounded = ratio.rounded()
        return abs(ratio - rounded) < 0.02 && rounded >= 1
    }

    @discardableResult
    func setNominalSampleRate(_ rate: Double, on deviceID: AudioDeviceID) async -> Double {
        guard deviceID != 0, rate > 0, rate.isFinite else { return 0 }

        let current = readNominalSampleRate(on: deviceID)
        if abs(current - rate) <= 1.0 {
            activeHardwareSampleRate = current
            return current
        }

        guard isNominalSampleRateSettable(on: deviceID) else {
            lastHardwareNotice = NSLocalizedString("audio_sample_rate_not_settable", comment: "")
            return current
        }

        if savedOriginalSampleRates[deviceID] == nil, current > 0 {
            savedOriginalSampleRates[deviceID] = current
        }

        var targetRate = Float64(rate)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectSetPropertyData(
            deviceID,
            &addr,
            0,
            nil,
            UInt32(MemoryLayout<Float64>.size),
            &targetRate
        )
        if status != noErr {
            lastHardwareNotice = String(format: NSLocalizedString("audio_sample_rate_failed", comment: ""), Int(status))
            return readNominalSampleRate(on: deviceID)
        }

        // Poll non-blockingly up to 600ms for the DAC clock relay to settle
        for _ in 0..<40 {
            if Task.isCancelled { break }
            let observed = readNominalSampleRate(on: deviceID)
            if abs(observed - rate) <= 1.0 {
                activeHardwareSampleRate = observed
                lastHardwareNotice = nil
                refreshDevices()
                return observed
            }
            try? await Task.sleep(nanoseconds: 15_000_000)
        }

        let finalRate = readNominalSampleRate(on: deviceID)
        activeHardwareSampleRate = finalRate
        refreshDevices()
        return finalRate
    }

    func restoreOriginalSampleRate(for deviceID: AudioDeviceID? = nil) {
        if let deviceID {
            guard let original = savedOriginalSampleRates.removeValue(forKey: deviceID) else { return }
            applyNominalSampleRateSync(original, on: deviceID)
            if deviceID == activeDeviceID {
                activeHardwareSampleRate = readNominalSampleRate(on: deviceID)
            }
            return
        }

        let copy = savedOriginalSampleRates
        savedOriginalSampleRates.removeAll()
        for (devID, original) in copy {
            applyNominalSampleRateSync(original, on: devID)
        }
        if activeDeviceID != 0 {
            activeHardwareSampleRate = readNominalSampleRate(on: activeDeviceID)
        }
    }

    private func applyNominalSampleRateSync(_ rate: Double, on deviceID: AudioDeviceID) {
        guard deviceID != 0, rate > 0, isDeviceAlive(deviceID), isNominalSampleRateSettable(on: deviceID) else { return }
        let current = readNominalSampleRate(on: deviceID)
        guard abs(current - rate) > 1.0 else { return }
        var target = Float64(rate)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        _ = AudioObjectSetPropertyData(deviceID, &addr, 0, nil, UInt32(MemoryLayout<Float64>.size), &target)
    }

    // MARK: - Hog Mode (Exclusive Access)

    func readHogModeOwner(on deviceID: AudioDeviceID) -> pid_t {
        guard deviceID != 0 else { return -1 }
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyHogMode,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &addr) else { return -1 }
        var owner: pid_t = -1
        var size = UInt32(MemoryLayout<pid_t>.size)
        let status = AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &owner)
        return status == noErr ? owner : -1
    }

    @discardableResult
    func acquireHogMode(on deviceID: AudioDeviceID) -> HogModeState {
        guard deviceID != 0 else {
            let state = HogModeState.inactive
            hogModeState = state
            return state
        }

        // If we are holding Hog Mode on another device, release it first
        if let prevID = currentlyHoggedDeviceID, prevID != deviceID {
            releaseHogMode(on: prevID)
        }

        let name = deviceInfo(for: deviceID)?.name ?? readDeviceName(on: deviceID) ?? "Audio Device"
        let transport = deviceInfo(for: deviceID)?.transport ?? readTransportType(on: deviceID)
        let (supported, unsupportedReason) = evaluateHogSupport(on: deviceID, transport: transport)
        guard supported else {
            let reason = unsupportedReason ?? NSLocalizedString("audio_hog_status_unsupported_driver", comment: "")
            let state = HogModeState.unsupported(reason: reason)
            hogModeState = state
            lastHardwareNotice = reason
            return state
        }

        // CRITICAL: kAudioDevicePropertyHogMode is a TOGGLE in CoreAudio!
        // Always inspect the current owner before invoking AudioObjectSetPropertyData.
        let currentOwner = readHogModeOwner(on: deviceID)
        let myPID = getpid()

        if currentOwner == myPID {
            currentlyHoggedDeviceID = deviceID
            let state = HogModeState.active(deviceID: deviceID, deviceName: name)
            if hogModeState != state { hogModeState = state }
            if lastHardwareNotice != nil { lastHardwareNotice = nil }
            return state
        }

        if currentOwner != -1 {
            let state = HogModeState.busyByAnotherApp(pid: currentOwner)
            if hogModeState != state { hogModeState = state }
            lastHardwareNotice = String(format: NSLocalizedString("audio_hog_status_busy", comment: ""), Int(currentOwner))
            return state
        }

        let currentDefault = readDefaultOutputDeviceID()
        if currentDefault == deviceID {
            preHogDefaultOutputDeviceID = deviceID
        } else if preHogDefaultOutputDeviceID != deviceID {
            preHogDefaultOutputDeviceID = nil
        }

        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyHogMode,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var pid: pid_t = myPID
        lastHogActionTimestamp = Date()
        isPerformingInternalHogChange = true
        let status = AudioObjectSetPropertyData(deviceID, &addr, 0, nil, UInt32(MemoryLayout<pid_t>.size), &pid)
        isPerformingInternalHogChange = false

        if status != noErr {
            if preHogDefaultOutputDeviceID == deviceID && currentlyHoggedDeviceID != deviceID {
                preHogDefaultOutputDeviceID = nil
            }
            let state = HogModeState.failed(status: status)
            hogModeState = state
            lastHardwareNotice = String(format: NSLocalizedString("audio_hog_status_failed", comment: ""), Int(status))
            return state
        }

        let verifiedOwner = readHogModeOwner(on: deviceID)
        if verifiedOwner == myPID {
            lastHogActionTimestamp = Date()
            currentlyHoggedDeviceID = deviceID
            let state = HogModeState.active(deviceID: deviceID, deviceName: name)
            hogModeState = state
            if lastHardwareNotice != nil { lastHardwareNotice = nil }
            return state
        } else if verifiedOwner != -1 {
            if preHogDefaultOutputDeviceID == deviceID && currentlyHoggedDeviceID != deviceID {
                preHogDefaultOutputDeviceID = nil
            }
            let state = HogModeState.busyByAnotherApp(pid: verifiedOwner)
            hogModeState = state
            return state
        } else {
            if preHogDefaultOutputDeviceID == deviceID && currentlyHoggedDeviceID != deviceID {
                preHogDefaultOutputDeviceID = nil
            }
            let state = HogModeState.failed(status: kAudioHardwareUnspecifiedError)
            hogModeState = state
            return state
        }
    }

    func releaseHogMode(on deviceID: AudioDeviceID? = nil) {
        let targetID = deviceID ?? currentlyHoggedDeviceID
        guard let devID = targetID, devID != 0 else {
            currentlyHoggedDeviceID = nil
            preHogDefaultOutputDeviceID = nil
            let nextState: HogModeState = SettingsManager.shared.hogModeEnabled ? .armedWaitingForPlayback : .inactive
            if hogModeState != nextState {
                hogModeState = nextState
            }
            return
        }

        let currentOwner = readHogModeOwner(on: devID)
        if currentOwner == getpid() {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyHogMode,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var pid: pid_t = -1
            lastHogActionTimestamp = Date()
            isPerformingInternalHogChange = true
            _ = AudioObjectSetPropertyData(devID, &addr, 0, nil, UInt32(MemoryLayout<pid_t>.size), &pid)
            isPerformingInternalHogChange = false
        }

        if currentlyHoggedDeviceID == devID {
            currentlyHoggedDeviceID = nil
        }

        if let preHogDef = preHogDefaultOutputDeviceID, preHogDef == devID {
            preHogDefaultOutputDeviceID = nil
            if isDeviceAlive(preHogDef), readDefaultOutputDeviceID() != preHogDef {
                lastHogActionTimestamp = Date()
                setDefaultOutputDevice(preHogDef)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self,
                              self.currentlyHoggedDeviceID == nil,
                              self.isDeviceAlive(preHogDef),
                              self.readDefaultOutputDeviceID() != preHogDef else {
                            return
                        }
                        self.lastHogActionTimestamp = Date()
                        self.setDefaultOutputDevice(preHogDef)
                        self.refreshDevices()
                    }
                }
            }
        }

        refreshPublishedSnapshot()
    }

    func scheduleDelayedHogRelease(delay: TimeInterval = 1.5, beforeRelease: @escaping @MainActor () -> Bool) {
        cancelDelayedHogRelease()
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.delayedHogReleaseWorkItem = nil
                guard beforeRelease() else { return }
                self.releaseHogMode()
                self.restoreOriginalSampleRate()
            }
        }
        delayedHogReleaseWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    func cancelDelayedHogRelease() {
        delayedHogReleaseWorkItem?.cancel()
        delayedHogReleaseWorkItem = nil
    }

    /// Synchronously prepares device sample rate and Hog Mode before starting or restarting `AVAudioEngine`.
    func prepareDeviceForTrack(
        deviceID: AudioDeviceID,
        trackSampleRate: Double,
        wantsAutoSampleRate: Bool,
        wantsHogMode: Bool
    ) async -> HardwarePrepareResult {
        cancelDelayedHogRelease()

        let safeTrackRate = (trackSampleRate > 0 && trackSampleRate.isFinite) ? trackSampleRate : 44100.0
        activeTrackSampleRate = safeTrackRate

        // Always update listeners to target device
        if deviceID != monitoredDeviceID {
            installDeviceListeners(for: deviceID)
        }
        activeDeviceID = deviceID
        activeDeviceName = deviceInfo(for: deviceID)?.name ?? readDeviceName(on: deviceID) ?? ""

        // Step 1: Acquire Hog Mode before sample rate change when requested so CoreAudio allows rate lock without external interference
        let ownerBefore = readHogModeOwner(on: deviceID)
        let hoggedBefore = currentlyHoggedDeviceID
        var hogActive = false
        if wantsHogMode {
            let state = acquireHogMode(on: deviceID)
            hogActive = state.isActive
        } else {
            releaseHogMode()
        }
        let ownerAfter = readHogModeOwner(on: deviceID)
        let hogChanged = (ownerBefore != ownerAfter) || (hoggedBefore != currentlyHoggedDeviceID)
        if hogChanged {
            try? await Task.sleep(nanoseconds: 180_000_000)
        }

        // Step 2: Switch sample rate if requested
        let appliedRate: Double
        if wantsAutoSampleRate {
            let targetRate = resolveBestSampleRate(for: safeTrackRate, on: deviceID)
            appliedRate = await setNominalSampleRate(targetRate, on: deviceID)
        } else {
            appliedRate = readNominalSampleRate(on: deviceID)
            activeHardwareSampleRate = appliedRate
        }

        refreshPublishedSnapshot()

        return HardwarePrepareResult(
            deviceID: deviceID,
            appliedSampleRate: appliedRate,
            trackSampleRate: safeTrackRate,
            hogActive: hogActive
        )
    }

    func releaseAllSynchronously() {
        cancelDelayedHogRelease()
        endDirectHardwareVolumeSession()
        releaseHogMode()
        restoreOriginalSampleRate()
    }

    func syncSystemDefaultToDeviceIfNeeded(_ deviceID: AudioDeviceID) {
        guard deviceID != 0,
              currentlyHoggedDeviceID == nil,
              isDeviceAlive(deviceID),
              readDefaultOutputDeviceID() != deviceID else {
            return
        }
        setDefaultOutputDevice(deviceID)
    }

    func isHeadphoneDevice(_ deviceID: AudioDeviceID) -> Bool {
        guard deviceID != 0 else { return false }

        var dsAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDataSource,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSource: UInt32 = 0
        var dsSize = UInt32(MemoryLayout<UInt32>.size)
        if AudioObjectHasProperty(deviceID, &dsAddress),
           AudioObjectGetPropertyData(deviceID, &dsAddress, 0, nil, &dsSize, &dataSource) == noErr {
            let code = String(bytes: [
                UInt8((dataSource >> 24) & 0xff),
                UInt8((dataSource >> 16) & 0xff),
                UInt8((dataSource >> 8) & 0xff),
                UInt8(dataSource & 0xff)
            ], encoding: .ascii)
            if code == "hdpn" || code == "head" {
                return true
            }
            if code == "ispk" || code == "spkr" {
                return false
            }
        }

        let transport = deviceInfo(for: deviceID)?.transport ?? readTransportType(on: deviceID)
        if transport == .hdmi || transport == .displayPort || transport == .airPlay {
            return false
        }

        let uid = (deviceInfo(for: deviceID)?.uid ?? readDeviceUID(on: deviceID) ?? "").lowercased()
        let name = (deviceInfo(for: deviceID)?.name ?? readDeviceName(on: deviceID) ?? "").lowercased()
        let combined = uid + " " + name

        let headphoneKeywords = [
            "builtinheadphone", "headphone", "headset", "earphone", "earpod", "airpod",
            "buds", "freeclip", "freebuds", "quietcomfort", "iem", "in-ear", "over-ear",
            "наушник", "навушн", "kopfhörer", "écouteur", "auricular", "cuffie"
        ]
        return headphoneKeywords.contains { combined.contains($0) }
    }

    func beginDirectHardwareVolumeSession(on deviceID: AudioDeviceID) {
        guard deviceID != 0 else { return }

        for otherID in Array(savedHardwareVolumesBeforeDirect.keys) where otherID != deviceID {
            endDirectHardwareVolumeSession(on: otherID)
        }

        guard savedHardwareVolumesBeforeDirect[deviceID] == nil else { return }

        let currentRaw = readRawHardwareVolume(on: deviceID) ?? 0.30
        savedHardwareVolumesBeforeDirect[deviceID] = currentRaw > 0.02 ? currentRaw : 0.25

        let isHP = isHeadphoneDevice(deviceID)
        if isActiveDeviceHeadphones != isHP {
            isActiveDeviceHeadphones = isHP
        }

        if isHP {
            let dbCeiling = min(max(convertDecibelsToScalar(-20.0, on: deviceID) ?? 0.36, 0.25), 0.42)
            let calibratedCeiling: Float
            if currentRaw >= 0.05 && currentRaw <= 0.42 {
                calibratedCeiling = min(max(currentRaw * 1.15, 0.24), 0.42)
            } else {
                calibratedCeiling = dbCeiling
            }
            adaptiveHeadphoneCeilings[deviceID] = calibratedCeiling

            if currentRaw > calibratedCeiling {
                writeRawHardwareVolume(calibratedCeiling * 0.65, on: deviceID)
            }
        }
    }

    func endDirectHardwareVolumeSession(on deviceID: AudioDeviceID? = nil) {
        if let devID = deviceID {
            if let saved = savedHardwareVolumesBeforeDirect.removeValue(forKey: devID) {
                writeRawHardwareVolume(saved, on: devID)
            }
        } else {
            for (devID, saved) in savedHardwareVolumesBeforeDirect {
                writeRawHardwareVolume(saved, on: devID)
            }
            savedHardwareVolumesBeforeDirect.removeAll()
        }
    }

    // MARK: - Hardware Volume Control

    private struct VolumeTarget {
        let selector: AudioObjectPropertySelector
        let elements: [AudioObjectPropertyElement]
    }

    private func resolveVolumeTarget(on deviceID: AudioDeviceID) -> VolumeTarget? {
        guard deviceID != 0 else { return nil }

        // Prefer VirtualMainVolume (AudioToolbox selector used via modern AudioObject* APIs)
        var mainAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &mainAddr) {
            var settable: DarwinBoolean = false
            if AudioObjectIsPropertySettable(deviceID, &mainAddr, &settable) == noErr, settable.boolValue {
                return VolumeTarget(
                    selector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                    elements: [kAudioObjectPropertyElementMain]
                )
            }
        }

        // Fallback to kAudioDevicePropertyVolumeScalar (main or stereo L/R elements 1 & 2)
        var scalarMain = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &scalarMain) {
            var settable: DarwinBoolean = false
            if AudioObjectIsPropertySettable(deviceID, &scalarMain, &settable) == noErr, settable.boolValue {
                return VolumeTarget(
                    selector: kAudioDevicePropertyVolumeScalar,
                    elements: [kAudioObjectPropertyElementMain]
                )
            }
        }

        var writableChannels: [AudioObjectPropertyElement] = []
        for ch: AudioObjectPropertyElement in [1, 2] {
            var chAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: ch
            )
            if AudioObjectHasProperty(deviceID, &chAddr) {
                var settable: DarwinBoolean = false
                if AudioObjectIsPropertySettable(deviceID, &chAddr, &settable) == noErr, settable.boolValue {
                    writableChannels.append(ch)
                }
            }
        }

        guard !writableChannels.isEmpty else { return nil }
        return VolumeTarget(selector: kAudioDevicePropertyVolumeScalar, elements: writableChannels)
    }

    func supportsHardwareVolume(on deviceID: AudioDeviceID) -> Bool {
        resolveVolumeTarget(on: deviceID) != nil
    }

    func readRawHardwareVolume(on deviceID: AudioDeviceID) -> Float? {
        guard let target = resolveVolumeTarget(on: deviceID) else { return nil }
        if isDeviceMuted(on: deviceID) {
            return 0.0
        }
        var sum: Float = 0
        var count = 0
        for elem in target.elements {
            var addr = AudioObjectPropertyAddress(
                mSelector: target.selector,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: elem
            )
            var val: Float32 = 0
            var size = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &val) == noErr {
                sum += min(max(val, 0), 1)
                count += 1
            }
        }
        guard count > 0 else { return nil }
        return sum / Float(count)
    }

    @discardableResult
    func writeRawHardwareVolume(_ rawVolume: Float, on deviceID: AudioDeviceID) -> Bool {
        guard let target = resolveVolumeTarget(on: deviceID) else { return false }
        let clamped = min(max(rawVolume, 0), 1)
        let shouldMute = clamped <= 0.001

        if !shouldMute && clamped < 0.999 && !isDeviceMuted(on: deviceID),
           let current = readRawHardwareVolume(on: deviceID),
           abs(current - clamped) < 0.001 {
            return true
        }

        lastProgrammaticHardwareVolumeWriteTime = Date()
        var wroteAny = false

        if !shouldMute {
            setDeviceMute(false, on: deviceID)
        }

        for elem in target.elements {
            var addr = AudioObjectPropertyAddress(
                mSelector: target.selector,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: elem
            )
            var val: Float32 = clamped
            let status = AudioObjectSetPropertyData(
                deviceID,
                &addr,
                0,
                nil,
                UInt32(MemoryLayout<Float32>.size),
                &val
            )
            if status == noErr {
                wroteAny = true
            }
        }

        // Fall back to direct scalar channels only when VirtualMainVolume could not be written
        if target.selector == kAudioHardwareServiceDeviceProperty_VirtualMainVolume && !wroteAny {
            for elem: AudioObjectPropertyElement in [kAudioObjectPropertyElementMain, 1, 2] {
                var scalarAddr = AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyVolumeScalar,
                    mScope: kAudioDevicePropertyScopeOutput,
                    mElement: elem
                )
                var settable: DarwinBoolean = false
                guard AudioObjectHasProperty(deviceID, &scalarAddr),
                      AudioObjectIsPropertySettable(deviceID, &scalarAddr, &settable) == noErr,
                      settable.boolValue else {
                    continue
                }
                var scalarVal: Float32 = clamped
                if AudioObjectSetPropertyData(
                    deviceID,
                    &scalarAddr,
                    0,
                    nil,
                    UInt32(MemoryLayout<Float32>.size),
                    &scalarVal
                ) == noErr {
                    wroteAny = true
                }
            }
        }

        if shouldMute {
            setDeviceMute(true, on: deviceID)
        }

        return wroteAny
    }

    func readHardwareVolume(on deviceID: AudioDeviceID) -> Float? {
        guard let raw = readRawHardwareVolume(on: deviceID) else { return nil }
        return mapHardwareToUserVolume(raw, on: deviceID)
    }

    @discardableResult
    func writeHardwareVolume(_ volume: Float, on deviceID: AudioDeviceID) -> Bool {
        let targetRaw = mapUserVolumeToHardware(volume, on: deviceID)
        return writeRawHardwareVolume(targetRaw, on: deviceID)
    }

    private func convertDecibelsToScalar(_ db: Float32, on deviceID: AudioDeviceID) -> Float? {
        guard deviceID != 0 else { return nil }
        for elem: AudioObjectPropertyElement in [kAudioObjectPropertyElementMain, 1] {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeDecibelsToScalar,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: elem
            )
            guard AudioObjectHasProperty(deviceID, &addr) else { continue }
            var value = db
            var size = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &value) == noErr,
               value.isFinite {
                return min(max(value, 0), 1)
            }
        }
        return nil
    }

    private func readMaxVolumeDecibels(on deviceID: AudioDeviceID) -> Float64? {
        guard deviceID != 0 else { return nil }
        for elem: AudioObjectPropertyElement in [kAudioObjectPropertyElementMain, 1] {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeRangeDecibels,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: elem
            )
            guard AudioObjectHasProperty(deviceID, &addr) else { continue }
            var range = AudioValueRange(mMinimum: 0, mMaximum: 0)
            var size = UInt32(MemoryLayout<AudioValueRange>.size)
            if AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &range) == noErr,
               range.mMaximum.isFinite {
                return range.mMaximum
            }
        }
        return nil
    }

    private func headphoneHardwareCeiling(for deviceID: AudioDeviceID) -> Float {
        if let cached = adaptiveHeadphoneCeilings[deviceID] {
            return cached
        }
        let dbScalar = convertDecibelsToScalar(-20.0, on: deviceID) ?? 0.36
        return min(max(dbScalar, 0.25), 0.42)
    }

    private func mapUserVolumeToHardware(_ userVolume: Float, on deviceID: AudioDeviceID) -> Float {
        let clamped = min(max(userVolume, 0), 1)
        guard clamped > 0.001 else { return 0.0 }
        if isHeadphoneDevice(deviceID) {
            let ceiling = headphoneHardwareCeiling(for: deviceID)
            return pow(clamped, 1.35) * ceiling
        }
        if let maxDB = readMaxVolumeDecibels(on: deviceID),
           maxDB > 0.5,
           let zeroDBScalar = convertDecibelsToScalar(0.0, on: deviceID) {
            return clamped * min(max(zeroDBScalar, 0.5), 1.0)
        }
        return clamped
    }

    private func mapHardwareToUserVolume(_ rawHardware: Float, on deviceID: AudioDeviceID) -> Float {
        let clamped = min(max(rawHardware, 0), 1)
        guard clamped > 0.001 else { return 0.0 }
        if isHeadphoneDevice(deviceID) {
            let ceiling = max(headphoneHardwareCeiling(for: deviceID), 0.05)
            let normalized = min(max(clamped / ceiling, 0), 1)
            return pow(normalized, 1.0 / 1.35)
        }
        if let maxDB = readMaxVolumeDecibels(on: deviceID),
           maxDB > 0.5,
           let zeroDBScalar = convertDecibelsToScalar(0.0, on: deviceID) {
            let cap = min(max(zeroDBScalar, 0.5), 1.0)
            return min(max(clamped / cap, 0), 1)
        }
        return clamped
    }

    private func isDeviceMuted(on deviceID: AudioDeviceID) -> Bool {
        guard deviceID != 0 else { return false }
        var mainAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &mainAddr) {
            var muted: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(deviceID, &mainAddr, 0, nil, &size, &muted) == noErr {
                return muted != 0
            }
        }

        var readableCount = 0
        var mutedCount = 0
        for ch: AudioObjectPropertyElement in [1, 2] {
            var chAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: ch
            )
            guard AudioObjectHasProperty(deviceID, &chAddr) else { continue }
            var muted: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(deviceID, &chAddr, 0, nil, &size, &muted) == noErr {
                readableCount += 1
                if muted != 0 {
                    mutedCount += 1
                }
            }
        }
        return readableCount > 0 && mutedCount == readableCount
    }

    private func setDeviceMute(_ muted: Bool, on deviceID: AudioDeviceID) {
        guard deviceID != 0 else { return }
        for elem: AudioObjectPropertyElement in [kAudioObjectPropertyElementMain, 1, 2] {
            var muteAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: elem
            )
            var settable: DarwinBoolean = false
            guard AudioObjectHasProperty(deviceID, &muteAddr),
                  AudioObjectIsPropertySettable(deviceID, &muteAddr, &settable) == noErr,
                  settable.boolValue else {
                continue
            }
            var current: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(deviceID, &muteAddr, 0, nil, &size, &current) == noErr,
               (current != 0) == muted {
                continue
            }
            var val: UInt32 = muted ? 1 : 0
            _ = AudioObjectSetPropertyData(deviceID, &muteAddr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &val)
        }
    }

    // MARK: - CoreAudio Property Queries

    func readDefaultOutputDeviceID() -> AudioDeviceID {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &deviceID)
        return status == noErr ? deviceID : 0
    }

    private func setDefaultOutputDevice(_ deviceID: AudioDeviceID) {
        guard deviceID != 0 else { return }
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var settable: DarwinBoolean = false
        guard AudioObjectHasProperty(AudioObjectID(kAudioObjectSystemObject), &addr),
              AudioObjectIsPropertySettable(AudioObjectID(kAudioObjectSystemObject), &addr, &settable) == noErr,
              settable.boolValue else {
            return
        }
        var devID = deviceID
        _ = AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &addr,
            0,
            nil,
            UInt32(MemoryLayout<AudioDeviceID>.size),
            &devID
        )
    }

    func isDeviceAlive(_ deviceID: AudioDeviceID) -> Bool {
        guard deviceID != 0 else { return false }
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &addr) else { return false }
        var alive: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &alive)
        return status == noErr && alive == 1
    }

    func readNominalSampleRate(on deviceID: AudioDeviceID) -> Double {
        guard deviceID != 0 else { return 0 }
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var rate: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        let status = AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &rate)
        return status == noErr ? rate : 0
    }

    private func isNominalSampleRateSettable(on deviceID: AudioDeviceID) -> Bool {
        guard deviceID != 0 else { return false }
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &addr) else { return false }
        var settable: DarwinBoolean = false
        let status = AudioObjectIsPropertySettable(deviceID, &addr, &settable)
        return status == noErr && settable.boolValue
    }

    private func hasOutputStreams(_ deviceID: AudioDeviceID) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &addr, 0, nil, &size) == noErr else { return false }
        return size > 0
    }

    private func isDeviceHidden(_ deviceID: AudioDeviceID) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyIsHidden,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &addr) else { return false }
        var hidden: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &hidden) == noErr else { return false }
        return hidden != 0
    }

    private func readDeviceUID(on deviceID: AudioDeviceID) -> String? {
        readCFStringProperty(
            objectID: deviceID,
            address: AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceUID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
        )
    }

    private func readDeviceName(on deviceID: AudioDeviceID) -> String? {
        readCFStringProperty(
            objectID: deviceID,
            address: AudioObjectPropertyAddress(
                mSelector: kAudioObjectPropertyName,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
        )
    }

    private func readCFStringProperty(objectID: AudioObjectID, address: AudioObjectPropertyAddress) -> String? {
        var addr = address
        guard AudioObjectHasProperty(objectID, &addr) else { return nil }
        var cfValue: Unmanaged<CFString>? = nil
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &cfValue) { ptr in
            AudioObjectGetPropertyData(objectID, &addr, 0, nil, &size, ptr)
        }
        guard status == noErr, let cfStr = cfValue else { return nil }
        return cfStr.takeRetainedValue() as String
    }

    private func readRawTransportType(on deviceID: AudioDeviceID) -> UInt32 {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var raw: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &raw) == noErr else {
            return 0
        }
        return raw
    }

    private func readTransportType(on deviceID: AudioDeviceID) -> AudioDeviceTransport {
        let raw = readRawTransportType(on: deviceID)
        return raw == 0 ? .unknown : AudioDeviceTransport(coreAudioTransport: raw)
    }

    private func readAvailableSampleRateRanges(on deviceID: AudioDeviceID) -> [ClosedRange<Double>] {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyAvailableNominalSampleRates,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &addr) else { return [] }
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &addr, 0, nil, &size) == noErr,
              size >= UInt32(MemoryLayout<AudioValueRange>.stride) else { return [] }

        let count = Int(size) / MemoryLayout<AudioValueRange>.stride
        var ranges = [AudioValueRange](repeating: AudioValueRange(mMinimum: 0, mMaximum: 0), count: count)
        var actualSize = size
        let status = ranges.withUnsafeMutableBytes { rawBuffer in
            AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &actualSize, rawBuffer.baseAddress!)
        }
        guard status == noErr else { return [] }

        return ranges.compactMap { r in
            guard r.mMinimum > 0, r.mMaximum >= r.mMinimum else { return nil }
            return r.mMinimum...r.mMaximum
        }
    }

    private func extractDiscreteSampleRates(from ranges: [ClosedRange<Double>]) -> [Double] {
        var rates = Set<Double>()
        for range in ranges {
            if abs(range.upperBound - range.lowerBound) <= 1.0 {
                rates.insert(range.lowerBound.rounded())
            } else {
                for standard in Self.standardSampleRateGrid where range.contains(standard) {
                    rates.insert(standard)
                }
            }
        }
        return rates.sorted()
    }

    private func evaluateHogSupport(on deviceID: AudioDeviceID, transport: AudioDeviceTransport) -> (Bool, String?) {
        if transport.isWirelessOrVirtual {
            return (false, NSLocalizedString("audio_hog_status_unsupported_wireless", comment: ""))
        }
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyHogMode,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &addr) else {
            return (false, NSLocalizedString("audio_hog_status_unsupported_driver", comment: ""))
        }
        var settable: DarwinBoolean = false
        let status = AudioObjectIsPropertySettable(deviceID, &addr, &settable)
        guard status == noErr, settable.boolValue else {
            return (false, NSLocalizedString("audio_hog_status_unsupported_driver", comment: ""))
        }
        return (true, nil)
    }

    // MARK: - CoreAudio Listeners

    private func installSystemListeners() {
        var devicesAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let devBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.handleSystemDeviceListChanged()
                }
            }
        }
        devicesListListenerBlock = devBlock
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &devicesAddr, DispatchQueue.main, devBlock)

        var defAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let defBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.handleDefaultOutputDeviceChanged()
                }
            }
        }
        defaultDeviceListenerBlock = defBlock
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &defAddr, DispatchQueue.main, defBlock)
    }

    private func handleSystemDeviceListChanged() {
        let wasOfflineUID = selectedDeviceOfflineUID
        refreshDevices()

        if let prevOffline = wasOfflineUID,
           outputDevices.contains(where: { $0.uid == prevOffline }) {
            selectedDeviceOfflineUID = nil
            onPreferredDeviceReconnected?()
        }

        if activeDeviceID != 0 && !outputDevices.contains(where: { $0.id == activeDeviceID }) {
            if currentlyHoggedDeviceID == activeDeviceID {
                currentlyHoggedDeviceID = nil
            }
            savedOriginalSampleRates.removeValue(forKey: activeDeviceID)
            refreshPublishedSnapshot()
            onActiveDeviceDisconnected?()
        }
    }

    private func handleDefaultOutputDeviceChanged() {
        refreshDevices()
    }

    private func installDeviceListeners(for deviceID: AudioDeviceID) {
        removeDeviceListeners()
        guard deviceID != 0 else { return }

        monitoredDeviceID = deviceID

        // 1. Sample rate listener
        var srAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let srBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.monitoredDeviceID == deviceID else { return }
                    self.activeHardwareSampleRate = self.readNominalSampleRate(on: deviceID)
                    self.refreshDevices()
                }
            }
        }
        sampleRateListenerBlock = srBlock
        AudioObjectAddPropertyListenerBlock(deviceID, &srAddr, DispatchQueue.main, srBlock)

        // 2. Hog mode listener
        var hogAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyHogMode,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &hogAddr) {
            let hBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.monitoredDeviceID == deviceID, !self.isPerformingInternalHogChange else { return }
                        let owner = self.readHogModeOwner(on: deviceID)
                        if owner != getpid() && self.currentlyHoggedDeviceID == deviceID {
                            self.currentlyHoggedDeviceID = nil
                        }
                        if owner != -1 && owner != getpid() {
                            self.hogModeState = .busyByAnotherApp(pid: owner)
                        } else {
                            self.refreshPublishedSnapshot()
                        }
                    }
                }
            }
            hogOwnerListenerBlock = hBlock
            AudioObjectAddPropertyListenerBlock(deviceID, &hogAddr, DispatchQueue.main, hBlock)
        }

        // 3. Device alive listener
        var aliveAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let aliveBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.monitoredDeviceID == deviceID else { return }
                    if !self.isDeviceAlive(deviceID) {
                        if self.currentlyHoggedDeviceID == deviceID {
                            self.currentlyHoggedDeviceID = nil
                        }
                        self.savedOriginalSampleRates.removeValue(forKey: deviceID)
                        self.refreshDevices()
                        self.onActiveDeviceDisconnected?()
                    }
                }
            }
        }
        deviceAliveListenerBlock = aliveBlock
        AudioObjectAddPropertyListenerBlock(deviceID, &aliveAddr, DispatchQueue.main, aliveBlock)

        // 4. Hardware volume & mute listeners
        if let volTarget = resolveVolumeTarget(on: deviceID) {
            monitoredVolumeSelector = volTarget.selector
            monitoredVolumeElements = volTarget.elements
            let volBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.monitoredDeviceID == deviceID else { return }
                        guard Date().timeIntervalSince(self.lastProgrammaticHardwareVolumeWriteTime) >= 0.2 else { return }
                        if let hwVol = self.readHardwareVolume(on: deviceID) {
                            self.onExternalHardwareVolumeChanged?(hwVol)
                        }
                    }
                }
            }
            volumeListenerBlock = volBlock
            for elem in volTarget.elements {
                var vAddr = AudioObjectPropertyAddress(
                    mSelector: volTarget.selector,
                    mScope: kAudioDevicePropertyScopeOutput,
                    mElement: elem
                )
                AudioObjectAddPropertyListenerBlock(deviceID, &vAddr, DispatchQueue.main, volBlock)
            }

            var muteElems: [AudioObjectPropertyElement] = []
            for elem: AudioObjectPropertyElement in [kAudioObjectPropertyElementMain, 1, 2] {
                var mAddr = AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyMute,
                    mScope: kAudioDevicePropertyScopeOutput,
                    mElement: elem
                )
                if AudioObjectHasProperty(deviceID, &mAddr) {
                    AudioObjectAddPropertyListenerBlock(deviceID, &mAddr, DispatchQueue.main, volBlock)
                    muteElems.append(elem)
                }
            }
            monitoredMuteElements = muteElems
        }
    }

    private func removeDeviceListeners() {
        let oldID = monitoredDeviceID
        guard oldID != 0 else { return }

        if let block = sampleRateListenerBlock {
            var srAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyNominalSampleRate,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(oldID, &srAddr, DispatchQueue.main, block)
            sampleRateListenerBlock = nil
        }

        if let block = hogOwnerListenerBlock {
            var hogAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyHogMode,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(oldID, &hogAddr, DispatchQueue.main, block)
            hogOwnerListenerBlock = nil
        }

        if let block = deviceAliveListenerBlock {
            var aliveAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceIsAlive,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(oldID, &aliveAddr, DispatchQueue.main, block)
            deviceAliveListenerBlock = nil
        }

        if let block = volumeListenerBlock {
            if let sel = monitoredVolumeSelector {
                for elem in monitoredVolumeElements {
                    var vAddr = AudioObjectPropertyAddress(
                        mSelector: sel,
                        mScope: kAudioDevicePropertyScopeOutput,
                        mElement: elem
                    )
                    AudioObjectRemovePropertyListenerBlock(oldID, &vAddr, DispatchQueue.main, block)
                }
            }
            for elem in monitoredMuteElements {
                var mAddr = AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyMute,
                    mScope: kAudioDevicePropertyScopeOutput,
                    mElement: elem
                )
                AudioObjectRemovePropertyListenerBlock(oldID, &mAddr, DispatchQueue.main, block)
            }
            volumeListenerBlock = nil
            monitoredVolumeSelector = nil
            monitoredVolumeElements = []
            monitoredMuteElements = []
        }

        monitoredDeviceID = 0
    }

    // MARK: - Developer Diagnostics Probe

    func runDiagnosticProbe(isAudioCurrentlyPlaying: Bool) -> (
        status: DiagnosticTestStatus,
        summary: String,
        logs: [String]
    ) {
        refreshDevices()
        var logs: [String] = []

        let sandboxed = Bundle.main.infoDictionary != nil
            ? (ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil)
            : false
        logs.append("App Sandbox runtime active: \(sandboxed ? "YES" : "NO") (PID: \(getpid()))")
        logs.append("Detected CoreAudio output devices: \(outputDevices.count)")

        for dev in outputDevices {
            let ratesText = dev.discreteSampleRates.isEmpty
                ? "Continuous/Unknown"
                : dev.discreteSampleRates.map { Self.formatSampleRate($0) }.joined(separator: ", ")
            logs.append(
                "• [\(dev.transport.displayLabel)] \(dev.name) (ID: \(dev.id), UID: \(dev.uid), default: \(dev.isDefault)) — Rate: \(Self.formatSampleRate(dev.currentSampleRate)), Supported: [\(ratesText)], Hog supported: \(dev.supportsHogMode)\(dev.hogModeUnsupportedReason.map { " (\($0))" } ?? ""), HW Volume: \(dev.supportsHardwareVolume)"
            )
        }

        let targetID = activeDeviceID != 0 ? activeDeviceID : defaultOutputDeviceID
        guard targetID != 0 else {
            return (.failed, "No CoreAudio output device available", logs)
        }

        guard let info = deviceInfo(for: targetID) else {
            return (.warning, "Active device metadata unavailable", logs)
        }

        logs.append("Target probe device: \(info.name) (ID: \(targetID))")
        logs.append("Nominal sample rate settable: \(isNominalSampleRateSettable(on: targetID))")

        if !info.supportsHogMode {
            logs.append("Hog Mode not supported on target device: \(info.hogModeUnsupportedReason ?? "Driver/transport restriction")")
            return (.warning, "HAL enumerated \(outputDevices.count) devices; Hog Mode unsupported on '\(info.name)'", logs)
        }

        if isAudioCurrentlyPlaying {
            let owner = readHogModeOwner(on: targetID)
            logs.append("Playback active — skipping live Hog acquire/release cycle to avoid interrupting audio. Current Hog owner PID: \(owner)")
            return (.passed, "HAL enumerated \(outputDevices.count) devices; target supports Hog Mode", logs)
        }

        let initialOwner = readHogModeOwner(on: targetID)
        logs.append("Initial kAudioDevicePropertyHogMode owner PID: \(initialOwner)")

        if initialOwner != -1 && initialOwner != getpid() {
            logs.append("Another process (PID \(initialOwner)) currently owns Hog Mode on '\(info.name)'.")
            return (.warning, "Target device is currently hogged by PID \(initialOwner)", logs)
        }

        let acquireState = acquireHogMode(on: targetID)
        switch acquireState {
        case .active:
            let verifiedPID = readHogModeOwner(on: targetID)
            logs.append("Hog Mode acquire SUCCEEDED (verified owner PID: \(verifiedPID))")
            releaseHogMode(on: targetID)
            let postReleasePID = readHogModeOwner(on: targetID)
            logs.append("Hog Mode release completed (post-release owner PID: \(postReleasePID))")
            return (.passed, "CoreAudio HAL & Hog Mode acquire/release verified in Sandbox on '\(info.name)'", logs)
        case .unsupported(let reason):
            logs.append("Hog Mode unsupported: \(reason)")
            return (.warning, reason, logs)
        case .busyByAnotherApp(let pid):
            logs.append("Busy by another PID: \(pid)")
            return (.warning, "Hog Mode busy by PID \(pid)", logs)
        case .failed(let osStatus):
            logs.append("Hog Mode acquire returned OSStatus \(osStatus)")
            return (.warning, "CoreAudio HAL returned OSStatus \(osStatus) on Hog acquire", logs)
        case .inactive, .armedWaitingForPlayback:
            return (.warning, "Unexpected idle state during probe", logs)
        }
    }
}
#endif
