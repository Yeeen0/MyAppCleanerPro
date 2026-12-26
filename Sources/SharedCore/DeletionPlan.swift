import Foundation
import Darwin

/// How AppCleaner Pro established that a file belongs to an application or deletion batch.
public enum DeletionProvenance: Codable, Hashable, Sendable {
    case proven(String)
    case nameHeuristic(String)
    /// Loaded from an older scan snapshot that lacked provenance metadata; never auto-selected or treated as proven.
    case unknownLegacy(String)

    public var isProven: Bool {
        if case .proven = self { return true }
        return false
    }

    public var isUnknownLegacy: Bool {
        if case .unknownLegacy = self { return true }
        return false
    }

    public var isHeuristic: Bool {
        if case .nameHeuristic = self { return true }
        return false
    }

    public var isUnverified: Bool { !isProven }

    public var detail: String {
        switch self {
        case .proven(let text), .nameHeuristic(let text), .unknownLegacy(let text):
            return text
        }
    }

    public var badgeText: String {
        switch self {
        case .proven: return "Подтверждено"
        case .nameHeuristic: return "Догадка по имени"
        case .unknownLegacy: return "Нужен новый скан"
        }
    }
}

/// Risk level of deleting an item, used both for auto-selection policy and Trust Preview.
public enum DeletionRiskCategory: String, Codable, Hashable, Sendable {
    case cacheOrLog = "Кэши и логи"
    case appData = "Данные и настройки"
    case userProjectOrLibrary = "Проекты и медиатеки"
    case appBundle = "Само приложение"
    case launchOrSystemItem = "Автозапуск и плагины"
    case userFile = "Личный файл"

    public var isUserProjectOrLibrary: Bool {
        self == .userProjectOrLibrary
    }

    public static func defaultFor(kind: RelatedFileKind) -> DeletionRiskCategory {
        switch kind {
        case .appBundle:
            return .appBundle
        case .cache, .logs, .savedState, .httpStorage, .recentDocuments:
            return .cacheOrLog
        case .launchAgent, .launchDaemon, .privilegedHelper, .plugin, .widget, .receipt:
            return .launchOrSystemItem
        case .appSupport, .container, .groupContainer, .preferences, .syncedPreferences, .webKit, .cookies, .applicationScripts, .other:
            return .appData
        }
    }
}

/// Strict separation of deletion execution modes. Never conflated inside one batch.
public enum DeletionMode: String, Codable, Hashable, Sendable {
    case trash
    case rootQuarantine
    case permanentDelete

    public var isReversible: Bool {
        self != .permanentDelete
    }

    public var title: String {
        switch self {
        case .trash: return "В Корзину macOS"
        case .rootQuarantine: return "В системный карантин (root)"
        case .permanentDelete: return "Удалить навсегда (минуя Корзину)"
        }
    }
}

public enum DeletionPrivilege: String, Codable, Hashable, Sendable {
    case standard = "Обычные права"
    case fullDiskAccess = "Доступ к диску (FDA)"
    case administrator = "Права администратора"
}

/// Captured on-disk object identity bound at preview/plan construction (`#08`),
/// verified again immediately before Trash/Quarantine/Permanent deletion so a swapped file or directory is rejected.
public struct TargetFileIdentity: Codable, Hashable, Sendable {
    public let deviceID: Int64
    public let fileID: UInt64
    public let fileModeType: UInt16
    public let volumeUUID: String?

    public init(deviceID: Int64, fileID: UInt64, fileModeType: UInt16, volumeUUID: String? = nil) {
        self.deviceID = deviceID
        self.fileID = fileID
        self.fileModeType = fileModeType
        self.volumeUUID = volumeUUID
    }

    /// Captures the exact identity of the leaf object at `url` WITHOUT following a leaf symlink (`lstat`).
    public static func capture(at url: URL) -> TargetFileIdentity? {
        let std = url.standardizedFileURL.path
        var st = stat()
        guard lstat(std, &st) == 0 else { return nil }
        let volUUID = try? url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
        return TargetFileIdentity(
            deviceID: Int64(st.st_dev),
            fileID: UInt64(st.st_ino),
            fileModeType: UInt16(st.st_mode & S_IFMT),
            volumeUUID: volUUID
        )
    }

    /// Verifies that a live `stat` structure (obtained via `lstat` or `fstatat(..., AT_SYMLINK_NOFOLLOW)`)
    /// matches this captured preview identity.
    public func matches(_ st: stat) -> Bool {
        Int64(st.st_dev) == deviceID
            && UInt64(st.st_ino) == fileID
            && UInt16(st.st_mode & S_IFMT) == fileModeType
    }
}

/// Filesystem-accurate hierarchy resolution respecting APFS case sensitivity and ancestor symlinks
/// WITHOUT dereferencing a leaf symlink target (`#07`).
public enum FileHierarchyResolver {
    public struct ResolvedPath: Equatable, Sendable {
        public let canonicalPath: String
        public let isCaseSensitiveVolume: Bool
        public let hasSymlinkInAncestors: Bool
        public let isLeafSymlink: Bool
        public let identity: FileInodeKey?
        public let ancestorInodes: Set<FileInodeKey>
    }

    /// Resolves `rawPath` using kernel `O_SYMLINK` + `F_GETPATH` (which canonicalizes all ancestor symlinks AND
    /// on-disk case on case-insensitive APFS without following a leaf symlink), plus collects `(dev, ino)` of all
    /// existing ancestors so containment checks cannot be bypassed by case variation or parent symlinks.
    public static func resolve(_ rawPath: String) -> ResolvedPath {
        let trimmed = stripTrailingSlashes(URL(fileURLWithPath: rawPath).standardizedFileURL.path)

        // Check whether any ancestor component in `rawPath` is a symlink (without following leaf).
        let hasAncestorSymlink = detectSymlinkInAncestors(trimmed)

        var st = stat()
        let leafExists = (lstat(trimmed, &st) == 0)
        let isLeafSymlink = leafExists && ((st.st_mode & S_IFMT) == S_IFLNK)
        let leafIdentity = leafExists ? FileInodeKey(device: Int64(st.st_dev), inode: UInt64(st.st_ino)) : nil

        let canonical: String
        let caseSensitive: Bool

        if let exact = kernelCanonicalPathNoFollow(trimmed) {
            canonical = stripTrailingSlashes(exact)
            caseSensitive = volumeIsCaseSensitive(atPath: canonical)
        } else {
            // Walk upward until an existing ancestor is found, canonicalize it, and append non-existent tail.
            var cursor = trimmed
            var missingTail: [String] = []
            while cursor != "/" && !cursor.isEmpty {
                if let resolvedBase = kernelCanonicalPathNoFollow(cursor) {
                    let base = stripTrailingSlashes(resolvedBase)
                    caseSensitive = volumeIsCaseSensitive(atPath: base)
                    let joined = missingTail.reversed().reduce(base) { acc, comp in
                        acc == "/" ? "/\(comp)" : "\(acc)/\(comp)"
                    }
                    canonical = stripTrailingSlashes(joined)
                    let ancestors = collectAncestorInodes(startingAt: base, includeStart: true)
                    return ResolvedPath(
                        canonicalPath: canonical,
                        isCaseSensitiveVolume: caseSensitive,
                        hasSymlinkInAncestors: hasAncestorSymlink,
                        isLeafSymlink: isLeafSymlink,
                        identity: leafIdentity,
                        ancestorInodes: ancestors
                    )
                }
                let u = URL(fileURLWithPath: cursor)
                missingTail.append(u.lastPathComponent)
                let parent = stripTrailingSlashes(u.deletingLastPathComponent().path)
                if parent == cursor { break }
                cursor = parent
            }
            canonical = trimmed
            caseSensitive = volumeIsCaseSensitive(atPath: "/")
        }

        let ancestors = collectAncestorInodes(startingAt: canonical, includeStart: true)
        return ResolvedPath(
            canonicalPath: canonical,
            isCaseSensitiveVolume: caseSensitive,
            hasSymlinkInAncestors: hasAncestorSymlink,
            isLeafSymlink: isLeafSymlink,
            identity: leafIdentity,
            ancestorInodes: ancestors
        )
    }

    /// True if `candidate` equals or contains `descendant` on the real filesystem hierarchy,
    /// respecting volume case-sensitivity and resolving ancestor symlinks without following a leaf symlink candidate.
    public static func containsOrEquals(candidate: ResolvedPath, descendant: ResolvedPath) -> Bool {
        // A leaf symlink candidate only unlinks the symlink entry itself, never the target directory's contents —
        // unless the guarded path is the symlink itself.
        if candidate.isLeafSymlink {
            if let cID = candidate.identity, let dID = descendant.identity, cID == dID {
                return true
            }
            return pathsEqual(candidate.canonicalPath, descendant.canonicalPath, caseSensitive: candidate.isCaseSensitiveVolume && descendant.isCaseSensitiveVolume)
        }

        // 1. Inode containment: if candidate's inode appears anywhere in descendant's real ancestor chain,
        //    then candidate IS descendant or an ancestor of descendant regardless of case or symlinks!
        if let cID = candidate.identity, descendant.ancestorInodes.contains(cID) {
            return true
        }

        // 2. Canonical path containment (handles non-existent/synthetic paths too).
        let caseSensitive = candidate.isCaseSensitiveVolume && descendant.isCaseSensitiveVolume
        let cNorm = caseSensitive ? candidate.canonicalPath : candidate.canonicalPath.lowercased()
        let dNorm = caseSensitive ? descendant.canonicalPath : descendant.canonicalPath.lowercased()
        if dNorm == cNorm { return true }
        let prefix = cNorm == "/" ? "/" : cNorm + "/"
        return dNorm.hasPrefix(prefix)
    }

    private static func pathsEqual(_ a: String, _ b: String, caseSensitive: Bool) -> Bool {
        caseSensitive ? (a == b) : (a.lowercased() == b.lowercased())
    }

    private static func stripTrailingSlashes(_ path: String) -> String {
        var s = path
        while s.count > 1 && s.hasSuffix("/") { s.removeLast() }
        return s
    }

    /// Uses Darwin `open(..., O_RDONLY | O_SYMLINK)` + `fcntl(fd, F_GETPATH)` to obtain the exact kernel path
    /// (ancestor symlinks resolved, APFS canonical casing resolved, leaf symlink NOT followed).
    private static func kernelCanonicalPathNoFollow(_ path: String) -> String? {
        let fd = open(path, O_RDONLY | O_SYMLINK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &buf) == 0 else { return nil }
        let len = strnlen(buf, buf.count)
        let bytes = buf.prefix(len).map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func detectSymlinkInAncestors(_ path: String) -> Bool {
        guard path.hasPrefix("/") else { return false }
        let comps = path.split(separator: "/")
        guard comps.count >= 2 else { return false }
        var current = ""
        // Stop BEFORE the leaf component (`comps.dropLast()`).
        for comp in comps.dropLast() {
            current += "/\(comp)"
            var st = stat()
            if lstat(current, &st) == 0, (st.st_mode & S_IFMT) == S_IFLNK {
                // macOS standard top-level firmlink/symlinks (`/var` -> `/private/var`, `/tmp` -> `/private/tmp`, `/etc` -> `/private/etc`)
                // are OS layout aliases, not attacker-planted symlinks.
                if current == "/var" || current == "/tmp" || current == "/etc" {
                    continue
                }
                return true
            }
        }
        return false
    }

    private static func collectAncestorInodes(startingAt path: String, includeStart: Bool) -> Set<FileInodeKey> {
        var out = Set<FileInodeKey>()
        var cursor = stripTrailingSlashes(path)
        var first = true
        while !cursor.isEmpty {
            if includeStart || !first {
                var st = stat()
                if lstat(cursor, &st) == 0 {
                    out.insert(FileInodeKey(device: Int64(st.st_dev), inode: UInt64(st.st_ino)))
                }
            }
            first = false
            if cursor == "/" { break }
            let parent = stripTrailingSlashes(URL(fileURLWithPath: cursor).deletingLastPathComponent().path)
            if parent == cursor { break }
            cursor = parent
        }
        return out
    }

    private static func volumeIsCaseSensitive(atPath path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        if let vals = try? url.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]),
           let cs = vals.volumeSupportsCaseSensitiveNames {
            return cs
        }
        // Conservative default on macOS APFS: assume case-insensitive if unknown so guards cannot be bypassed by case.
        return false
    }
}

public struct DeletionPlanItem: Identifiable, Hashable, Codable, Sendable {
    public var id: String { url.standardizedFileURL.path }
    public let url: URL
    public let title: String
    public let kindLabel: String
    public let volumePath: String
    public let provenance: DeletionProvenance
    public let riskCategory: DeletionRiskCategory
    public let mode: DeletionMode
    public let isReversible: Bool
    public let requiredPrivilege: DeletionPrivilege
    public let sizeBytes: Int64
    public let logicalBytes: Int64?
    public let isProtected: Bool
    public let reason: String
    /// Captured on-disk `(dev, ino, type, volumeUUID)` identity at plan construction (`#08`).
    public let expectedIdentity: TargetFileIdentity?

    public init(
        url: URL,
        title: String? = nil,
        kindLabel: String,
        volumePath: String? = nil,
        provenance: DeletionProvenance,
        riskCategory: DeletionRiskCategory,
        mode: DeletionMode,
        requiredPrivilege: DeletionPrivilege? = nil,
        sizeBytes: Int64,
        logicalBytes: Int64? = nil,
        isProtected: Bool = false,
        reason: String = "",
        expectedIdentity: TargetFileIdentity? = nil
    ) {
        self.url = url
        self.title = title ?? url.lastPathComponent
        self.kindLabel = kindLabel
        self.volumePath = volumePath ?? Self.detectVolumePath(for: url)
        self.provenance = provenance
        self.riskCategory = riskCategory
        self.mode = mode
        self.isReversible = mode.isReversible
        self.requiredPrivilege = requiredPrivilege ?? Self.estimatePrivilege(for: url)
        self.sizeBytes = sizeBytes
        self.logicalBytes = logicalBytes
        self.isProtected = isProtected
        self.reason = reason
        self.expectedIdentity = expectedIdentity ?? TargetFileIdentity.capture(at: url)
    }

    public static func detectVolumePath(for url: URL) -> String {
        if let volume = try? url.resourceValues(forKeys: [.volumeURLKey]).volume?.standardizedFileURL.path,
           !volume.isEmpty {
            return volume
        }
        let std = url.standardizedFileURL.path
        if std.hasPrefix("/Volumes/") {
            let comps = std.split(separator: "/")
            if comps.count >= 2 { return "/Volumes/\(comps[1])" }
        }
        return "/"
    }

    public static func estimatePrivilege(for url: URL) -> DeletionPrivilege {
        let std = url.standardizedFileURL.path
        if CleanupService.isManagedSandboxContainer(url) {
            return .fullDiskAccess
        }
        if std.hasPrefix("/Library/") || std.hasPrefix("/private/var/db/receipts/") {
            return .administrator
        }
        let fm = FileManager.default
        let parent = url.deletingLastPathComponent().path
        if fm.fileExists(atPath: std), !fm.isDeletableFile(atPath: std), !fm.isWritableFile(atPath: parent) {
            return .administrator
        }
        return .standard
    }
}

/// Record of a candidate path blocked because it contains a protected/unselected/shared descendant
/// or is itself shared with another live application or an ambiguous symlinked path.
public struct DeletionPlanBlockedItem: Identifiable, Hashable, Codable, Sendable {
    public var id: String { url.standardizedFileURL.path }
    public let url: URL
    public let blockingDescendantPath: String
    public let reason: String

    public init(url: URL, blockingDescendantPath: String, reason: String) {
        self.url = url
        self.blockingDescendantPath = blockingDescendantPath
        self.reason = reason
    }
}

/// Immutable snapshot of a deletion operation built BEFORE user confirmation.
/// Execution pipelines run strictly this snapshot and never recompute targets after confirmation.
public struct DeletionPlan: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let createdAt: Date
    public let summary: String
    public let mode: DeletionMode
    public let quitRunning: Bool
    public let items: [DeletionPlanItem]
    public let blockedConflicts: [DeletionPlanBlockedItem]

    public var totalBytes: Int64 { items.reduce(0) { $0 + $1.sizeBytes } }
    public var isEmpty: Bool { items.isEmpty }
    public var isReversible: Bool { mode.isReversible }
    public var userProjectItems: [DeletionPlanItem] { items.filter { $0.riskCategory.isUserProjectOrLibrary } }
    public var heuristicItems: [DeletionPlanItem] { items.filter { $0.provenance.isUnverified } }
    public var hasUserProjects: Bool { !userProjectItems.isEmpty }
    public var hasNameHeuristics: Bool { !heuristicItems.isEmpty }
    public var hasBlockedConflicts: Bool { !blockedConflicts.isEmpty }
    public var requiresAdmin: Bool { items.contains { $0.requiredPrivilege == .administrator } }
    public var requiresFDA: Bool { items.contains { $0.requiredPrivilege == .fullDiskAccess } }

    public init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        summary: String,
        mode: DeletionMode,
        quitRunning: Bool = true,
        items: [DeletionPlanItem],
        guardedDescendantPaths: [String] = [],
        additionalBlocked: [DeletionPlanBlockedItem] = []
    ) {
        self.id = id
        self.createdAt = createdAt
        self.summary = summary
        self.mode = mode
        self.quitRunning = quitRunning
        var preBlocked = additionalBlocked
        var safeCandidates: [DeletionPlanItem] = []
        for candidate in items {
            if candidate.isProtected || VerdictEngine.isHardCriticalPath(candidate.url.path) {
                continue
            }
            if candidate.provenance.isUnknownLegacy {
                preBlocked.append(DeletionPlanBlockedItem(
                    url: candidate.url,
                    blockingDescendantPath: candidate.url.standardizedFileURL.path,
                    reason: "Запись из старого скана без доказательства связи — выполните новое сканирование."
                ))
                continue
            }
            let resolved = FileHierarchyResolver.resolve(candidate.url.path)
            if resolved.hasSymlinkInAncestors {
                preBlocked.append(DeletionPlanBlockedItem(
                    url: candidate.url,
                    blockingDescendantPath: candidate.url.standardizedFileURL.path,
                    reason: "Путь проходит через символическую ссылку в родительском каталоге — удаление заблокировано из соображений безопасности."
                ))
                continue
            }
            safeCandidates.append(candidate)
        }
        let (allowed, guardBlocked) = Self.filterGuardedAncestors(safeCandidates, guardedPaths: guardedDescendantPaths)
        self.items = Self.deduplicate(allowed)
        self.blockedConflicts = preBlocked + guardBlocked
    }

    private static func filterGuardedAncestors(
        _ candidates: [DeletionPlanItem],
        guardedPaths: [String]
    ) -> (allowed: [DeletionPlanItem], blocked: [DeletionPlanBlockedItem]) {
        guard !guardedPaths.isEmpty else { return (candidates, []) }
        let resolvedGuards = guardedPaths.map { ($0, FileHierarchyResolver.resolve($0)) }
        var allowed: [DeletionPlanItem] = []
        var blocked: [DeletionPlanBlockedItem] = []

        for item in candidates {
            let resolvedCandidate = FileHierarchyResolver.resolve(item.url.path)
            if let conflicting = resolvedGuards.first(where: { FileHierarchyResolver.containsOrEquals(candidate: resolvedCandidate, descendant: $0.1) }) {
                let leaf = URL(fileURLWithPath: conflicting.0).lastPathComponent
                blocked.append(DeletionPlanBlockedItem(
                    url: item.url,
                    blockingDescendantPath: conflicting.1.canonicalPath,
                    reason: "Папка содержит защищённый, общий или неотмеченный объект «\(leaf)» — уточните выбор внутри папки."
                ))
            } else {
                allowed.append(item)
            }
        }
        return (allowed, blocked)
    }

    /// Computes EVERY path belonging to `app` that MUST NOT be swallowed by a selected parent folder:
    /// - protected / SIP paths,
    /// - shared multi-owner containers / groups,
    /// - legacy unverified items,
    /// - ANY file NOT included in `includedPaths` (e.g., unchecked items or non-cache files during cache-only cleanup!).
    private static func guardedPaths(
        for app: InstalledAppItem,
        includedPaths: Set<String>,
        sharedPaths: Set<String>
    ) -> [String] {
        app.relatedFiles.compactMap { file in
            let std = file.url.standardizedFileURL.path
            if file.isProtected
                || VerdictEngine.isHardCriticalPath(std)
                || sharedPaths.contains(std)
                || !file.sharedOtherOwners.isEmpty
                || file.provenance.isUnknownLegacy
                || !includedPaths.contains(std) {
                return std
            }
            return nil
        }
    }

    public var deletionTargets: [DeletionJob.Target] {
        items.map { (url: $0.url, sizeBytes: $0.sizeBytes, isProtected: $0.isProtected) }
    }

    public func toJob(helperPath: String?) -> DeletionJob {
        DeletionJob(
            targets: deletionTargets,
            permanent: mode == .permanentDelete,
            quitRunning: quitRunning,
            summary: summary,
            helperPath: helperPath,
            plan: self
        )
    }

    private static func deduplicate(_ raw: [DeletionPlanItem]) -> [DeletionPlanItem] {
        let withResolved = raw.map { ($0, FileHierarchyResolver.resolve($0.url.path)) }
            .sorted { $0.1.canonicalPath.count < $1.1.canonicalPath.count }
        var kept: [(DeletionPlanItem, FileHierarchyResolver.ResolvedPath)] = []
        for entry in withResolved {
            let isCovered = kept.contains { FileHierarchyResolver.containsOrEquals(candidate: $0.1, descendant: entry.1) }
            if !isCovered {
                kept.append(entry)
            }
        }
        return kept.map(\.0)
    }

    // MARK: - Canonical Plan Builders

    public static func forAppSelectedFiles(
        _ app: InstalledAppItem,
        mode: DeletionMode,
        summary: String? = nil,
        dependencyIndex: AppDependencyIndex? = nil,
        alsoRemovingBundlePaths: Set<String> = []
    ) -> DeletionPlan {
        var items: [DeletionPlanItem] = []
        var sharedBlocked: [DeletionPlanBlockedItem] = []
        var sharedPaths = Set<String>()

        for file in app.relatedFiles {
            let std = file.url.standardizedFileURL.path
            let otherOwners: [String] = {
                if let dependencyIndex {
                    return dependencyIndex.otherOwnerNames(for: file, of: app, alsoRemovingBundlePaths: alsoRemovingBundlePaths)
                }
                return file.sharedOtherOwners
            }()
            if !otherOwners.isEmpty {
                sharedPaths.insert(std)
                if file.isSelected {
                    sharedBlocked.append(DeletionPlanBlockedItem(
                        url: file.url,
                        blockingDescendantPath: std,
                        reason: "Общий контейнер нужен другим программам: \(otherOwners.joined(separator: ", "))."
                    ))
                }
                continue
            }
            guard file.isSelected && !file.isProtected && !VerdictEngine.isHardCriticalPath(std) else { continue }
            items.append(DeletionPlanItem(
                url: file.url,
                kindLabel: file.kind.rawValue,
                provenance: file.provenance,
                riskCategory: file.riskCategory,
                mode: mode,
                sizeBytes: file.sizeBytes,
                isProtected: file.isProtected,
                reason: file.provenance.detail
            ))
        }

        let includedSet = Set(items.map { $0.url.standardizedFileURL.path })
        let defaultPrefix = mode == .permanentDelete
            ? "Удаление навсегда"
            : (app.isAlreadyInTrash ? "SmartDelete: хвосты" : "Удаление")
        return DeletionPlan(
            summary: summary ?? "\(defaultPrefix): \(app.name)",
            mode: mode,
            quitRunning: true,
            items: items,
            guardedDescendantPaths: guardedPaths(for: app, includedPaths: includedSet, sharedPaths: sharedPaths),
            additionalBlocked: sharedBlocked
        )
    }

    /// Resets an app to factory state while strictly honoring `isSelected`, excluding the `.app` bundle,
    /// and blocking shared containers or unselected user libraries.
    public static func forAppReset(
        _ app: InstalledAppItem,
        dependencyIndex: AppDependencyIndex? = nil
    ) -> DeletionPlan {
        var items: [DeletionPlanItem] = []
        var sharedBlocked: [DeletionPlanBlockedItem] = []
        var sharedPaths = Set<String>()

        for file in app.relatedFiles {
            let std = file.url.standardizedFileURL.path
            let otherOwners: [String] = {
                if let dependencyIndex {
                    return dependencyIndex.otherOwnerNames(for: file, of: app)
                }
                return file.sharedOtherOwners
            }()
            if !otherOwners.isEmpty {
                sharedPaths.insert(std)
                if file.isSelected && file.kind != .appBundle {
                    sharedBlocked.append(DeletionPlanBlockedItem(
                        url: file.url,
                        blockingDescendantPath: std,
                        reason: "Общий контейнер нужен другим программам: \(otherOwners.joined(separator: ", "))."
                    ))
                }
                continue
            }
            guard file.kind != .appBundle && file.isSelected && !file.isProtected && !VerdictEngine.isHardCriticalPath(std) else { continue }
            items.append(DeletionPlanItem(
                url: file.url,
                kindLabel: file.kind.rawValue,
                provenance: file.provenance,
                riskCategory: file.riskCategory,
                mode: .trash,
                sizeBytes: file.sizeBytes,
                isProtected: file.isProtected,
                reason: file.provenance.detail
            ))
        }
        let includedSet = Set(items.map { $0.url.standardizedFileURL.path })
        return DeletionPlan(
            summary: "Сброс приложения: \(app.name)",
            mode: .trash,
            quitRunning: true,
            items: items,
            guardedDescendantPaths: guardedPaths(for: app, includedPaths: includedSet, sharedPaths: sharedPaths),
            additionalBlocked: sharedBlocked
        )
    }

    public static func forAppCacheOnly(
        _ app: InstalledAppItem,
        dependencyIndex: AppDependencyIndex? = nil
    ) -> DeletionPlan {
        var items: [DeletionPlanItem] = []
        var sharedPaths = Set<String>()

        for file in app.relatedFiles {
            let std = file.url.standardizedFileURL.path
            let otherOwners: [String] = {
                if let dependencyIndex {
                    return dependencyIndex.otherOwnerNames(for: file, of: app)
                }
                return file.sharedOtherOwners
            }()
            if !otherOwners.isEmpty {
                sharedPaths.insert(std)
                continue
            }
            guard file.kind.isCacheLike
                && file.provenance.isProven
                && !file.isProtected
                && !file.riskCategory.isUserProjectOrLibrary
                && !VerdictEngine.isHardCriticalPath(std) else { continue }
            items.append(DeletionPlanItem(
                url: file.url,
                kindLabel: file.kind.rawValue,
                provenance: file.provenance,
                riskCategory: .cacheOrLog,
                mode: .trash,
                sizeBytes: file.sizeBytes,
                isProtected: file.isProtected,
                reason: file.provenance.detail
            ))
        }
        let includedSet = Set(items.map { $0.url.standardizedFileURL.path })
        return DeletionPlan(
            summary: "Очистка кэша: \(app.name)",
            mode: .trash,
            quitRunning: false,
            items: items,
            guardedDescendantPaths: guardedPaths(for: app, includedPaths: includedSet, sharedPaths: sharedPaths)
        )
    }

    /// Files eligible to be queued when adding an app to Absolute Deleter:
    /// honors `isSelected`, excludes shared multi-owner containers & legacy unverified files,
    /// while still allowing the `.app` bundle itself for user-locked or advisory-protected non-SIP apps.
    public static func absoluteQueueFiles(
        for app: InstalledAppItem,
        dependencyIndex: AppDependencyIndex? = nil
    ) -> (included: [RelatedFileItem], rejectedSIP: [String]) {
        var included: [RelatedFileItem] = []
        var rejected: [String] = []
        for file in app.relatedFiles {
            let std = file.url.standardizedFileURL.path
            if VerdictEngine.isHardCriticalPath(std) {
                rejected.append(file.url.lastPathComponent)
                continue
            }
            if file.provenance.isUnknownLegacy { continue }
            let otherOwners: [String] = {
                if let dependencyIndex {
                    return dependencyIndex.otherOwnerNames(for: file, of: app)
                }
                return file.sharedOtherOwners
            }()
            if !otherOwners.isEmpty { continue }
            if file.isSelected || (file.kind == .appBundle && !file.isProtected) {
                included.append(file)
            }
        }
        return (included, rejected)
    }

    public static func forClutterItems(
        _ items: [ClutterItem],
        summary: String,
        mode: DeletionMode = .trash,
        guardedDescendantPaths: [String] = []
    ) -> DeletionPlan {
        let planItems = items
            .filter { !$0.isProtected && !$0.isOriginalCopy && !VerdictEngine.isHardCriticalPath($0.url.path) }
            .map { item in
                let risk: DeletionRiskCategory = switch item.section {
                case .cachesAndDev: .cacheOrLog
                case .launchItems, .pluginsAndWidgets: .launchOrSystemItem
                case .largeFiles, .duplicates: .userFile
                case .installers, .orphans: .appData
                }
                return DeletionPlanItem(
                    url: item.url,
                    title: item.title,
                    kindLabel: item.section.title,
                    provenance: .proven(item.verdictReason),
                    riskCategory: risk,
                    mode: mode,
                    sizeBytes: item.sizeBytes,
                    logicalBytes: item.logicalBytes,
                    isProtected: item.isProtected,
                    reason: item.verdictReason
                )
            }
        return DeletionPlan(
            summary: summary,
            mode: mode,
            quitRunning: true,
            items: planItems,
            guardedDescendantPaths: guardedDescendantPaths
        )
    }

    /// Splits a collector basket strictly into:
    /// 1) regular files -> `.trash` (reversible with ⌘Z), and
    /// 2) items already inside `~/.Trash` -> `.permanentDelete` (irreversible).
    /// Regular files are NEVER promoted to permanent deletion just because `~/.Trash` items are also in the basket.
    public static func splitBasketByTrash(
        _ items: [(url: URL, title: String, kindLabel: String, sizeBytes: Int64)],
        trashDirectory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash"),
        guardedDescendantPaths: [String] = []
    ) -> (trashPlan: DeletionPlan?, permanentTrashItemsPlan: DeletionPlan?) {
        let resolvedTrash = FileHierarchyResolver.resolve(trashDirectory.path)
        var normalItems: [DeletionPlanItem] = []
        var alreadyTrashedItems: [DeletionPlanItem] = []

        for entry in items {
            let std = entry.url.standardizedFileURL.path
            guard !VerdictEngine.isHardCriticalPath(std) else { continue }
            let resolvedEntry = FileHierarchyResolver.resolve(std)
            let isInsideTrash = FileHierarchyResolver.containsOrEquals(candidate: resolvedTrash, descendant: resolvedEntry)
                && resolvedEntry.canonicalPath != resolvedTrash.canonicalPath
            if isInsideTrash {
                alreadyTrashedItems.append(DeletionPlanItem(
                    url: entry.url,
                    title: entry.title,
                    kindLabel: entry.kindLabel,
                    provenance: .proven("Файл уже в ~/.Trash"),
                    riskCategory: .userFile,
                    mode: .permanentDelete,
                    sizeBytes: entry.sizeBytes,
                    reason: "Объект находится в Корзине и будет удалён навсегда"
                ))
            } else {
                normalItems.append(DeletionPlanItem(
                    url: entry.url,
                    title: entry.title,
                    kindLabel: entry.kindLabel,
                    provenance: .proven("Выбрано пользователем на Карте диска"),
                    riskCategory: .userFile,
                    mode: .trash,
                    sizeBytes: entry.sizeBytes,
                    reason: "Перемещение в Корзину macOS (можно вернуть через ⌘Z)"
                ))
            }
        }

        let normalPlan = normalItems.isEmpty
            ? nil
            : DeletionPlan(
                summary: "Корзина сбора: в Корзину (\(RUFormat.items(normalItems.count)))",
                mode: .trash,
                quitRunning: true,
                items: normalItems,
                guardedDescendantPaths: guardedDescendantPaths
            )
        let permanentPlan = alreadyTrashedItems.isEmpty
            ? nil
            : DeletionPlan(
                summary: "Корзина сбора: удаление из ~/.Trash (\(RUFormat.items(alreadyTrashedItems.count)))",
                mode: .permanentDelete,
                quitRunning: false,
                items: alreadyTrashedItems,
                guardedDescendantPaths: guardedDescendantPaths
            )
        return (normalPlan, permanentPlan)
    }
}
