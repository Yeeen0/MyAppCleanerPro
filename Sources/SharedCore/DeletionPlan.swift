import Foundation

/// How AppCleaner Pro established that a file belongs to an application or deletion batch.
public enum DeletionProvenance: Codable, Hashable, Sendable {
    case proven(String)
    case nameHeuristic(String)

    public var isProven: Bool {
        if case .proven = self { return true }
        return false
    }

    public var isHeuristic: Bool { !isProven }

    public var detail: String {
        switch self {
        case .proven(let text), .nameHeuristic(let text):
            return text
        }
    }

    public var badgeText: String {
        switch self {
        case .proven: return "Подтверждено"
        case .nameHeuristic: return "Догадка по имени"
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
        reason: String = ""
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

/// Record of a candidate parent path blocked because it contains a protected descendant
/// or an unselected user project/library.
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
    public var heuristicItems: [DeletionPlanItem] { items.filter { $0.provenance.isHeuristic } }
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
        guardedDescendantPaths: [String] = []
    ) {
        self.id = id
        self.createdAt = createdAt
        self.summary = summary
        self.mode = mode
        self.quitRunning = quitRunning
        let safeCandidates = items.filter { !$0.isProtected && !VerdictEngine.isHardCriticalPath($0.url.path) }
        let (allowed, blocked) = Self.filterGuardedAncestors(safeCandidates, guardedPaths: guardedDescendantPaths)
        self.items = Self.deduplicate(allowed)
        self.blockedConflicts = blocked
    }

    private static func filterGuardedAncestors(
        _ candidates: [DeletionPlanItem],
        guardedPaths: [String]
    ) -> (allowed: [DeletionPlanItem], blocked: [DeletionPlanBlockedItem]) {
        guard !guardedPaths.isEmpty else { return (candidates, []) }
        let normalizedGuards = guardedPaths.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
        var allowed: [DeletionPlanItem] = []
        var blocked: [DeletionPlanBlockedItem] = []

        for item in candidates {
            let std = item.url.standardizedFileURL.path
            let prefix = std == "/" ? "/" : std + "/"
            if let conflicting = normalizedGuards.first(where: { $0 == std || $0.hasPrefix(prefix) }) {
                let leaf = URL(fileURLWithPath: conflicting).lastPathComponent
                blocked.append(DeletionPlanBlockedItem(
                    url: item.url,
                    blockingDescendantPath: conflicting,
                    reason: "Папка содержит защищённый или неотмеченный объект «\(leaf)» — уточните выбор внутри папки."
                ))
            } else {
                allowed.append(item)
            }
        }
        return (allowed, blocked)
    }

    private static func guardedPaths(for app: InstalledAppItem) -> [String] {
        app.relatedFiles.compactMap { file in
            let std = file.url.standardizedFileURL.path
            if file.isProtected || VerdictEngine.isHardCriticalPath(std) {
                return std
            }
            if !file.isSelected && file.riskCategory.isUserProjectOrLibrary {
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
        let sorted = raw.sorted { $0.url.standardizedFileURL.path.count < $1.url.standardizedFileURL.path.count }
        var kept: [DeletionPlanItem] = []
        var keptPrefixes: [String] = []
        for item in sorted {
            let std = item.url.standardizedFileURL.path
            let isChild = keptPrefixes.contains { std == $0 || std.hasPrefix($0 + "/") }
            if !isChild {
                kept.append(item)
                keptPrefixes.append(std)
            }
        }
        return kept
    }

    // MARK: - Canonical Plan Builders

    public static func forAppSelectedFiles(
        _ app: InstalledAppItem,
        mode: DeletionMode,
        summary: String? = nil
    ) -> DeletionPlan {
        let selected = app.relatedFiles.filter { $0.isSelected && !$0.isProtected && !VerdictEngine.isHardCriticalPath($0.url.path) }
        let items = selected.map { file in
            DeletionPlanItem(
                url: file.url,
                kindLabel: file.kind.rawValue,
                provenance: file.provenance,
                riskCategory: file.riskCategory,
                mode: mode,
                sizeBytes: file.sizeBytes,
                isProtected: file.isProtected,
                reason: file.provenance.detail
            )
        }
        let defaultPrefix = mode == .permanentDelete
            ? "Удаление навсегда"
            : (app.isAlreadyInTrash ? "SmartDelete: хвосты" : "Удаление")
        return DeletionPlan(
            summary: summary ?? "\(defaultPrefix): \(app.name)",
            mode: mode,
            quitRunning: true,
            items: items,
            guardedDescendantPaths: guardedPaths(for: app)
        )
    }

    /// Resets an app to factory state while strictly honoring `isSelected` and excluding the `.app` bundle.
    /// Unselected user creative libraries/projects and name-only heuristics are NEVER included.
    public static func forAppReset(_ app: InstalledAppItem) -> DeletionPlan {
        let selectedData = app.relatedFiles.filter {
            $0.kind != .appBundle && $0.isSelected && !$0.isProtected && !VerdictEngine.isHardCriticalPath($0.url.path)
        }
        let items = selectedData.map { file in
            DeletionPlanItem(
                url: file.url,
                kindLabel: file.kind.rawValue,
                provenance: file.provenance,
                riskCategory: file.riskCategory,
                mode: .trash,
                sizeBytes: file.sizeBytes,
                isProtected: file.isProtected,
                reason: file.provenance.detail
            )
        }
        return DeletionPlan(
            summary: "Сброс приложения: \(app.name)",
            mode: .trash,
            quitRunning: true,
            items: items,
            guardedDescendantPaths: guardedPaths(for: app)
        )
    }

    public static func forAppCacheOnly(_ app: InstalledAppItem) -> DeletionPlan {
        let caches = app.relatedFiles.filter {
            $0.kind.isCacheLike
                && $0.provenance.isProven
                && !$0.isProtected
                && !$0.riskCategory.isUserProjectOrLibrary
                && !VerdictEngine.isHardCriticalPath($0.url.path)
        }
        let items = caches.map { file in
            DeletionPlanItem(
                url: file.url,
                kindLabel: file.kind.rawValue,
                provenance: file.provenance,
                riskCategory: .cacheOrLog,
                mode: .trash,
                sizeBytes: file.sizeBytes,
                isProtected: file.isProtected,
                reason: file.provenance.detail
            )
        }
        return DeletionPlan(
            summary: "Очистка кэша: \(app.name)",
            mode: .trash,
            quitRunning: false,
            items: items,
            guardedDescendantPaths: guardedPaths(for: app)
        )
    }

    /// Files eligible to be queued when adding an app to Absolute Deleter:
    /// honors `isSelected` so unselected user media libraries/projects and name heuristics are never silently queued,
    /// while still allowing the `.app` bundle itself for user-locked or advisory-protected non-SIP apps.
    public static func absoluteQueueFiles(for app: InstalledAppItem) -> (included: [RelatedFileItem], rejectedSIP: [String]) {
        var included: [RelatedFileItem] = []
        var rejected: [String] = []
        for file in app.relatedFiles {
            if VerdictEngine.isHardCriticalPath(file.url.path) {
                rejected.append(file.url.lastPathComponent)
                continue
            }
            if file.isSelected || (file.kind == .appBundle && !file.isProtected) {
                included.append(file)
            }
        }
        return (included, rejected)
    }

    public static func forClutterItems(
        _ items: [ClutterItem],
        summary: String,
        mode: DeletionMode = .trash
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
        return DeletionPlan(summary: summary, mode: mode, quitRunning: true, items: planItems)
    }

    /// Splits a collector basket strictly into:
    /// 1) regular files -> `.trash` (reversible with ⌘Z), and
    /// 2) items already inside `~/.Trash` -> `.permanentDelete` (irreversible).
    /// Regular files are NEVER promoted to permanent deletion just because `~/.Trash` items are also in the basket.
    public static func splitBasketByTrash(
        _ items: [(url: URL, title: String, kindLabel: String, sizeBytes: Int64)],
        trashDirectory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
    ) -> (trashPlan: DeletionPlan?, permanentTrashItemsPlan: DeletionPlan?) {
        let trashPrefix = trashDirectory.standardizedFileURL.path + "/"
        var normalItems: [DeletionPlanItem] = []
        var alreadyTrashedItems: [DeletionPlanItem] = []

        for entry in items {
            let std = entry.url.standardizedFileURL.path
            guard !VerdictEngine.isHardCriticalPath(std) else { continue }
            if std.hasPrefix(trashPrefix) {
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
                items: normalItems
            )
        let permanentPlan = alreadyTrashedItems.isEmpty
            ? nil
            : DeletionPlan(
                summary: "Корзина сбора: удаление из ~/.Trash (\(RUFormat.items(alreadyTrashedItems.count)))",
                mode: .permanentDelete,
                quitRunning: false,
                items: alreadyTrashedItems
            )
        return (normalPlan, permanentPlan)
    }
}
