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

/// One daily Storage Replay snapshot recorded after a completed full scan (max 1 per calendar day, up to 30 days).
public struct StorageTimelineSnapshot: Codable, Equatable, Identifiable, Sendable {
    public var id: String { dayKey }
    public let dayKey: String
    public let scanDate: Date
    public let scopeFDA: Bool
    public let freeBytes: Int64
    public let entries: [String: TimelineEntry]

    public init(
        dayKey: String,
        scanDate: Date,
        scopeFDA: Bool,
        freeBytes: Int64,
        entries: [String: TimelineEntry]
    ) {
        self.dayKey = dayKey
        self.scanDate = scanDate
        self.scopeFDA = scopeFDA
        self.freeBytes = freeBytes
        self.entries = entries
    }

    public static func makeDayKey(for date: Date) -> String {
        let cal = Calendar(identifier: .gregorian)
        let comps = cal.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 2026, comps.month ?? 1, comps.day ?? 1)
    }
}

public struct StorageTimelineArchive: Codable, Equatable, Sendable {
    public static let maxSnapshots = 30
    public var snapshots: [StorageTimelineSnapshot]

    public init(snapshots: [StorageTimelineSnapshot] = []) {
        self.snapshots = snapshots
    }
}

/// Local-only HMAC-keyed 30-day Storage Replay engine (`P1.4`).
/// Never writes raw personal paths to disk, guards against FDA scope changes so permission flips
/// never invent fake growth, and cleans up completely (snapshots + HMAC key) without touching Undo.
public enum StorageTimeline {
    public static func opaquePathKey(for path: String, keyData: Data) -> String {
        let std = URL(fileURLWithPath: path).standardizedFileURL.path
        let symKey = SymmetricKey(data: keyData)
        let mac = HMAC<SHA256>.authenticationCode(for: Data(std.utf8), using: symKey)
        return mac.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// Builds a daily snapshot from a `ScanSizeIndex` using the local-only HMAC key.
    public static func buildSnapshot(
        from index: ScanSizeIndex,
        scopeFDA: Bool,
        freeBytes: Int64,
        keyData: Data
    ) -> StorageTimelineSnapshot {
        var entries: [String: TimelineEntry] = [:]
        entries.reserveCapacity(index.sizes.count)
        for (path, bytes) in index.sizes where bytes > 0 {
            let key = opaquePathKey(for: path, keyData: keyData)
            entries[key] = TimelineEntry(opaqueKey: key, allocatedBytes: bytes)
        }
        return StorageTimelineSnapshot(
            dayKey: StorageTimelineSnapshot.makeDayKey(for: index.date),
            scanDate: index.date,
            scopeFDA: scopeFDA,
            freeBytes: freeBytes,
            entries: entries
        )
    }

    /// Inserts or replaces the snapshot for the same calendar day and trims to `maxSnapshots` (30).
    public static func appending(
        _ snapshot: StorageTimelineSnapshot,
        to archive: StorageTimelineArchive
    ) -> StorageTimelineArchive {
        var list = archive.snapshots.filter { $0.dayKey != snapshot.dayKey }
        list.append(snapshot)
        list.sort { $0.dayKey < $1.dayKey }
        if list.count > StorageTimelineArchive.maxSnapshots {
            list = Array(list.suffix(StorageTimelineArchive.maxSnapshots))
        }
        return StorageTimelineArchive(snapshots: list)
    }

    /// Compares a historical baseline snapshot against current live paths in memory.
    /// Returns empty comparisons (and an honest note) whenever `baseline.scopeFDA != currentFDA`
    /// so enabling Full Disk Access is never mistaken for real disk growth.
    public static func compare(
        baseline: StorageTimelineSnapshot,
        currentSizesByPath: [String: Int64],
        currentFDA: Bool,
        keyData: Data
    ) -> (comparisons: [String: DiskSliceComparison], scopeMismatchNote: String?) {
        guard baseline.scopeFDA == currentFDA else {
            return (
                [:],
                "Охват доступа (Full Disk Access) изменился с даты \(baseline.dayKey) — сравнение отключено, чтобы не искажать рост."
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

    public static func loadOrCreateKey(at url: URL = hmacKeyURL) -> Data? {
        if let existing = try? Data(contentsOf: url), existing.count == 32 {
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
    public static func clearAll(archiveURL: URL = archiveURL, keyURL: URL = hmacKeyURL) {
        try? FileManager.default.removeItem(at: archiveURL)
        try? FileManager.default.removeItem(at: keyURL)
    }
}
