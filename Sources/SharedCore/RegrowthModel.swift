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

/// One observed cleanup -> regrowth episode for an HMAC-keyed cache path.
public struct RegrowthEpisode: Codable, Equatable, Sendable {
    public let cleanedAt: Date
    public let cleanedBytes: Int64
    public var observedAt: Date?
    public var regrownBytes: Int64?

    public init(
        cleanedAt: Date,
        cleanedBytes: Int64,
        observedAt: Date? = nil,
        regrownBytes: Int64? = nil
    ) {
        self.cleanedAt = cleanedAt
        self.cleanedBytes = cleanedBytes
        self.observedAt = observedAt
        self.regrownBytes = regrownBytes
    }

    public var regrowthShare: Double? {
        guard cleanedBytes > 0, let regrownBytes else { return nil }
        return min(1.5, max(0.0, Double(regrownBytes) / Double(cleanedBytes)))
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

/// Honest disclosure tier for cache regrowth observations (`P2.2`):
/// - 0–1 completed observations: hidden (never fabricates predictions).
/// - 2–4 completed observations: shows factual observed range only.
/// - >=5 completed observations: provides median regrowth share & intra-tier sustainability weight.
public enum RegrowthBand: Equatable, Sendable {
    case insufficient
    case observedRange(minShare: Double, maxShare: Double, episodes: Int)
    case medianEstimate(medianShare: Double, episodes: Int)

    /// Sustainability factor in `0.15...1.0` applied ONLY for intra-tier ranking in `.keepForWeek` mode.
    /// Higher means space stays free longer; lower means the cache quickly regrows.
    public var sustainabilityWeight: Double {
        switch self {
        case .insufficient:
            return 1.0
        case .observedRange(let minShare, let maxShare, _):
            let mid = (minShare + maxShare) / 2.0
            return max(0.15, 1.0 - min(1.0, mid))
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
                return "После \(episodes) прошлых очисток возвращалось около \(lo) %"
            }
            return "После \(episodes) прошлых очисток за неделю возвращалось \(lo)–\(hi) %"
        case .medianEstimate(let medianShare, let episodes):
            let pct = Int((min(1.0, medianShare) * 100).rounded())
            return "Медиана возврата за неделю: \(pct) % (\(episodes) наблюдений)"
        }
    }
}

/// Opt-in, HMAC-keyed local cache regrowth model ("Что продержится неделю?").
/// Stores zero raw personal paths on disk and NEVER overrides safety tiers or user checkboxes.
public enum RegrowthTracker {
    public static let minObservationAgeSeconds: TimeInterval = 3 * 86_400
    public static let maxObservationAgeSeconds: TimeInterval = 14 * 86_400

    public static func recordCleanup(
        pathsAndBytes: [(path: String, bytes: Int64)],
        at date: Date = Date(),
        into archive: inout RegrowthArchive,
        keyData: Data
    ) {
        for entry in pathsAndBytes where entry.bytes >= 5_000_000 {
            let opaque = StorageTimeline.opaquePathKey(for: entry.path, keyData: keyData)
            var rec = archive.records[opaque] ?? RegrowthRecord(opaqueKey: opaque)
            rec.episodes.append(RegrowthEpisode(cleanedAt: date, cleanedBytes: entry.bytes))
            if rec.episodes.count > RegrowthRecord.maxEpisodesPerKey {
                rec.episodes = Array(rec.episodes.suffix(RegrowthRecord.maxEpisodesPerKey))
            }
            archive.records[opaque] = rec
        }
        trimIfNeeded(&archive)
    }

    public static func observeScan(
        currentSizesByPath: [String: Int64],
        at date: Date = Date(),
        into archive: inout RegrowthArchive,
        keyData: Data,
        minAgeSeconds: TimeInterval = minObservationAgeSeconds,
        maxAgeSeconds: TimeInterval = maxObservationAgeSeconds
    ) {
        guard !archive.records.isEmpty else { return }
        var currentByOpaque: [String: Int64] = [:]
        currentByOpaque.reserveCapacity(currentSizesByPath.count)
        for (rawPath, bytes) in currentSizesByPath where bytes >= 0 {
            let opaque = StorageTimeline.opaquePathKey(for: rawPath, keyData: keyData)
            currentByOpaque[opaque] = max(currentByOpaque[opaque] ?? 0, bytes)
        }

        for (opaque, var rec) in archive.records {
            var changed = false
            for idx in rec.episodes.indices {
                guard rec.episodes[idx].observedAt == nil else { continue }
                let age = date.timeIntervalSince(rec.episodes[idx].cleanedAt)
                guard age >= minAgeSeconds else { continue }
                if age <= maxAgeSeconds {
                    rec.episodes[idx].observedAt = date
                    rec.episodes[idx].regrownBytes = currentByOpaque[opaque] ?? 0
                    changed = true
                }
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

    /// Re-orders candidates ONLY within their existing `RecoveryCostTier`.
    /// Never promotes `manualPersonalData` or mutates safety boundaries.
    public static func orderedWithinTiers(
        _ candidates: [CleanupPlanCandidate],
        mode: CleanupHorizonMode,
        archive: RegrowthArchive,
        keyData: Data?
    ) -> [CleanupPlanCandidate] {
        guard mode == .keepForWeek, let keyData, !archive.records.isEmpty else {
            return candidates
        }
        func retainedScore(_ c: CleanupPlanCandidate) -> Double {
            let b = band(forPath: c.url.path, in: archive, keyData: keyData)
            return Double(c.sizeBytes) * b.sustainabilityWeight
        }
        return candidates.sorted { lhs, rhs in
            if lhs.tier != rhs.tier { return lhs.tier < rhs.tier }
            let ls = retainedScore(lhs)
            let rs = retainedScore(rhs)
            if abs(ls - rs) > 1.0 { return ls > rs }
            return lhs.sizeBytes > rhs.sizeBytes
        }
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

    public static func clear(at url: URL = fileURL) {
        try? FileManager.default.removeItem(at: url)
    }
}
