import Foundation
import Darwin

/// Planning horizon toggle for `NeedSpacePlannerSheet` (`P2.2`).
public enum CleanupHorizonMode: String, CaseIterable, Identifiable, Sendable {
    case now = "now"
    case keepForWeek = "week"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .now: return "Сейчас"
        case .keepForWeek: return "На неделю"
        }
    }
}

/// One observed cleanup -> regrowth episode for an HMAC-keyed proven cache path (`#27`).
public struct RegrowthEpisode: Codable, Equatable, Sendable {
    public let cleanedAt: Date
    public let cleanedBytes: Int64
    /// Bytes remaining right after cleanup so regrowth is measured strictly as growth ABOVE remainder (`#27`).
    public let remainderBytes: Int64
    public let scopeFDA: Bool?
    public let volumeAlias: String?
    public var observedAt: Date?
    public var regrownBytes: Int64?
    public var invalidatedByUndo: Bool

    public init(
        cleanedAt: Date,
        cleanedBytes: Int64,
        remainderBytes: Int64 = 0,
        scopeFDA: Bool? = nil,
        volumeAlias: String? = nil,
        observedAt: Date? = nil,
        regrownBytes: Int64? = nil,
        invalidatedByUndo: Bool = false
    ) {
        self.cleanedAt = cleanedAt
        self.cleanedBytes = cleanedBytes
        self.remainderBytes = max(0, remainderBytes)
        self.scopeFDA = scopeFDA
        self.volumeAlias = volumeAlias
        self.observedAt = observedAt
        self.regrownBytes = regrownBytes
        self.invalidatedByUndo = invalidatedByUndo
    }

    private enum CodingKeys: String, CodingKey {
        case cleanedAt, cleanedBytes, remainderBytes, scopeFDA, volumeAlias, observedAt, regrownBytes, invalidatedByUndo
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cleanedAt = try c.decode(Date.self, forKey: .cleanedAt)
        cleanedBytes = try c.decode(Int64.self, forKey: .cleanedBytes)
        remainderBytes = try c.decodeIfPresent(Int64.self, forKey: .remainderBytes) ?? 0
        scopeFDA = try c.decodeIfPresent(Bool.self, forKey: .scopeFDA)
        volumeAlias = try c.decodeIfPresent(String.self, forKey: .volumeAlias)
        observedAt = try c.decodeIfPresent(Date.self, forKey: .observedAt)
        regrownBytes = try c.decodeIfPresent(Int64.self, forKey: .regrownBytes)
        invalidatedByUndo = try c.decodeIfPresent(Bool.self, forKey: .invalidatedByUndo) ?? false
    }

    public var regrowthShare: Double? {
        guard !invalidatedByUndo, cleanedBytes > 0, let regrownBytes else { return nil }
        let netGrowth = max(Int64(0), regrownBytes - remainderBytes)
        return min(1.5, max(0.0, Double(netGrowth) / Double(cleanedBytes)))
    }
}

public struct RegrowthRecord: Codable, Equatable, Sendable {
    public static let maxEpisodesPerKey = 12
    public let opaqueKey: String
    public var episodes: [RegrowthEpisode]

    public init(opaqueKey: String, episodes: [RegrowthEpisode] = []) {
        self.opaqueKey = opaqueKey
        self.episodes = episodes
    }
}

public struct RegrowthArchive: Codable, Equatable, Sendable {
    public static let maxKeys = 256
    public var records: [String: RegrowthRecord]

    public init(records: [String: RegrowthRecord] = [:]) {
        self.records = records
    }
}

/// Honest disclosure tier for cache regrowth observations (`P2.2`, `#27`):
/// - 0–1 valid observations: hidden (never fabricates predictions).
/// - 2–4 valid observations: informational observed range ONLY (`sustainabilityWeight == 1.0`, does NOT distort ranking).
/// - >=5 valid observations: median regrowth share & intra-tier sustainability weight.
public enum RegrowthBand: Equatable, Sendable {
    case insufficient
    case observedRange(minShare: Double, maxShare: Double, episodes: Int)
    case medianEstimate(medianShare: Double, episodes: Int)

    /// Sustainability factor in `0.15...1.0` applied ONLY at `>= 5` valid episodes for intra-tier ranking (`#27`).
    public var sustainabilityWeight: Double {
        switch self {
        case .insufficient, .observedRange:
            return 1.0
        case .medianEstimate(let medianShare, _):
            return max(0.15, 1.0 - min(1.0, medianShare))
        }
    }

    public var russianNote: String? {
        switch self {
        case .insufficient:
            return nil
        case .observedRange(let minShare, let maxShare, let episodes):
            let lo = Int((min(1.0, minShare) * 100).rounded())
            let hi = Int((min(1.0, maxShare) * 100).rounded())
            if lo == hi {
                return "После \(episodes) прошлых очисток возвращалось около \(lo) % (справочно)"
            }
            return "После \(episodes) прошлых очисток за неделю возвращалось \(lo)–\(hi) % (справочно)"
        case .medianEstimate(let medianShare, let episodes):
            let pct = Int((min(1.0, medianShare) * 100).rounded())
            return "Медиана возврата за неделю: \(pct) % (\(episodes) наблюдений)"
        }
    }
}

/// Opt-in, HMAC-keyed local cache regrowth model ("Что продержится неделю?", `#27`).
/// Tracks ONLY proven caches, uses a strict 6–8 day observation window, never fabricates `0%` on missing/empty indices,
/// invalidates undone episodes, and sorts strictly transitively within existing `RecoveryCostTier`.
public enum RegrowthTracker {
    public static let minObservationAgeSeconds: TimeInterval = 6 * 86_400
    public static let maxObservationAgeSeconds: TimeInterval = 8 * 86_400

    public static func recordCleanup(
        pathsAndBytes: [(path: String, bytes: Int64)],
        at date: Date = Date(),
        scopeFDA: Bool? = nil,
        volumeAlias: String? = nil,
        into archive: inout RegrowthArchive,
        keyData: Data
    ) {
        let entries = pathsAndBytes.map { (path: $0.path, cleanedBytes: $0.bytes, remainderBytes: Int64(0)) }
        recordCleanup(entries: entries, at: date, scopeFDA: scopeFDA, volumeAlias: volumeAlias, into: &archive, keyData: keyData)
    }

    public static func recordCleanup(
        entries: [(path: String, cleanedBytes: Int64, remainderBytes: Int64)],
        at date: Date = Date(),
        scopeFDA: Bool? = nil,
        volumeAlias: String? = nil,
        into archive: inout RegrowthArchive,
        keyData: Data
    ) {
        for entry in entries where entry.cleanedBytes >= 5_000_000 {
            let opaque = StorageTimeline.opaquePathKey(for: entry.path, keyData: keyData)
            var rec = archive.records[opaque] ?? RegrowthRecord(opaqueKey: opaque)
            rec.episodes.append(RegrowthEpisode(
                cleanedAt: date,
                cleanedBytes: entry.cleanedBytes,
                remainderBytes: entry.remainderBytes,
                scopeFDA: scopeFDA,
                volumeAlias: volumeAlias
            ))
            if rec.episodes.count > RegrowthRecord.maxEpisodesPerKey {
                rec.episodes = Array(rec.episodes.suffix(RegrowthRecord.maxEpisodesPerKey))
            }
            archive.records[opaque] = rec
        }
        trimIfNeeded(&archive)
    }

    /// Invalidates matching regrowth episodes when the user undoes (`⌘Z`) a cleanup (`#27`).
    public static func invalidateForUndo(
        restoredPaths: [String],
        at date: Date = Date(),
        into archive: inout RegrowthArchive,
        keyData: Data
    ) {
        guard !archive.records.isEmpty, !restoredPaths.isEmpty else { return }
        for path in restoredPaths {
            let opaque = StorageTimeline.opaquePathKey(for: path, keyData: keyData)
            guard var rec = archive.records[opaque] else { continue }
            if let lastIdx = rec.episodes.lastIndex(where: { !$0.invalidatedByUndo && abs(date.timeIntervalSince($0.cleanedAt)) <= 14 * 86_400 }) {
                rec.episodes[lastIdx].invalidatedByUndo = true
                archive.records[opaque] = rec
            }
        }
    }

    /// Observes cache sizes for open episodes within the strict 6–8 day window (`#27`).
    /// CRITICAL: A missing key or empty `currentSizesByPath` is treated as UNKNOWN and skipped — NEVER as `0%` regrowth!
    /// At most ONE open episode per key is resolved per independent scan observation.
    public static func observeScan(
        currentSizesByPath: [String: Int64],
        at date: Date = Date(),
        scopeFDA: Bool? = nil,
        volumeAlias: String? = nil,
        into archive: inout RegrowthArchive,
        keyData: Data,
        minAgeSeconds: TimeInterval = minObservationAgeSeconds,
        maxAgeSeconds: TimeInterval = maxObservationAgeSeconds
    ) {
        guard !archive.records.isEmpty, !currentSizesByPath.isEmpty else { return }
        var currentByOpaque: [String: Int64] = [:]
        currentByOpaque.reserveCapacity(currentSizesByPath.count)
        for (rawPath, bytes) in currentSizesByPath where bytes >= 0 {
            let opaque = StorageTimeline.opaquePathKey(for: rawPath, keyData: keyData)
            currentByOpaque[opaque] = max(currentByOpaque[opaque] ?? 0, bytes)
        }

        for (opaque, var rec) in archive.records {
            // Skip keys that were NOT explicitly observed in this scan (missing != 0!).
            guard let observedBytes = currentByOpaque[opaque] else { continue }
            var changed = false
            // Resolve at most one open eligible episode per independent scan observation (most recent eligible first).
            for idx in rec.episodes.indices.reversed() {
                let ep = rec.episodes[idx]
                guard !ep.invalidatedByUndo, ep.observedAt == nil else { continue }
                if let epFDA = ep.scopeFDA, let currFDA = scopeFDA, epFDA != currFDA { continue }
                if let epVol = ep.volumeAlias, let currVol = volumeAlias, !epVol.isEmpty, !currVol.isEmpty, epVol != currVol { continue }
                let age = date.timeIntervalSince(ep.cleanedAt)
                guard age >= minAgeSeconds && age <= maxAgeSeconds else { continue }
                rec.episodes[idx].observedAt = date
                rec.episodes[idx].regrownBytes = observedBytes
                changed = true
                break
            }
            if changed {
                archive.records[opaque] = rec
            }
        }
    }

    public static func band(forPath path: String, in archive: RegrowthArchive, keyData: Data?) -> RegrowthBand {
        guard let keyData else { return .insufficient }
        let opaque = StorageTimeline.opaquePathKey(for: path, keyData: keyData)
        guard let rec = archive.records[opaque] else { return .insufficient }
        let shares = rec.episodes.compactMap(\.regrowthShare).sorted()
        guard shares.count >= 2 else { return .insufficient }
        if shares.count < 5 {
            return .observedRange(minShare: shares.first ?? 0, maxShare: shares.last ?? 0, episodes: shares.count)
        }
        let mid = shares.count / 2
        let median: Double = shares.count % 2 == 1
            ? shares[mid]
            : (shares[mid - 1] + shares[mid]) / 2.0
        return .medianEstimate(medianShare: median, episodes: shares.count)
    }

    /// Re-orders candidates ONLY within their existing `RecoveryCostTier` using a precomputed strict weak ordering
    /// `(tier, retainedScore, sizeBytes, originalIndex)` — guaranteed transitive (`#27`).
    /// Never promotes `manualPersonalData` or mutates safety boundaries; 2–4 episode bands have weight 1.0 (informational only).
    public static func orderedWithinTiers(
        _ candidates: [CleanupPlanCandidate],
        mode: CleanupHorizonMode,
        archive: RegrowthArchive,
        keyData: Data?
    ) -> [CleanupPlanCandidate] {
        guard mode == .keepForWeek, let keyData, !archive.records.isEmpty else {
            return candidates
        }
        struct SortEntry {
            let candidate: CleanupPlanCandidate
            let retainedScore: Double
            let originalIndex: Int
        }
        let entries: [SortEntry] = candidates.enumerated().map { idx, c in
            let b = band(forPath: c.url.path, in: archive, keyData: keyData)
            let score = Double(c.sizeBytes) * b.sustainabilityWeight
            return SortEntry(candidate: c, retainedScore: score, originalIndex: idx)
        }
        return entries.sorted { lhs, rhs in
            if lhs.candidate.tier != rhs.candidate.tier {
                return lhs.candidate.tier < rhs.candidate.tier
            }
            if lhs.retainedScore != rhs.retainedScore {
                return lhs.retainedScore > rhs.retainedScore
            }
            if lhs.candidate.sizeBytes != rhs.candidate.sizeBytes {
                return lhs.candidate.sizeBytes > rhs.candidate.sizeBytes
            }
            return lhs.originalIndex < rhs.originalIndex
        }.map(\.candidate)
    }

    private static func trimIfNeeded(_ archive: inout RegrowthArchive) {
        guard archive.records.count > RegrowthArchive.maxKeys else { return }
        let sortedKeys = archive.records.sorted { lhs, rhs in
            let lDate = lhs.value.episodes.last?.cleanedAt ?? .distantPast
            let rDate = rhs.value.episodes.last?.cleanedAt ?? .distantPast
            return lDate > rDate
        }.prefix(RegrowthArchive.maxKeys).map(\.key)
        let keep = Set(sortedKeys)
        archive.records = archive.records.filter { keep.contains($0.key) }
    }
}

/// Atomic `0600` local persistence for opt-in regrowth history inside `Timeline/`.
public enum RegrowthStore {
    public static var fileURL: URL {
        StorageTimelineStore.directoryURL.appendingPathComponent("regrowth-history.json")
    }

    public static func load(from url: URL = fileURL) -> RegrowthArchive {
        guard let data = try? Data(contentsOf: url) else { return RegrowthArchive() }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return (try? dec.decode(RegrowthArchive.self, from: data)) ?? RegrowthArchive()
    }

    public static func save(_ archive: RegrowthArchive, to url: URL = fileURL) {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        chmod(dir.path, 0o700)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        if let data = try? enc.encode(archive), data.count <= 4 * 1_048_576 {
            try? data.write(to: url, options: .atomic)
            chmod(url.path, 0o600)
        }
    }

    @discardableResult
    public static func clear(at url: URL = fileURL) -> Bool {
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) { try? fm.removeItem(at: url) }
        return !fm.fileExists(atPath: url.path)
    }
}
