import Foundation

/// Tri-state audio output route check (`#30`):
/// - `.audible`: CoreAudio confirmed non-muted output with non-zero volume.
/// - `.muted`: output is muted or volume <= 0.001 (all channels muted/zero).
/// - `.unknown`: fixed-volume DAC/HDMI without mute/volume properties or HAL error -> silent by default!
public enum AudioOutputMuteState: Equatable, Sendable {
    case audible
    case muted
    case unknown

    /// Conservative policy (`#30`): ONLY `.audible` allows playback; `.muted` and `.unknown` stay silent.
    public var shouldSuppressPlayback: Bool {
        self != .audible
    }
}

/// Pure testable CoreAudio channel/master mute evaluator (`#30`).
public struct AudioOutputHALSnapshot: Equatable, Sendable {
    public let hasDefaultDevice: Bool
    public let mainMute: Bool?
    public let mainVolume: Float?
    /// Per-channel mute states (1...N), e.g., `[false, false]` for stereo.
    public let channelMutes: [Bool]
    /// Per-channel scalar volumes (1...N), e.g., `[0.5, 0.5]`.
    public let channelVolumes: [Float]
    public let hadReadError: Bool

    public init(
        hasDefaultDevice: Bool,
        mainMute: Bool? = nil,
        mainVolume: Float? = nil,
        channelMutes: [Bool] = [],
        channelVolumes: [Float] = [],
        hadReadError: Bool = false
    ) {
        self.hasDefaultDevice = hasDefaultDevice
        self.mainMute = mainMute
        self.mainVolume = mainVolume
        self.channelMutes = channelMutes
        self.channelVolumes = channelVolumes
        self.hadReadError = hadReadError
    }

    public func evaluateMuteState() -> AudioOutputMuteState {
        guard hasDefaultDevice, !hadReadError else { return .unknown }

        var hasAudibleEvidence = false

        if let mainMute {
            if mainMute { return .muted }
            hasAudibleEvidence = true
        }
        if let mainVolume {
            if mainVolume <= 0.001 { return .muted }
            hasAudibleEvidence = true
        }

        // Per-channel checks: a single muted/quiet channel is NOT global mute; ALL checked channels must be muted/zero!
        if !channelMutes.isEmpty {
            if channelMutes.allSatisfy({ $0 == true }) { return .muted }
            if channelMutes.contains(false) { hasAudibleEvidence = true }
        }
        if !channelVolumes.isEmpty {
            if channelVolumes.allSatisfy({ $0 <= 0.001 }) { return .muted }
            if channelVolumes.contains(where: { $0 > 0.001 }) { hasAudibleEvidence = true }
        }

        return hasAudibleEvidence ? .audible : .unknown
    }
}

/// Eight deterministic tactile audio cues matching Astra v4.0's Acoustic Identity (`RenderCues.swift`).
public enum SoundCueKind: String, CaseIterable, Codable, Hashable, Sendable {
    case scan = "01-Scan"
    case collect = "02-Collect"
    case commit = "03-Commit"
    case trash = "04-Trash"
    case delete = "05-Delete"
    case undo = "06-Undo"
    case limit = "07-Limit"
    case lock = "08-Lock"

    /// Exact verified duration of each pre-rendered `.caf` asset (`#31`).
    public var durationSeconds: TimeInterval {
        switch self {
        case .scan: return 0.216
        case .collect: return 0.068
        case .commit: return 0.112
        case .trash: return 0.254
        case .delete: return 0.154
        case .undo: return 0.268
        case .limit: return 0.052
        case .lock: return 0.076
        }
    }

    /// Higher priority cues preempt lower priority ones (`Undo / Trash / Delete > Commit > Scan > Lock / Limit > Collect`).
    public var priority: Int {
        switch self {
        case .undo, .trash, .delete: return 5
        case .commit: return 4
        case .scan: return 3
        case .lock, .limit: return 2
        case .collect: return 1
        }
    }

    /// True for cues included in `.resultsOnly` (conservative default).
    public var isResultCue: Bool {
        switch self {
        case .trash, .delete, .undo: return true
        case .scan, .collect, .commit, .limit, .lock: return false
        }
    }

    /// Minimum spacing between repeated triggers of the same cue kind (seconds).
    public var cooldownSeconds: TimeInterval {
        switch self {
        case .collect: return 0.12
        case .lock, .limit: return 0.16
        default: return 0.0
        }
    }

    public var resourceFilename: String { "\(rawValue).caf" }
}

public struct SoundCueEvent: Equatable, Sendable {
    public let kind: SoundCueKind
    public let operationID: String
    public let uptime: TimeInterval
    public let isUserInitiated: Bool
    public let isAppVisible: Bool

    public init(
        kind: SoundCueKind,
        operationID: String,
        uptime: TimeInterval,
        isUserInitiated: Bool = true,
        isAppVisible: Bool = true
    ) {
        self.kind = kind
        self.operationID = operationID
        self.uptime = uptime
        self.isUserInitiated = isUserInitiated
        self.isAppVisible = isAppVisible
    }
}

public enum SoundCueDecision: Equatable, Sendable {
    case play(SoundCueKind, delaySeconds: TimeInterval)
    case drop(reason: String)
}

/// Pure, deterministic sound cue arbitration policy (`CuePolicyTests`, `#30`, `#31`):
/// enforces master switch, `soundDetail`, visibility, tri-state mute, deduplication ring (64),
/// cooldowns, exact CAF durations, priority preemption, and operation-linked 28 ms commit→delete spacing.
public struct CuePolicy: Sendable {
    private var recentKeys: [String] = []
    private var recentKeySet = Set<String>()
    private var lastPlayedByKind: [SoundCueKind: TimeInterval] = [:]
    private var activeCue: (kind: SoundCueKind, endsAt: TimeInterval)?
    private var lastCommit: (operationID: String, at: TimeInterval)?

    public init() {}

    public mutating func evaluate(
        _ event: SoundCueEvent,
        playSounds: Bool,
        soundDetail: SoundDetailLevel,
        outputState: AudioOutputMuteState
    ) -> SoundCueDecision {
        evaluate(
            event,
            playSounds: playSounds,
            soundDetail: soundDetail,
            systemMuted: outputState.shouldSuppressPlayback
        )
    }

    public mutating func evaluate(
        _ event: SoundCueEvent,
        playSounds: Bool,
        soundDetail: SoundDetailLevel,
        systemMuted: Bool
    ) -> SoundCueDecision {
        guard playSounds else { return .drop(reason: "playSounds disabled") }
        guard !systemMuted else { return .drop(reason: "system output muted") }
        guard event.isUserInitiated else { return .drop(reason: "background event") }
        guard event.isAppVisible else { return .drop(reason: "window hidden") }
        if soundDetail == .resultsOnly && !event.kind.isResultCue {
            return .drop(reason: "filtered by resultsOnly")
        }

        // Deduplicate by (operationID + kind), keeping last 64 pairs.
        let dedupKey = "\(event.operationID)#\(event.kind.rawValue)"
        if recentKeySet.contains(dedupKey) {
            return .drop(reason: "duplicate operation cue")
        }

        // Cooldown for high-frequency micro-cues (collect 120ms, lock/limit 160ms).
        let cooldown = event.kind.cooldownSeconds
        if cooldown > 0, let prev = lastPlayedByKind[event.kind], (event.uptime - prev) < cooldown {
            return .drop(reason: "cooldown active")
        }

        // Priority check against currently playing cue (using exact CAF duration, `#31`).
        if let active = activeCue, event.uptime < active.endsAt {
            if event.kind.priority < active.kind.priority {
                return .drop(reason: "lower priority than active cue")
            }
        }

        // Commit -> Delete gap: bound to the SAME operationID (`#31`) using exact Commit duration (112 ms) + 28 ms gap.
        var delay: TimeInterval = 0
        if event.kind == .delete, let commit = lastCommit, commit.operationID == event.operationID {
            let commitDuration = SoundCueKind.commit.durationSeconds
            let elapsed = event.uptime - commit.at
            if elapsed >= 0 && elapsed < (commitDuration + 0.028) {
                let commitEnd = commit.at + commitDuration
                delay = max(0, (commitEnd + 0.028) - event.uptime)
            }
        }

        // Record accepted event
        recentKeys.append(dedupKey)
        recentKeySet.insert(dedupKey)
        if recentKeys.count > 64 {
            let evicted = recentKeys.removeFirst()
            recentKeySet.remove(evicted)
        }
        lastPlayedByKind[event.kind] = event.uptime
        if event.kind == .commit {
            lastCommit = (event.operationID, event.uptime)
        }
        activeCue = (event.kind, event.uptime + delay + event.kind.durationSeconds)

        return .play(event.kind, delaySeconds: delay)
    }

    public mutating func reset() {
        recentKeys.removeAll()
        recentKeySet.removeAll()
        lastPlayedByKind.removeAll()
        activeCue = nil
        lastCommit = nil
    }
}
