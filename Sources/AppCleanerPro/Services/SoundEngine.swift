import Foundation
import AppKit
import AVFoundation
import CoreAudio
import SharedCore

/// Lightweight tactile sound player using pre-rendered deterministic `.caf` files (`P1.5`, `#30`, `#31`).
/// - Zero persistent `AVAudioEngine` graph (0.0% idle CPU).
/// - Uses tri-state CoreAudio HAL probe (`.audible` / `.muted` / `.unknown`) checking main + per-channel output;
///   defaults to silent on `.unknown` (e.g., fixed-volume DAC/HDMI without macOS volume control).
/// - Re-verifies live settings and live audio route right before delayed playback and lets fades finish cleanly.
@MainActor
public final class SoundEngine {
    public static let shared = SoundEngine()

    /// Live settings provider wired by `ScannerStore` so delayed cues always check CURRENT settings (`#31`).
    public var liveSettingsProvider: (() -> AppSettings)?

    private var policy = CuePolicy()
    private var dataCache: [SoundCueKind: Data] = [:]
    private var activePlayer: AVAudioPlayer?
    private var fadingPlayers: [AVAudioPlayer] = []
    private var pendingPlayTask: Task<Void, Never>?

    private init() {}

    /// Plays a tactile cue if allowed by settings, `CuePolicy`, window visibility, and tri-state CoreAudio HAL output check.
    public func trigger(
        _ kind: SoundCueKind,
        operationID: String = UUID().uuidString,
        settings: AppSettings,
        isUserInitiated: Bool = true,
        forceAllowInPreview: Bool = false
    ) {
        let visible = NSApp.isActive || NSApp.windows.contains(where: { $0.isVisible && !$0.isMiniaturized })
        let outputState = Self.readDefaultOutputState()
        let effectiveDetail: SoundDetailLevel = forceAllowInPreview ? .all : settings.soundDetail
        let event = SoundCueEvent(
            kind: kind,
            operationID: operationID,
            uptime: ProcessInfo.processInfo.systemUptime,
            isUserInitiated: isUserInitiated,
            isAppVisible: visible
        )
        let decision = policy.evaluate(
            event,
            playSounds: settings.playSounds,
            soundDetail: effectiveDetail,
            outputState: outputState
        )
        guard case .play(let cue, let delay) = decision else { return }

        pendingPlayTask?.cancel()
        if delay > 0.005 {
            pendingPlayTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                // Re-check LIVE settings AND live CoreAudio route right before playing (`#30`, `#31`).
                let currentSettings = self.liveSettingsProvider?() ?? settings
                let currentDetail: SoundDetailLevel = forceAllowInPreview ? .all : currentSettings.soundDetail
                guard currentSettings.playSounds else { return }
                if currentDetail == .resultsOnly && !cue.isResultCue { return }
                guard !Self.readDefaultOutputState().shouldSuppressPlayback else { return }
                self.playNow(cue)
            }
        } else {
            playNow(cue)
        }
    }

    public func cancelPending() {
        pendingPlayTask?.cancel()
        pendingPlayTask = nil
    }

    public func stopAll() {
        pendingPlayTask?.cancel()
        pendingPlayTask = nil
        activePlayer?.stop()
        activePlayer = nil
        for p in fadingPlayers { p.stop() }
        fadingPlayers.removeAll()
    }

    public func clearCache() {
        stopAll()
        dataCache.removeAll()
    }

    private func playNow(_ cue: SoundCueKind) {
        guard let data = loadCueData(cue) else { return }
        if let prev = activePlayer, prev.isPlaying {
            // Allow the short 12ms fade-out to complete before stopping so there is no audio click (`#31`).
            prev.setVolume(0, fadeDuration: 0.012)
            fadingPlayers.append(prev)
            Task { @MainActor [weak self, weak prev] in
                try? await Task.sleep(nanoseconds: 18_000_000)
                prev?.stop()
                self?.fadingPlayers.removeAll { $0 === prev || !$0.isPlaying }
            }
        }
        do {
            let player = try AVAudioPlayer(data: data)
            player.volume = 1.0
            player.numberOfLoops = 0
            player.prepareToPlay()
            player.play()
            activePlayer = player
        } catch {
            // Silent fail — never emit system beep.
        }
    }

    private func loadCueData(_ cue: SoundCueKind) -> Data? {
        if let cached = dataCache[cue] { return cached }
        guard let resURL = Bundle.main.resourceURL else { return nil }
        let fileURL = resURL.appendingPathComponent("Sounds", isDirectory: true).appendingPathComponent(cue.resourceFilename)
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        dataCache[cue] = data
        return data
    }

    /// Reads CoreAudio default output device mute & volume across master and individual channels (`#30`).
    /// Returns `.audible`, `.muted`, or `.unknown` (fixed-volume DAC/HDMI or HAL error -> conservative silent default).
    public static func readDefaultOutputState() -> AudioOutputMuteState {
        readDefaultOutputSnapshot().evaluateMuteState()
    }

    public static func readDefaultOutputSnapshot() -> AudioOutputHALSnapshot {
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID)
        guard status == noErr, deviceID != kAudioObjectUnknown else {
            return AudioOutputHALSnapshot(hasDefaultDevice: false, hadReadError: status != noErr)
        }

        var hadError = false
        var mainMute: Bool? = nil
        var mainVol: Float? = nil

        var muteAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &muteAddr) {
            var muted: UInt32 = 0
            var mSize = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(deviceID, &muteAddr, 0, nil, &mSize, &muted) == noErr {
                mainMute = (muted != 0)
            } else {
                hadError = true
            }
        }

        var volAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &volAddr) {
            var vol: Float32 = 0
            var vSize = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectGetPropertyData(deviceID, &volAddr, 0, nil, &vSize, &vol) == noErr {
                mainVol = vol
            } else {
                hadError = true
            }
        }

        // Determine actual output channel count via stream configuration and probe channels 1...N.
        let channelCount = outputChannelCount(for: deviceID)
        var channelMutes: [Bool] = []
        var channelVols: [Float] = []
        if channelCount > 0 {
            for ch in 1...min(channelCount, 16) {
                let elem = AudioObjectPropertyElement(ch)
                var chMuteAddr = AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyMute,
                    mScope: kAudioDevicePropertyScopeOutput,
                    mElement: elem
                )
                if AudioObjectHasProperty(deviceID, &chMuteAddr) {
                    var muted: UInt32 = 0
                    var mSize = UInt32(MemoryLayout<UInt32>.size)
                    if AudioObjectGetPropertyData(deviceID, &chMuteAddr, 0, nil, &mSize, &muted) == noErr {
                        channelMutes.append(muted != 0)
                    }
                }
                var chVolAddr = AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyVolumeScalar,
                    mScope: kAudioDevicePropertyScopeOutput,
                    mElement: elem
                )
                if AudioObjectHasProperty(deviceID, &chVolAddr) {
                    var vol: Float32 = 0
                    var vSize = UInt32(MemoryLayout<Float32>.size)
                    if AudioObjectGetPropertyData(deviceID, &chVolAddr, 0, nil, &vSize, &vol) == noErr {
                        channelVols.append(vol)
                    }
                }
            }
        }

        return AudioOutputHALSnapshot(
            hasDefaultDevice: true,
            mainMute: mainMute,
            mainVolume: mainVol,
            channelMutes: channelMutes,
            channelVolumes: channelVols,
            hadReadError: hadError
        )
    }

    private static func outputChannelCount(for deviceID: AudioDeviceID) -> Int {
        var cfgAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &cfgAddr) else { return 0 }
        var byteSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &cfgAddr, 0, nil, &byteSize) == noErr,
              byteSize >= UInt32(MemoryLayout<AudioBufferList>.size) else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(byteSize), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &cfgAddr, 0, nil, &byteSize, raw) == noErr else { return 0 }
        let listPtr = raw.assumingMemoryBound(to: AudioBufferList.self)
        let buffers = UnsafeMutableAudioBufferListPointer(listPtr)
        return buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
    }
}
