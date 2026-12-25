import Foundation
import Darwin

/// One item stored in the private root quarantine (`/Library/Application Support/AppCleanerPro/Quarantine/<batch>/`).
public struct QuarantineItemRecord: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let originalPath: String
    /// Relative path inside quarantine root: `<batch-uuid>/<item-uuid>-<sanitizedName>`.
    public let quarantineRelativePath: String
    public let sizeBytes: Int64
    public let metadata: CapturedFileMetadata
    public var restoredAt: Date?
    public var purgedAt: Date?

    public var isActive: Bool { restoredAt == nil && purgedAt == nil }

    public init(
        id: UUID = UUID(),
        originalPath: String,
        quarantineRelativePath: String,
        sizeBytes: Int64,
        metadata: CapturedFileMetadata,
        restoredAt: Date? = nil,
        purgedAt: Date? = nil
    ) {
        self.id = id
        self.originalPath = originalPath
        self.quarantineRelativePath = quarantineRelativePath
        self.sizeBytes = sizeBytes
        self.metadata = metadata
        self.restoredAt = restoredAt
        self.purgedAt = purgedAt
    }
}

public struct QuarantineBatchRecord: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let createdAt: Date
    public let summary: String
    public let ownerUID: UInt32
    public var items: [QuarantineItemRecord]

    public var activeItems: [QuarantineItemRecord] { items.filter(\.isActive) }
    public var totalActiveBytes: Int64 { activeItems.reduce(0) { $0 + $1.sizeBytes } }

    public init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        summary: String,
        ownerUID: UInt32,
        items: [QuarantineItemRecord]
    ) {
        self.id = id
        self.createdAt = createdAt
        self.summary = summary
        self.ownerUID = ownerUID
        self.items = items
    }
}

/// Versioned, crash-consistent journal of root-quarantined batches.
/// Auto-purge is OFF by default so user data in root quarantine is never silently wiped.
public struct RootQuarantineJournal: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let autoPurgeEnabled: Bool
    public var batches: [QuarantineBatchRecord]

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        autoPurgeEnabled: Bool = false,
        batches: [QuarantineBatchRecord] = []
    ) {
        self.schemaVersion = schemaVersion
        self.autoPurgeEnabled = autoPurgeEnabled
        self.batches = batches
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, autoPurgeEnabled, batches
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        autoPurgeEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoPurgeEnabled) ?? false
        batches = try c.decodeIfPresent([QuarantineBatchRecord].self, forKey: .batches) ?? []
    }
}

public enum QuarantineJournalLoadResult: Equatable, Sendable {
    case empty
    case loaded(RootQuarantineJournal)
    case corrupted(String)
}

public enum RootQuarantineStore {
    public static let journalFilename = "journal.json"
    private static let maxJournalBytes = 8 * 1024 * 1024

    private static func makeEncoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    private static func makeDecoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    /// Reads the journal without following symlinks. Reports `.corrupted` explicitly on damaged JSON.
    public static func load(quarantineRoot: String = AppPaths.quarantineDir) -> QuarantineJournalLoadResult {
        let journalPath = (quarantineRoot as NSString).appendingPathComponent(journalFilename)
        let fd = open(journalPath, O_RDONLY | O_NOFOLLOW)
        if fd < 0 {
            if errno == ENOENT { return .empty }
            return .corrupted("Не удалось открыть журнал карантина (errno=\(errno))")
        }
        defer { close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            return .corrupted("Журнал карантина не является обычным файлом.")
        }
        guard st.st_size > 0, st.st_size <= maxJournalBytes else {
            return .corrupted("Некорректный размер журнала карантина (\(st.st_size) байт).")
        }

        var data = Data()
        var buf = [UInt8](repeating: 0, count: 65_536)
        while true {
            let n = read(fd, &buf, buf.count)
            if n > 0 {
                data.append(contentsOf: buf[0..<n])
                if data.count > maxJournalBytes {
                    return .corrupted("Журнал карантина превышает допустимый размер.")
                }
            } else if n < 0 && errno == EINTR {
                continue
            } else {
                break
            }
        }

        do {
            let decoded = try makeDecoder().decode(RootQuarantineJournal.self, from: data)
            guard decoded.schemaVersion <= RootQuarantineJournal.currentSchemaVersion else {
                return .corrupted("Неподдерживаемая версия схемы журнала: \(decoded.schemaVersion)")
            }
            return .loaded(decoded)
        } catch {
            return .corrupted("Повреждённый JSON журнала карантина: \(error.localizedDescription)")
        }
    }

    /// Crash-consistent atomic save (`O_CREAT | O_EXCL | O_NOFOLLOW` + `fsync` + `renameat` + dir `fsync`).
    public static func save(
        _ journal: RootQuarantineJournal,
        quarantineRoot: String = AppPaths.quarantineDir,
        expectedOwnerUID: UInt32 = 0
    ) throws {
        let dirFD = try DescriptorFileOps.ensureSecureDirectory(
            path: quarantineRoot,
            expectedOwnerUID: expectedOwnerUID,
            mode: 0o755,
            requireStrictOwnerOnFinal: true
        )
        defer { close(dirFD) }

        let data = try makeEncoder().encode(journal)
        try DescriptorFileOps.writeAtomic(data: data, filename: journalFilename, inDirectoryFD: dirFD, mode: 0o644)
    }

    /// Sanitizes an item filename for quarantine storage (single segment, no path separators or `..`).
    public static func safeItemFileName(itemID: UUID, originalName: String) -> String {
        let cleaned = originalName
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\0", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let leaf = (cleaned.isEmpty || cleaned == "." || cleaned == "..") ? "item" : String(cleaned.prefix(80))
        return "\(itemID.uuidString)-\(leaf)"
    }
}

/// Persistent local undo journal for standard user `~/.Trash` batches so `⌘Z` survives app restarts.
public struct PersistedTrashUndoEntry: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let date: Date
    public let summary: String
    public let records: [TrashedFileRecord]

    public var isRestorable: Bool {
        records.contains { rec in
            MetadataHelper.entryExists(atPath: rec.trashedURL.path)
                && !MetadataHelper.entryExists(atPath: rec.originalURL.path)
        }
    }

    public init(id: UUID = UUID(), date: Date = Date(), summary: String, records: [TrashedFileRecord]) {
        self.id = id
        self.date = date
        self.summary = summary
        self.records = records
    }

    public func toTrashBatch() -> TrashBatch {
        TrashBatch(id: id, date: date, summary: summary, records: records)
    }
}

public enum UserUndoJournalStore {
    private static let maxEntries = 20

    private static func makeEncoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    private static func makeDecoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    public static func load(from url: URL = AppPaths.undoJournalURL) -> [PersistedTrashUndoEntry] {
        guard let data = try? Data(contentsOf: url),
              let entries = try? makeDecoder().decode([PersistedTrashUndoEntry].self, from: data) else {
            return []
        }
        return entries.filter(\.isRestorable)
    }

    public static func save(_ entries: [PersistedTrashUndoEntry], to url: URL = AppPaths.undoJournalURL) {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let kept = Array(entries.suffix(maxEntries))
        if let data = try? makeEncoder().encode(kept) {
            try? data.write(to: url, options: .atomic)
            chmod(url.path, 0o600)
        }
    }
}
