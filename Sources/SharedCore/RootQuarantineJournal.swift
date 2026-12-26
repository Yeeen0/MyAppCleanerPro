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
    public static let lockFilename = "journal.lock"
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

    /// Directory holding per-UID `0600` read-only projections so GUI reads ONLY its own UID's quarantine
    /// while authoritative `Quarantine/journal.json` stays `0600 root:wheel` inside `0700` (`#14`).
    public static func perUserViewsDirectory(quarantineRoot: String = AppPaths.quarantineDir) -> String {
        let parent = (quarantineRoot as NSString).deletingLastPathComponent
        return (parent as NSString).appendingPathComponent("QuarantineViews")
    }

    public static func perUserViewPath(uid: UInt32, quarantineRoot: String = AppPaths.quarantineDir) -> String {
        (perUserViewsDirectory(quarantineRoot: quarantineRoot) as NSString).appendingPathComponent("uid-\(uid).json")
    }

    /// Serializes read–modify–write operations across concurrent processes via POSIX `flock(LOCK_EX)` (`#13`).
    public static func withExclusiveLock<T>(
        quarantineRoot: String = AppPaths.quarantineDir,
        expectedOwnerUID: UInt32 = 0,
        _ body: () throws -> T
    ) throws -> T {
        let dirFD = try DescriptorFileOps.ensureSecureDirectory(
            path: quarantineRoot,
            expectedOwnerUID: expectedOwnerUID,
            mode: 0o700,
            requireStrictOwnerOnFinal: true
        )
        defer { close(dirFD) }

        let lockFD = openat(dirFD, lockFilename, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lockFD >= 0 else {
            throw DescriptorError.posixError(operation: "openat(lock)", path: lockFilename, errno: errno)
        }
        defer {
            _ = flock(lockFD, LOCK_UN)
            close(lockFD)
        }
        while flock(lockFD, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            throw DescriptorError.posixError(operation: "flock", path: lockFilename, errno: errno)
        }
        return try body()
    }

    /// Reads the authoritative journal without following symlinks (used by root helper & tests).
    public static func load(quarantineRoot: String = AppPaths.quarantineDir) -> QuarantineJournalLoadResult {
        let journalPath = (quarantineRoot as NSString).appendingPathComponent(journalFilename)
        return loadJournalFile(atPath: journalPath)
    }

    /// Reads ONLY the calling user's private `0600` quarantine projection (`#14`), falling back to `load()` only
    /// when running as the quarantine owner (e.g. root or unit test sandbox).
    public static func loadForCurrentUser(quarantineRoot: String = AppPaths.quarantineDir) -> QuarantineJournalLoadResult {
        let uid = getuid()
        let viewPath = perUserViewPath(uid: uid, quarantineRoot: quarantineRoot)
        let viewResult = loadJournalFile(atPath: viewPath)
        switch viewResult {
        case .loaded(let j):
            return .loaded(RootQuarantineJournal(
                schemaVersion: j.schemaVersion,
                autoPurgeEnabled: j.autoPurgeEnabled,
                batches: j.batches.filter { $0.ownerUID == uid }
            ))
        case .corrupted(let reason):
            return .corrupted(reason)
        case .empty:
            // Fallback for existing pre-4.0.0 journals or same-UID test sandboxes (returns .empty on EACCES!).
            let direct = load(quarantineRoot: quarantineRoot)
            if case .loaded(let j) = direct {
                return .loaded(RootQuarantineJournal(
                    schemaVersion: j.schemaVersion,
                    autoPurgeEnabled: j.autoPurgeEnabled,
                    batches: j.batches.filter { $0.ownerUID == uid }
                ))
            }
            return .empty
        }
    }

    private static func loadJournalFile(atPath path: String) -> QuarantineJournalLoadResult {
        let fd = open(path, O_RDONLY | O_NOFOLLOW)
        if fd < 0 {
            if errno == ENOENT || errno == EACCES || errno == EPERM { return .empty }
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

    /// Crash-consistent atomic save (`0700` dir, `0600` authoritative root journal, plus private `0600 <uid>:wheel`
    /// per-UID views in `0711` `QuarantineViews/` so no local user can read another user's quarantine paths, `#14`).
    public static func save(
        _ journal: RootQuarantineJournal,
        quarantineRoot: String = AppPaths.quarantineDir,
        expectedOwnerUID: UInt32 = 0
    ) throws {
        let dirFD = try DescriptorFileOps.ensureSecureDirectory(
            path: quarantineRoot,
            expectedOwnerUID: expectedOwnerUID,
            mode: 0o700,
            requireStrictOwnerOnFinal: true
        )
        defer { close(dirFD) }
        // Tighten any legacy 0755 quarantine root directory to 0700 immediately.
        _ = fchmod(dirFD, 0o700)

        let data = try makeEncoder().encode(journal)
        try DescriptorFileOps.writeAtomic(data: data, filename: journalFilename, inDirectoryFD: dirFD, mode: 0o600)
        if geteuid() == 0 {
            _ = fchownat(dirFD, journalFilename, 0, 0, AT_SYMLINK_NOFOLLOW)
        }

        // Publish per-UID private `0600` projections so non-root GUI reads ONLY its own batches.
        let viewsDir = perUserViewsDirectory(quarantineRoot: quarantineRoot)
        if let viewsFD = try? DescriptorFileOps.ensureSecureDirectory(
            path: viewsDir,
            expectedOwnerUID: expectedOwnerUID,
            mode: 0o711,
            requireStrictOwnerOnFinal: true
        ) {
            defer { close(viewsFD) }
            let owners = Set(journal.batches.map(\.ownerUID))
            for ownerUID in owners {
                let filtered = RootQuarantineJournal(
                    schemaVersion: journal.schemaVersion,
                    autoPurgeEnabled: journal.autoPurgeEnabled,
                    batches: journal.batches.filter { $0.ownerUID == ownerUID }
                )
                if let viewData = try? makeEncoder().encode(filtered) {
                    let fname = "uid-\(ownerUID).json"
                    try? DescriptorFileOps.writeAtomic(data: viewData, filename: fname, inDirectoryFD: viewsFD, mode: 0o600)
                    if geteuid() == 0 {
                        _ = fchownat(viewsFD, fname, ownerUID, 0, AT_SYMLINK_NOFOLLOW)
                    }
                    _ = fchmodat(viewsFD, fname, 0o600, AT_SYMLINK_NOFOLLOW)
                }
            }
        }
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

/// Persistent composite undo journal entry linking one logical `planID` / `undoID` to BOTH
/// user `~/.Trash` records AND optional root `quarantineBatchID` so mixed Trash+Quarantine Undo survives restarts (`#11`).
public struct PersistedTrashUndoEntry: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let planID: UUID?
    public let date: Date
    public let summary: String
    public let records: [TrashedFileRecord]
    public let quarantineBatchID: UUID?

    public var isTrashRestorable: Bool {
        records.contains { rec in
            MetadataHelper.entryExists(atPath: rec.trashedURL.path)
                && !MetadataHelper.entryExists(atPath: rec.originalURL.path)
        }
    }

    public var isRestorable: Bool {
        isTrashRestorable || quarantineBatchID != nil
    }

    public init(
        id: UUID = UUID(),
        planID: UUID? = nil,
        date: Date = Date(),
        summary: String,
        records: [TrashedFileRecord],
        quarantineBatchID: UUID? = nil
    ) {
        self.id = id
        self.planID = planID
        self.date = date
        self.summary = summary
        self.records = records
        self.quarantineBatchID = quarantineBatchID
    }

    private enum CodingKeys: String, CodingKey {
        case id, planID, date, summary, records, quarantineBatchID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        planID = try c.decodeIfPresent(UUID.self, forKey: .planID)
        date = try c.decode(Date.self, forKey: .date)
        summary = try c.decode(String.self, forKey: .summary)
        records = try c.decodeIfPresent([TrashedFileRecord].self, forKey: .records) ?? []
        quarantineBatchID = try c.decodeIfPresent(UUID.self, forKey: .quarantineBatchID)
    }

    public func toTrashBatch() -> TrashBatch? {
        guard !records.isEmpty else { return nil }
        return TrashBatch(id: id, date: date, summary: summary, records: records)
    }
}

/// Serialized, monotonic-version writer for the local composite Undo journal (`#11`, `#25`).
public enum UserUndoJournalStore {
    private static let maxEntries = 20
    private static let serialQueue = DispatchQueue(label: "com.appcleanerpro.undo-journal", qos: .utility)
    private static let versionLock = NSLock()
    private static var latestVersion: Int = 0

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
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return [] }
        do {
            let entries = try makeDecoder().decode([PersistedTrashUndoEntry].self, from: data)
            return entries.filter(\.isRestorable)
        } catch {
            // Preserve damaged journal for manual inspection instead of silently wiping (`#25`).
            let backup = url.appendingPathExtension("corrupted-\(Int(Date().timeIntervalSince1970))")
            try? FileManager.default.copyItem(at: url, to: backup)
            return []
        }
    }

    /// Synchronous atomic write with `0700`/`0600` permissions (used in tests and serialized writer).
    public static func save(_ entries: [PersistedTrashUndoEntry], to url: URL = AppPaths.undoJournalURL) {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        chmod(dir.path, 0o700)
        let kept = Array(entries.suffix(maxEntries))
        if let data = try? makeEncoder().encode(kept) {
            try? data.write(to: url, options: .atomic)
            chmod(url.path, 0o600)
        }
    }

    /// Enqueues a serialized write with monotonic sequence checking so an older snapshot can NEVER overwrite a newer one (`#25`).
    public static func saveSerialized(_ entries: [PersistedTrashUndoEntry], to url: URL = AppPaths.undoJournalURL) {
        versionLock.lock()
        latestVersion += 1
        let myVersion = latestVersion
        versionLock.unlock()

        serialQueue.async {
            versionLock.lock()
            let isCurrent = (myVersion == latestVersion)
            versionLock.unlock()
            guard isCurrent else { return }
            save(entries, to: url)
        }
    }
}
