import Foundation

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

/// Pure, deterministic sound cue arbitration policy (`CuePolicyTests`):
/// enforces master switch, `soundDetail`, visibility, deduplication ring (64), cooldowns,
/// priority preemption, and the 28 ms commit→delete spacing gap.
public struct CuePolicy: Sendable {
    private var recentKeys: [String] = []
    private var recentKeySet = Set<String>()
    private var lastPlayedByKind: [SoundCueKind: TimeInterval] = [:]
    private var activeCue: (kind: SoundCueKind, endsAt: TimeInterval)?
    private var lastCommitAt: TimeInterval?

    public init() {}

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

        // Priority check against currently playing cue.
        if let active = activeCue, event.uptime < active.endsAt {
            if event.kind.priority < active.kind.priority {
                return .drop(reason: "lower priority than active cue")
            }
        }

        // Commit -> Delete gap: if permanent deletion completes within 140ms of Commit, wait 28ms after Commit ends.
        var delay: TimeInterval = 0
        if event.kind == .delete, let commitAt = lastCommitAt {
            let elapsed = event.uptime - commitAt
            if elapsed >= 0 && elapsed < 0.140 {
                let commitEnd = commitAt + 0.112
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
        if event.kind == .commit { lastCommitAt = event.uptime }
        activeCue = (event.kind, event.uptime + delay + 0.25)

        return .play(event.kind, delaySeconds: delay)
    }

    public mutating func reset() {
        recentKeys.removeAll()
        recentKeySet.removeAll()
        lastPlayedByKind.removeAll()
        activeCue = nil
        lastCommitAt = nil
    }
}
