import Foundation
import CryptoKit
import Darwin

/// One privacy-preserving opaque folder size observation inside a daily Storage Replay snapshot (`P1.4`).
/// Raw personal paths are NEVER stored on disk — only an HMAC-SHA256 key derived from a local-only random secret.
public struct TimelineEntry: Codable, Equatable, Sendable {
    public let opaqueKey: String
    public let allocatedBytes: Int64
    public let volumeID: String

    public init(opaqueKey: String, allocatedBytes: Int64, volumeID: String = "root") {
        self.opaqueKey = opaqueKey
        self.allocatedBytes = allocatedBytes
        self.volumeID = volumeID
    }
}

/// One daily Storage Replay snapshot recorded after a completed full scan (max 1 per calendar day, up to 30 calendar days).
public struct StorageTimelineSnapshot: Codable, Equatable, Identifiable, Sendable {
    public var id: String { dayKey }
    public let dayKey: String
    public let scanDate: Date
    public let scopeFDA: Bool
    /// Local opaque volume alias derived via HMAC of the mounted volume UUID (`#26`).
    public let volumeAlias: String
    public let scopeFingerprint: String
    public let freeBytes: Int64
    public let entries: [String: TimelineEntry]

    public init(
        dayKey: String,
        scanDate: Date,
        scopeFDA: Bool,
        volumeAlias: String = "",
        scopeFingerprint: String = "",
        freeBytes: Int64,
        entries: [String: TimelineEntry]
    ) {
        self.dayKey = dayKey
        self.scanDate = scanDate
        self.scopeFDA = scopeFDA
        self.volumeAlias = volumeAlias
        self.scopeFingerprint = scopeFingerprint.isEmpty ? "fda:\(scopeFDA)|vol:\(volumeAlias)" : scopeFingerprint
        self.freeBytes = freeBytes
        self.entries = entries
    }

    private enum CodingKeys: String, CodingKey {
        case dayKey, scanDate, scopeFDA, volumeAlias, scopeFingerprint, freeBytes, entries
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        dayKey = try c.decode(String.self, forKey: .dayKey)
        scanDate = try c.decode(Date.self, forKey: .scanDate)
        scopeFDA = try c.decode(Bool.self, forKey: .scopeFDA)
        volumeAlias = try c.decodeIfPresent(String.self, forKey: .volumeAlias) ?? ""
        scopeFingerprint = try c.decodeIfPresent(String.self, forKey: .scopeFingerprint) ?? "fda:\(scopeFDA)|vol:\(volumeAlias)"
        freeBytes = try c.decode(Int64.self, forKey: .freeBytes)
        entries = try c.decodeIfPresent([String: TimelineEntry].self, forKey: .entries) ?? [:]
    }

    public static func makeDayKey(for date: Date) -> String {
        let cal = Calendar(identifier: .gregorian)
        let comps = cal.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 2026, comps.month ?? 1, comps.day ?? 1)
    }
}

public struct StorageTimelineArchive: Codable, Equatable, Sendable {
    public static let maxSnapshots = 30
    public static let maxRetentionDays = 30
    public var snapshots: [StorageTimelineSnapshot]

    public init(snapshots: [StorageTimelineSnapshot] = []) {
        self.snapshots = snapshots
    }
}

/// Local-only HMAC-keyed 30-day Storage Replay engine (`P1.4`, `#19`, `#26`).
/// Never writes raw personal paths to disk, guards against FDA and volume scope changes so permission flips
/// never invent fake growth, enforces strict 30-calendar-day retention, and cleans up completely without touching Undo.
public enum StorageTimeline {
    public static func opaquePathKey(for path: String, keyData: Data) -> String {
        let std = URL(fileURLWithPath: path).standardizedFileURL.path
        let symKey = SymmetricKey(data: keyData)
        let mac = HMAC<SHA256>.authenticationCode(for: Data(std.utf8), using: symKey)
        return mac.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// Derives a local-only opaque volume alias (never leaks raw hardware UUID to disk).
    public static func opaqueVolumeAlias(forMountPath mountPath: String = "/", keyData: Data) -> String {
        let info = VolumeSampler.readFreshVolumeInfo(atMountPath: mountPath)
        let rawID = info.volumeUUID ?? mountPath
        return opaquePathKey(for: "volume::" + rawID, keyData: keyData)
    }

    /// Builds a daily snapshot from a `ScanSizeIndex` using the local-only HMAC key.
    public static func buildSnapshot(
        from index: ScanSizeIndex,
        scopeFDA: Bool,
        freeBytes: Int64,
        keyData: Data,
        volumeAlias: String? = nil
    ) -> StorageTimelineSnapshot {
        let alias = volumeAlias ?? opaqueVolumeAlias(forMountPath: "/", keyData: keyData)
        var entries: [String: TimelineEntry] = [:]
        entries.reserveCapacity(index.sizes.count)
        for (path, bytes) in index.sizes where bytes > 0 {
            let key = opaquePathKey(for: path, keyData: keyData)
            entries[key] = TimelineEntry(opaqueKey: key, allocatedBytes: bytes, volumeID: alias)
        }
        return StorageTimelineSnapshot(
            dayKey: StorageTimelineSnapshot.makeDayKey(for: index.date),
            scanDate: index.date,
            scopeFDA: scopeFDA,
            volumeAlias: alias,
            scopeFingerprint: "fda:\(scopeFDA)|vol:\(alias)",
            freeBytes: freeBytes,
            entries: entries
        )
    }

    /// Inserts or replaces the snapshot for the same calendar day, prunes snapshots older than 30 calendar days (`#26`),
    /// and trims to `maxSnapshots` (30).
    public static func appending(
        _ snapshot: StorageTimelineSnapshot,
        to archive: StorageTimelineArchive,
        referenceDate: Date? = nil
    ) -> StorageTimelineArchive {
        var list = archive.snapshots.filter { $0.dayKey != snapshot.dayKey }
        list.append(snapshot)
        list.sort { $0.dayKey < $1.dayKey }
        let newestDate = referenceDate ?? list.map(\.scanDate).max() ?? snapshot.scanDate
        let cutoff = newestDate.addingTimeInterval(-Double(StorageTimelineArchive.maxRetentionDays) * 86_400)
        list = list.filter { $0.scanDate >= cutoff }
        if list.count > StorageTimelineArchive.maxSnapshots {
            list = Array(list.suffix(StorageTimelineArchive.maxSnapshots))
        }
        return StorageTimelineArchive(snapshots: list)
    }

    /// Compares a historical baseline snapshot against current live paths in memory.
    /// Returns empty comparisons (and an honest note) whenever `scopeFDA` or `volumeAlias` changed (`#26`).
    public static func compare(
        baseline: StorageTimelineSnapshot,
        currentSizesByPath: [String: Int64],
        currentFDA: Bool,
        keyData: Data,
        currentVolumeAlias: String? = nil
    ) -> (comparisons: [String: DiskSliceComparison], scopeMismatchNote: String?) {
        guard baseline.scopeFDA == currentFDA else {
            return (
                [:],
                "Охват доступа (Full Disk Access) изменился с даты \(baseline.dayKey) — сравнение отключено, чтобы не искажать рост."
            )
        }
        if let currVol = currentVolumeAlias, !currVol.isEmpty, !baseline.volumeAlias.isEmpty, baseline.volumeAlias != currVol {
            return (
                [:],
                "Том изменился с даты \(baseline.dayKey) — сравнение отключено, чтобы не смешивать разные диски."
            )
        }
        var out: [String: DiskSliceComparison] = [:]
        for (rawPath, currentBytes) in currentSizesByPath where currentBytes > 0 {
            let std = URL(fileURLWithPath: rawPath).standardizedFileURL.path
            let opaque = opaquePathKey(for: std, keyData: keyData)
            guard let old = baseline.entries[opaque], old.allocatedBytes > 0 else { continue }
            if currentBytes != old.allocatedBytes {
                out[std] = DiskSliceComparison(
                    path: std,
                    beforeBytes: old.allocatedBytes,
                    afterBytes: currentBytes,
                    baselineLabel: baseline.dayKey
                )
            }
        }
        return (out, nil)
    }
}

/// Atomic `0600` local file storage for Storage Replay snapshots + random local HMAC key.
public enum StorageTimelineStore {
    public static var directoryURL: URL {
        AppPaths.userSupportDir.appendingPathComponent("Timeline", isDirectory: true)
    }
    public static var archiveURL: URL {
        directoryURL.appendingPathComponent("storage-timeline.json")
    }
    public static var hmacKeyURL: URL {
        directoryURL.appendingPathComponent("timeline.key")
    }

    /// Strictly read-only key load — NEVER creates a key file on disk (`#19`, `#40`).
    public static func loadKeyIfPresent(at url: URL = hmacKeyURL) -> Data? {
        guard let existing = try? Data(contentsOf: url), existing.count == 32 else { return nil }
        return existing
    }

    public static func loadOrCreateKey(at url: URL = hmacKeyURL) -> Data? {
        if let existing = loadKeyIfPresent(at: url) {
            return existing
        }
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        chmod(dir.path, 0o700)
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
        let data = Data(bytes)
        do {
            try data.write(to: url, options: .atomic)
            chmod(url.path, 0o600)
            return data
        } catch {
            return nil
        }
    }

    public static func loadArchive(from url: URL = archiveURL) -> StorageTimelineArchive {
        guard let data = try? Data(contentsOf: url) else { return StorageTimelineArchive() }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return (try? dec.decode(StorageTimelineArchive.self, from: data)) ?? StorageTimelineArchive()
    }

    public static func saveArchive(_ archive: StorageTimelineArchive, to url: URL = archiveURL) {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        chmod(dir.path, 0o700)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        if let data = try? enc.encode(archive), data.count <= 16 * 1_048_576 {
            try? data.write(to: url, options: .atomic)
            chmod(url.path, 0o600)
        }
    }

    /// Removes all timeline snapshots and the local HMAC key without affecting Undo journals.
    /// Returns true ONLY when both files are verified absent on disk (`#19`).
    @discardableResult
    public static func clearAll(archiveURL: URL = archiveURL, keyURL: URL = hmacKeyURL) -> Bool {
        let fm = FileManager.default
        if fm.fileExists(atPath: archiveURL.path) { try? fm.removeItem(at: archiveURL) }
        if fm.fileExists(atPath: keyURL.path) { try? fm.removeItem(at: keyURL) }
        return !fm.fileExists(atPath: archiveURL.path) && !fm.fileExists(atPath: keyURL.path)
    }
}

/// Single serialized owner of Storage Replay snapshots, Regrowth observations, and the local HMAC key (`#19`).
/// Enforces a monotonic `consentEpoch`: toggling Replay OFF or clicking Clear immediately increments the epoch,
/// rejects any in-flight scan/cleanup writer with a stale epoch, drains any active write, removes key + both archives,
/// and verifies absence on disk — while leaving Undo journals byte-for-byte untouched.
public final class PrivacyHistoryCoordinator: @unchecked Sendable {
    public static let shared = PrivacyHistoryCoordinator()

    private let serialQueue = DispatchQueue(label: "com.appcleanerpro.privacy-history", qos: .utility)
    private let stateLock = NSLock()
    private var _consentEpoch: Int = 1
    private var _consentEnabled: Bool
    private let archiveURL: URL
    private let regrowthURL: URL
    private let keyURL: URL

    public init(
        consentEnabled: Bool = AppSettingsStore.load().storageTimelineEnabled,
        archiveURL: URL = StorageTimelineStore.archiveURL,
        regrowthURL: URL = RegrowthStore.fileURL,
        keyURL: URL = StorageTimelineStore.hmacKeyURL
    ) {
        self._consentEnabled = consentEnabled
        self.archiveURL = archiveURL
        self.regrowthURL = regrowthURL
        self.keyURL = keyURL
    }

    public func currentState() -> (epoch: Int, enabled: Bool) {
        stateLock.lock()
        defer { stateLock.unlock() }
        return (_consentEpoch, _consentEnabled)
    }

    public func loadKeyIfAllowed() -> Data? {
        let st = currentState()
        guard st.enabled else { return nil }
        return StorageTimelineStore.loadKeyIfPresent(at: keyURL)
    }

    public func setConsentEnabled(_ enabled: Bool) -> (epoch: Int, cleared: Bool) {
        stateLock.lock()
        _consentEpoch += 1
        _consentEnabled = enabled
        let epoch = _consentEpoch
        stateLock.unlock()

        if !enabled {
            let ok = drainAndClearFiles()
            return (epoch, ok)
        }
        return (epoch, true)
    }

    /// Revokes current epoch (rejecting all in-flight writers), waits for any running commit,
    /// removes both archives + HMAC key, and verifies on-disk deletion.
    /// Does NOT alter `consentEnabled` when the user simply clears history while keeping Replay ON
    /// (only a NEW scan started after this call will capture the new epoch).
    @discardableResult
    public func clearHistory(keepConsentEnabled: Bool? = nil) -> (epoch: Int, verifiedEmpty: Bool) {
        stateLock.lock()
        _consentEpoch += 1
        if let keep = keepConsentEnabled {
            _consentEnabled = keep
        }
        let epoch = _consentEpoch
        stateLock.unlock()

        let verified = drainAndClearFiles()
        return (epoch, verified)
    }

    private func drainAndClearFiles() -> Bool {
        serialQueue.sync {
            let fm = FileManager.default
            if fm.fileExists(atPath: archiveURL.path) { try? fm.removeItem(at: archiveURL) }
            if fm.fileExists(atPath: regrowthURL.path) { try? fm.removeItem(at: regrowthURL) }
            if fm.fileExists(atPath: keyURL.path) { try? fm.removeItem(at: keyURL) }
            return !fm.fileExists(atPath: archiveURL.path)
                && !fm.fileExists(atPath: regrowthURL.path)
                && !fm.fileExists(atPath: keyURL.path)
        }
    }

    /// Commits a scan snapshot + regrowth observation ONLY if `epoch` still matches and consent is enabled.
    /// `onBeforeCommit` allows deterministic concurrency tests to simulate revocation mid-commit.
    public func commitScan(
        epoch: Int,
        sizeIndex: ScanSizeIndex,
        scopeFDA: Bool,
        freeBytes: Int64,
        observedCacheSizes: [String: Int64],
        onBeforeCommit: (() -> Void)? = nil
    ) -> (timeline: StorageTimelineArchive, regrowth: RegrowthArchive, keyData: Data)? {
        serialQueue.sync {
            guard isEpochValidForWrite(epoch) else { return nil }
            onBeforeCommit?()
            // Re-check AFTER `onBeforeCommit` (and before creating key or writing anything!) (`#19`).
            guard isEpochValidForWrite(epoch) else { return nil }
            guard let keyData = StorageTimelineStore.loadOrCreateKey(at: keyURL) else { return nil }

            let volAlias = StorageTimeline.opaqueVolumeAlias(forMountPath: "/", keyData: keyData)
            let daySnap = StorageTimeline.buildSnapshot(
                from: sizeIndex,
                scopeFDA: scopeFDA,
                freeBytes: freeBytes,
                keyData: keyData,
                volumeAlias: volAlias
            )
            let existingTimeline = StorageTimelineStore.loadArchive(from: archiveURL)
            let updatedTimeline = StorageTimeline.appending(daySnap, to: existingTimeline, referenceDate: sizeIndex.date)

            var regrowth = RegrowthStore.load(from: regrowthURL)
            if !observedCacheSizes.isEmpty {
                RegrowthTracker.observeScan(
                    currentSizesByPath: observedCacheSizes,
                    at: sizeIndex.date,
                    scopeFDA: scopeFDA,
                    volumeAlias: volAlias,
                    into: &regrowth,
                    keyData: keyData
                )
            }

            // Final check right before writing to disk.
            guard isEpochValidForWrite(epoch) else { return nil }
            StorageTimelineStore.saveArchive(updatedTimeline, to: archiveURL)
            RegrowthStore.save(regrowth, to: regrowthURL)
            return (updatedTimeline, regrowth, keyData)
        }
    }

    /// Records proven cache cleanups into `RegrowthStore` ONLY if `epoch` still matches and consent is enabled.
    public func commitCacheCleanup(
        epoch: Int,
        entries: [(path: String, cleanedBytes: Int64, remainderBytes: Int64)],
        scopeFDA: Bool,
        at date: Date = Date(),
        onBeforeCommit: (() -> Void)? = nil
    ) -> RegrowthArchive? {
        guard !entries.isEmpty else { return nil }
        return serialQueue.sync {
            guard isEpochValidForWrite(epoch) else { return nil }
            onBeforeCommit?()
            guard isEpochValidForWrite(epoch) else { return nil }
            guard let keyData = StorageTimelineStore.loadOrCreateKey(at: keyURL) else { return nil }
            let volAlias = StorageTimeline.opaqueVolumeAlias(forMountPath: "/", keyData: keyData)
            var archive = RegrowthStore.load(from: regrowthURL)
            RegrowthTracker.recordCleanup(
                entries: entries,
                at: date,
                scopeFDA: scopeFDA,
                volumeAlias: volAlias,
                into: &archive,
                keyData: keyData
            )
            guard isEpochValidForWrite(epoch) else { return nil }
            RegrowthStore.save(archive, to: regrowthURL)
            return archive
        }
    }

    /// Invalidates regrowth episodes for paths restored via Undo (`#27`). Never creates a key if absent.
    public func invalidateUndo(restoredPaths: [String], at date: Date = Date()) -> RegrowthArchive? {
        guard !restoredPaths.isEmpty else { return nil }
        return serialQueue.sync {
            let st = currentState()
            guard st.enabled, let keyData = StorageTimelineStore.loadKeyIfPresent(at: keyURL) else { return nil }
            var archive = RegrowthStore.load(from: regrowthURL)
            guard !archive.records.isEmpty else { return archive }
            RegrowthTracker.invalidateForUndo(restoredPaths: restoredPaths, at: date, into: &archive, keyData: keyData)
            RegrowthStore.save(archive, to: regrowthURL)
            return archive
        }
    }

    private func isEpochValidForWrite(_ epoch: Int) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _consentEnabled && _consentEpoch == epoch
    }
}
