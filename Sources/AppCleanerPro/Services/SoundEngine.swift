import Foundation
import AppKit
import AVFoundation
import CoreAudio
import SharedCore

/// Lightweight tactile sound player using pre-rendered deterministic `.caf` files (`P1.5`).
/// - Zero persistent `AVAudioEngine` graph (0.0% idle CPU).
/// - Respects `AppSettings.playSounds`, `soundDetail`, window visibility, and CoreAudio default output mute.
/// - Serializes player lifecycle cleanly; silent fallback if run outside `.app` bundle.
@MainActor
public final class SoundEngine {
    public static let shared = SoundEngine()

    private var policy = CuePolicy()
    private var dataCache: [SoundCueKind: Data] = [:]
    private var activePlayer: AVAudioPlayer?
    private var pendingPlayTask: Task<Void, Never>?

    private init() {}

    /// Plays a tactile cue if allowed by settings, `CuePolicy`, window visibility, and system output mute.
    public func trigger(
        _ kind: SoundCueKind,
        operationID: String = UUID().uuidString,
        settings: AppSettings,
        isUserInitiated: Bool = true,
        forceAllowInPreview: Bool = false
    ) {
        let visible = NSApp.isActive || NSApp.windows.contains(where: { $0.isVisible && !$0.isMiniaturized })
        let muted = Self.isDefaultOutputMutedOrUnavailable()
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
            systemMuted: muted
        )
        guard case .play(let cue, let delay) = decision else { return }

        pendingPlayTask?.cancel()
        if delay > 0.005 {
            pendingPlayTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard !Task.isCancelled else { return }
                guard settings.playSounds, !Self.isDefaultOutputMutedOrUnavailable() else { return }
                self?.playNow(cue)
            }
        } else {
            playNow(cue)
        }
    }

    public func stopAll() {
        pendingPlayTask?.cancel()
        pendingPlayTask = nil
        activePlayer?.stop()
        activePlayer = nil
    }

    public func clearCache() {
        stopAll()
        dataCache.removeAll()
    }

    private func playNow(_ cue: SoundCueKind) {
        guard let data = loadCueData(cue) else { return }
        if let prev = activePlayer, prev.isPlaying {
            prev.setVolume(0, fadeDuration: 0.008)
            prev.stop()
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

    /// Reads CoreAudio default output device mute & volume state without altering system volume.
    /// If the output route cannot be confirmed or is muted, skips playback conservatively.
    private static func isDefaultOutputMutedOrUnavailable() -> Bool {
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID)
        guard status == noErr, deviceID != kAudioObjectUnknown else { return true }

        // Check main-channel mute property if present
        var muteAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &muteAddr) {
            var muted: UInt32 = 0
            var mSize = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(deviceID, &muteAddr, 0, nil, &mSize, &muted) == noErr, muted != 0 {
                return true
            }
        }

        // Check scalar volume (if 0.0 on main channel, treat as muted)
        var volAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &volAddr) {
            var vol: Float32 = 1.0
            var vSize = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectGetPropertyData(deviceID, &volAddr, 0, nil, &vSize, &vol) == noErr, vol <= 0.001 {
                return true
            }
        }
        return false
    }
}
