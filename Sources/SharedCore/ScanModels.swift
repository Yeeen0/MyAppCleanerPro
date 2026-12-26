import Foundation

public enum SafetyCategory: String, CaseIterable, Identifiable, Codable, Sendable {
    case mustDelete
    case recommended
    case review
    case keep
    case protected

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .mustDelete: return "Обязательно стоит удалить"
        case .recommended: return "Рекомендую к удалению"
        case .review: return "На ваше усмотрение"
        case .keep: return "Активные и нужные"
        case .protected: return "Удалять никак нельзя"
        }
    }

    public var shortTitle: String {
        switch self {
        case .mustDelete: return "Обязательно"
        case .recommended: return "Рекомендую"
        case .review: return "Проверить"
        case .keep: return "Активные"
        case .protected: return "Нельзя удалять"
        }
    }

    public var symbolName: String {
        switch self {
        case .mustDelete: return "flame.fill"
        case .recommended: return "sparkles"
        case .review: return "eye.fill"
        case .keep: return "checkmark.seal.fill"
        case .protected: return "lock.shield.fill"
        }
    }

    public var subtitle: String {
        switch self {
        case .mustDelete: return "Забытые установщики, остатки удалённых программ, дубликаты и старые логи"
        case .recommended: return "Неиспользуемые >90 дней приложения, крупные кэши и устаревшие загрузки"
        case .review: return "Крупные личные файлы, редко используемые программы (30–89 дн.) и автозапуск"
        case .keep: return "Регулярно используемые вами программы и оригиналы файлов"
        case .protected: return "Системные приложения macOS, важные сервисы и защищённые файлы"
        }
    }

    public var sortRank: Int {
        switch self {
        case .mustDelete: return 0
        case .recommended: return 1
        case .review: return 2
        case .keep: return 3
        case .protected: return 4
        }
    }
}

public enum TagTone: String, Codable, Sendable {
    case danger
    case warning
    case info
    case success
    case protected
}

public struct SmartTag: Identifiable, Hashable, Codable, Sendable {
    public var id: String { text + "|" + icon }
    public let text: String
    public let icon: String
    public let tone: TagTone

    public init(text: String, icon: String, tone: TagTone) {
        self.text = text
        self.icon = icon
        self.tone = tone
    }
}

public enum AppArchitecture: String, Codable, Sendable {
    case appleSilicon = "Apple Silicon"
    case universal = "Universal"
    case intelRosetta = "Intel (Rosetta)"
    case unknown = "—"

    public var shortLabel: String {
        switch self {
        case .appleSilicon: return "arm64"
        case .universal: return "Universal"
        case .intelRosetta: return "Intel"
        case .unknown: return "—"
        }
    }
}

public enum RelatedFileKind: String, Codable, CaseIterable, Sendable {
    case appBundle = "Само приложение"
    case appSupport = "Application Support"
    case cache = "Кэши"
    case container = "Контейнер (Sandbox)"
    case groupContainer = "Общий контейнер"
    case preferences = "Настройки (.plist)"
    case savedState = "Состояние окон"
    case logs = "Логи"
    case httpStorage = "HTTP-хранилище"
    case webKit = "WebKit-данные"
    case cookies = "Cookies"
    case applicationScripts = "Скрипты"
    case launchAgent = "Автозапуск (Agent)"
    case launchDaemon = "Автозапуск (Daemon)"
    case privilegedHelper = "Привилегированный хелпер"
    case receipt = "Чек установщика (Receipt)"
    case syncedPreferences = "Синхронизация настроек"
    case recentDocuments = "Недавние документы"
    case widget = "Виджет"
    case plugin = "Плагины и расширения"
    case other = "Связанный файл"

    public var isCacheLike: Bool {
        switch self {
        case .cache, .logs, .savedState, .httpStorage, .recentDocuments:
            return true
        default:
            return false
        }
    }

    public var groupTitle: String {
        switch self {
        case .appBundle: return "Само приложение"
        case .cache, .logs, .savedState, .httpStorage, .recentDocuments: return "Кэши и логи"
        case .launchAgent, .launchDaemon, .privilegedHelper: return "Автозапуск"
        default: return "Данные и настройки"
        }
    }
}

public struct RelatedFileItem: Identifiable, Hashable, Codable, Sendable {
    public var id: String { url.path }
    public let url: URL
    public let kind: RelatedFileKind
    public let sizeBytes: Int64
    public var isSelected: Bool
    public let isProtected: Bool
    public let provenance: DeletionProvenance
    public let riskCategory: DeletionRiskCategory
    /// Other live installed applications confirmed to share this container / App Group / path.
    /// Non-empty means this item must NEVER be auto-selected or silently included in a deletion plan.
    public let sharedOtherOwners: [String]

    public init(
        url: URL,
        kind: RelatedFileKind,
        sizeBytes: Int64,
        isSelected: Bool,
        isProtected: Bool,
        provenance: DeletionProvenance = .proven("Связанный файл"),
        riskCategory: DeletionRiskCategory? = nil,
        sharedOtherOwners: [String] = []
    ) {
        self.url = url
        self.kind = kind
        self.sizeBytes = sizeBytes
        self.isSelected = sharedOtherOwners.isEmpty ? isSelected : false
        self.isProtected = isProtected
        self.provenance = provenance
        self.riskCategory = riskCategory ?? DeletionRiskCategory.defaultFor(kind: kind)
        self.sharedOtherOwners = sharedOtherOwners
    }

    private enum CodingKeys: String, CodingKey {
        case url, kind, sizeBytes, isSelected, isProtected, provenance, riskCategory, sharedOtherOwners
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = try c.decode(URL.self, forKey: .url)
        kind = try c.decode(RelatedFileKind.self, forKey: .kind)
        sizeBytes = try c.decode(Int64.self, forKey: .sizeBytes)
        isProtected = try c.decode(Bool.self, forKey: .isProtected)
        sharedOtherOwners = try c.decodeIfPresent([String].self, forKey: .sharedOtherOwners) ?? []
        riskCategory = try c.decodeIfPresent(DeletionRiskCategory.self, forKey: .riskCategory) ?? DeletionRiskCategory.defaultFor(kind: kind)
        if let decodedProvenance = try c.decodeIfPresent(DeletionProvenance.self, forKey: .provenance) {
            provenance = decodedProvenance
            let decodedSelected = try c.decode(Bool.self, forKey: .isSelected)
            // Never preserve selection on legacy-unverified or multi-owner shared files.
            isSelected = (!decodedProvenance.isUnknownLegacy && sharedOtherOwners.isEmpty) ? decodedSelected : false
        } else {
            // Legacy v3.1.2 JSON without provenance MUST NOT be promoted to `.proven` or stay auto-selected!
            provenance = .unknownLegacy("Из старого скана без доказательства — выполните новое сканирование")
            isSelected = false
        }
    }
}

public struct InstalledAppItem: Identifiable, Codable, Sendable {
    public var id: String { url.path }
    public let name: String
    public let bundleID: String
    public let version: String
    public let url: URL
    public let architecture: AppArchitecture
    public let isSystemApp: Bool
    public let isRunning: Bool
    public let isProtected: Bool
    public let isHardProtected: Bool
    public let isInDownloads: Bool
    public let isUserLocked: Bool
    public let isAlreadyInTrash: Bool
    public let hasLiveSiblingCopy: Bool

    public var canForceDelete: Bool { !isHardProtected }

    public let appBundleBytes: Int64
    public let supportDataBytes: Int64
    public let cacheBytes: Int64
    public let totalBytes: Int64

    public let lastUsedDate: Date?
    public let dateAdded: Date?
    public let useCount: Int?
    public let unusedDays: Int?
    public let ageDays: Int?

    public let category: SafetyCategory
    public let verdictReason: String
    public let tags: [SmartTag]
    public var relatedFiles: [RelatedFileItem]

    public var hasLaunchItems: Bool {
        relatedFiles.contains { $0.kind == .launchAgent || $0.kind == .launchDaemon }
    }

    public var cleanableCacheBytes: Int64 {
        relatedFiles
            .filter {
                $0.kind.isCacheLike
                    && $0.provenance.isProven
                    && !$0.isProtected
                    && !$0.riskCategory.isUserProjectOrLibrary
                    && $0.sharedOtherOwners.isEmpty
            }
            .reduce(0) { $0 + $1.sizeBytes }
    }

    public var hasLegacyUnverifiedFiles: Bool {
        relatedFiles.contains { $0.provenance.isUnknownLegacy }
    }

    public init(
        name: String,
        bundleID: String,
        version: String,
        url: URL,
        architecture: AppArchitecture,
        isSystemApp: Bool,
        isRunning: Bool,
        isProtected: Bool,
        isHardProtected: Bool = false,
        isInDownloads: Bool,
        isUserLocked: Bool = false,
        isAlreadyInTrash: Bool = false,
        hasLiveSiblingCopy: Bool = false,
        appBundleBytes: Int64,
        supportDataBytes: Int64,
        cacheBytes: Int64,
        totalBytes: Int64,
        lastUsedDate: Date?,
        dateAdded: Date?,
        useCount: Int?,
        unusedDays: Int?,
        ageDays: Int?,
        category: SafetyCategory,
        verdictReason: String,
        tags: [SmartTag],
        relatedFiles: [RelatedFileItem]
    ) {
        self.name = name
        self.bundleID = bundleID
        self.version = version
        self.url = url
        self.architecture = architecture
        self.isSystemApp = isSystemApp
        self.isRunning = isRunning
        self.isProtected = isProtected
        self.isHardProtected = isHardProtected
        self.isInDownloads = isInDownloads
        self.isUserLocked = isUserLocked
        self.isAlreadyInTrash = isAlreadyInTrash
        self.hasLiveSiblingCopy = hasLiveSiblingCopy
        self.appBundleBytes = appBundleBytes
        self.supportDataBytes = supportDataBytes
        self.cacheBytes = cacheBytes
        self.totalBytes = totalBytes
        self.lastUsedDate = lastUsedDate
        self.dateAdded = dateAdded
        self.useCount = useCount
        self.unusedDays = unusedDays
        self.ageDays = ageDays
        self.category = category
        self.verdictReason = verdictReason
        self.tags = tags
        self.relatedFiles = relatedFiles
    }

    private enum CodingKeys: String, CodingKey {
        case name, bundleID, version, url, architecture, isSystemApp, isRunning, isProtected, isHardProtected
        case isInDownloads, isUserLocked, isAlreadyInTrash, hasLiveSiblingCopy
        case appBundleBytes, supportDataBytes, cacheBytes, totalBytes
        case lastUsedDate, dateAdded, useCount, unusedDays, ageDays
        case category, verdictReason, tags, relatedFiles
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        bundleID = try c.decode(String.self, forKey: .bundleID)
        version = try c.decode(String.self, forKey: .version)
        url = try c.decode(URL.self, forKey: .url)
        architecture = try c.decode(AppArchitecture.self, forKey: .architecture)
        isSystemApp = try c.decode(Bool.self, forKey: .isSystemApp)
        isRunning = try c.decode(Bool.self, forKey: .isRunning)
        isProtected = try c.decode(Bool.self, forKey: .isProtected)
        isHardProtected = try c.decodeIfPresent(Bool.self, forKey: .isHardProtected) ?? false
        isInDownloads = try c.decode(Bool.self, forKey: .isInDownloads)
        isUserLocked = try c.decodeIfPresent(Bool.self, forKey: .isUserLocked) ?? false
        isAlreadyInTrash = try c.decodeIfPresent(Bool.self, forKey: .isAlreadyInTrash) ?? false
        hasLiveSiblingCopy = try c.decodeIfPresent(Bool.self, forKey: .hasLiveSiblingCopy) ?? false
        appBundleBytes = try c.decode(Int64.self, forKey: .appBundleBytes)
        supportDataBytes = try c.decode(Int64.self, forKey: .supportDataBytes)
        cacheBytes = try c.decode(Int64.self, forKey: .cacheBytes)
        totalBytes = try c.decode(Int64.self, forKey: .totalBytes)
        lastUsedDate = try c.decodeIfPresent(Date.self, forKey: .lastUsedDate)
        dateAdded = try c.decodeIfPresent(Date.self, forKey: .dateAdded)
        useCount = try c.decodeIfPresent(Int.self, forKey: .useCount)
        unusedDays = try c.decodeIfPresent(Int.self, forKey: .unusedDays)
        ageDays = try c.decodeIfPresent(Int.self, forKey: .ageDays)
        category = try c.decode(SafetyCategory.self, forKey: .category)
        verdictReason = try c.decode(String.self, forKey: .verdictReason)
        tags = try c.decode([SmartTag].self, forKey: .tags)
        relatedFiles = try c.decode([RelatedFileItem].self, forKey: .relatedFiles)
    }
}

extension InstalledAppItem {
    /// The same app after some of its files are gone, with the totals recalculated.
    public func replacingFiles(_ files: [RelatedFileItem]) -> InstalledAppItem {
        func bytes(_ isIncluded: (RelatedFileItem) -> Bool) -> Int64 {
            files.filter(isIncluded).reduce(Int64(0)) { $0 + $1.sizeBytes }
        }
        return InstalledAppItem(
            name: name, bundleID: bundleID, version: version, url: url, architecture: architecture,
            isSystemApp: isSystemApp, isRunning: isRunning, isProtected: isProtected, isHardProtected: isHardProtected,
            isInDownloads: isInDownloads, isUserLocked: isUserLocked, isAlreadyInTrash: isAlreadyInTrash,
            hasLiveSiblingCopy: hasLiveSiblingCopy,
            appBundleBytes: appBundleBytes,
            supportDataBytes: bytes { $0.kind != .appBundle && !$0.kind.isCacheLike },
            cacheBytes: bytes { $0.kind.isCacheLike },
            totalBytes: bytes { _ in true },
            lastUsedDate: lastUsedDate, dateAdded: dateAdded, useCount: useCount, unusedDays: unusedDays, ageDays: ageDays,
            category: category, verdictReason: verdictReason, tags: tags, relatedFiles: files
        )
    }

    /// Updates this app after deletions: drops directly removed related files AND honestly recalculates
    /// `sizeBytes` of any parent `RelatedFileItem` whose descendant subfolder was deleted (e.g. via `FolderChildrenView`).
    /// Returns `nil` when the app bundle itself was deleted.
    public func updatingAfterDeletion(
        removed: RemovedPathSet,
        measure: (URL) -> Int64 = { MetadataHelper.measure(at: $0, cache: nil).allocatedBytes }
    ) -> InstalledAppItem? {
        if removed.contains(url) { return nil }
        var changed = false
        var updatedFiles: [RelatedFileItem] = []
        updatedFiles.reserveCapacity(relatedFiles.count)
        for file in relatedFiles {
            if removed.contains(file.url) {
                changed = true
                continue
            }
            if removed.containsDescendant(of: file.url) {
                changed = true
                let freshSize = measure(file.url)
                updatedFiles.append(RelatedFileItem(
                    url: file.url,
                    kind: file.kind,
                    sizeBytes: freshSize,
                    isSelected: file.isSelected,
                    isProtected: file.isProtected,
                    provenance: file.provenance,
                    riskCategory: file.riskCategory
                ))
            } else {
                updatedFiles.append(file)
            }
        }
        return changed ? replacingFiles(updatedFiles) : self
    }
}

public enum ClutterSection: String, CaseIterable, Identifiable, Codable, Sendable {
    case installers
    case orphans
    case cachesAndDev
    case largeFiles
    case duplicates
    case launchItems
    case pluginsAndWidgets

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .installers: return "Установщики"
        case .orphans: return "Остатки"
        case .cachesAndDev: return "Кэши и Dev"
        case .largeFiles: return "Гиганты"
        case .duplicates: return "Дубликаты"
        case .launchItems: return "Автозапуск"
        case .pluginsAndWidgets: return "Плагины"
        }
    }

    public var fullTitle: String {
        switch self {
        case .installers: return "Установщики (.dmg / .pkg / .zip)"
        case .orphans: return "Остатки удалённых программ"
        case .cachesAndDev: return "Кэши и Dev-мусор"
        case .largeFiles: return "Гиганты диска (> 100 МБ)"
        case .duplicates: return "Дубликаты файлов (SHA-256)"
        case .launchItems: return "Автозапуск (LaunchAgents / Daemons)"
        case .pluginsAndWidgets: return "Плагины, Виджеты и Хелперы"
        }
    }

    public var symbolName: String {
        switch self {
        case .installers: return "opticaldiscdrive.fill"
        case .orphans: return "puzzlepiece.extension.fill"
        case .cachesAndDev: return "bolt.horizontal.circle.fill"
        case .largeFiles: return "internaldrive.fill"
        case .duplicates: return "doc.on.doc.fill"
        case .launchItems: return "power.circle.fill"
        case .pluginsAndWidgets: return "puzzlepiece.fill"
        }
    }
}

public struct ClutterItem: Identifiable, Codable, Sendable {
    public var id: String { "\(section.rawValue):\(url.path)" }
    public let title: String
    public let subtitle: String
    public let url: URL
    public let section: ClutterSection
    public let sizeBytes: Int64
    public let ageDays: Int?
    public let unusedDays: Int?
    public let category: SafetyCategory
    public let verdictReason: String
    public let tags: [SmartTag]
    public let isProtected: Bool
    public var isSelected: Bool
    public let duplicateGroupID: String?
    public let isOriginalCopy: Bool
    /// File length when it differs noticeably from the space really occupied (sparse files), otherwise nil.
    public let logicalBytes: Int64?

    public init(
        title: String,
        subtitle: String,
        url: URL,
        section: ClutterSection,
        sizeBytes: Int64,
        ageDays: Int?,
        unusedDays: Int?,
        category: SafetyCategory,
        verdictReason: String,
        tags: [SmartTag],
        isProtected: Bool,
        isSelected: Bool,
        duplicateGroupID: String? = nil,
        isOriginalCopy: Bool = false,
        logicalBytes: Int64? = nil
    ) {
        self.title = title
        self.subtitle = subtitle
        self.url = url
        self.section = section
        self.sizeBytes = sizeBytes
        self.ageDays = ageDays
        self.unusedDays = unusedDays
        self.category = category
        self.verdictReason = verdictReason
        self.tags = tags
        self.isProtected = isProtected
        self.isSelected = isSelected
        self.duplicateGroupID = duplicateGroupID
        self.isOriginalCopy = isOriginalCopy
        self.logicalBytes = logicalBytes
    }
}

public struct DiskOverview: Sendable {
    public let volumeName: String
    public let totalBytes: Int64
    public let usedBytes: Int64
    /// Honest immediately free capacity (`volumeAvailableCapacityKey`).
    public let freeBytes: Int64
    /// False if `volumeAvailableCapacityKey` could not be read (never silently disguised as `importantAvailableBytes`, `#18`).
    public let isFreeSpaceKnown: Bool
    /// macOS purgeable-inclusive capacity (`volumeAvailableCapacityForImportantUsageKey`), reported separately.
    public let importantAvailableBytes: Int64?
    public let reclaimableMustDeleteBytes: Int64
    public let reclaimableRecommendedBytes: Int64
    public let reclaimableReviewBytes: Int64

    public var totalReclaimableBytes: Int64 {
        reclaimableMustDeleteBytes + reclaimableRecommendedBytes
    }

    public init(
        volumeName: String = "Macintosh HD",
        totalBytes: Int64,
        usedBytes: Int64,
        freeBytes: Int64,
        isFreeSpaceKnown: Bool = true,
        importantAvailableBytes: Int64? = nil,
        reclaimableMustDeleteBytes: Int64 = 0,
        reclaimableRecommendedBytes: Int64 = 0,
        reclaimableReviewBytes: Int64 = 0
    ) {
        self.volumeName = volumeName
        self.totalBytes = totalBytes
        self.usedBytes = usedBytes
        self.freeBytes = freeBytes
        self.isFreeSpaceKnown = isFreeSpaceKnown
        self.importantAvailableBytes = importantAvailableBytes
        self.reclaimableMustDeleteBytes = reclaimableMustDeleteBytes
        self.reclaimableRecommendedBytes = reclaimableRecommendedBytes
        self.reclaimableReviewBytes = reclaimableReviewBytes
    }

    public static func readCurrentVolume(
        mustDeleteBytes: Int64 = 0,
        recommendedBytes: Int64 = 0,
        reviewBytes: Int64 = 0
    ) -> DiskOverview {
        // Fresh URL without cached resource values so post-deletion reads stay exact.
        let rootURL = URL(fileURLWithPath: "/")
        let values = try? rootURL.resourceValues(forKeys: [
            .volumeNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey
        ])
        let name = values?.volumeName ?? "Macintosh HD"
        let total = Int64(values?.volumeTotalCapacity ?? 0)
        let directFree: Int64? = values?.volumeAvailableCapacity.map { Int64($0) }
        let importantFree: Int64? = values?.volumeAvailableCapacityForImportantUsage
        let free = directFree ?? 0
        let known = directFree != nil && total > 0
        let used = known ? max(0, total - free) : 0
        return DiskOverview(
            volumeName: name,
            totalBytes: total,
            usedBytes: used,
            freeBytes: free,
            isFreeSpaceKnown: known,
            importantAvailableBytes: importantFree,
            reclaimableMustDeleteBytes: mustDeleteBytes,
            reclaimableRecommendedBytes: recommendedBytes,
            reclaimableReviewBytes: reviewBytes
        )
    }
}

public enum CleanupActionKind: String, Codable, Equatable, Sendable {
    case movedToTrash
    case quarantined
    case permanentlyDeleted
    case legacy
}

public struct CleanupHistoryEntry: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public let date: Date
    public let itemCount: Int
    public let freedBytes: Int64
    public let summary: String
    public let actionKind: CleanupActionKind
    /// Actual measured increase in free volume capacity for permanent deletions (nil for Trash or legacy entries).
    public let volumeDeltaBytes: Int64?

    public init(
        id: UUID = UUID(),
        date: Date = Date(),
        itemCount: Int,
        freedBytes: Int64,
        summary: String,
        actionKind: CleanupActionKind = .movedToTrash,
        volumeDeltaBytes: Int64? = nil
    ) {
        self.id = id
        self.date = date
        self.itemCount = itemCount
        self.freedBytes = freedBytes
        self.summary = summary
        self.actionKind = actionKind
        self.volumeDeltaBytes = volumeDeltaBytes
    }

    private enum CodingKeys: String, CodingKey {
        case id, date, itemCount, freedBytes, summary, actionKind, volumeDeltaBytes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        date = try c.decode(Date.self, forKey: .date)
        itemCount = try c.decode(Int.self, forKey: .itemCount)
        freedBytes = try c.decode(Int64.self, forKey: .freedBytes)
        summary = try c.decode(String.self, forKey: .summary)
        actionKind = try c.decodeIfPresent(CleanupActionKind.self, forKey: .actionKind) ?? .legacy
        volumeDeltaBytes = try c.decodeIfPresent(Int64.self, forKey: .volumeDeltaBytes)
    }
}

/// Separates "moved to Trash" from actually reclaimed disk space so emptying Trash never double-counts.
public struct CleanupHistoryTotals: Equatable, Sendable {
    public let movedToTrashBytes: Int64
    public let permanentlyFreedBytes: Int64
    public let measuredVolumeDeltaBytes: Int64
    public let legacyBytes: Int64
    public let movedToTrashCount: Int
    public let permanentCount: Int

    public static func summarize(_ entries: [CleanupHistoryEntry]) -> CleanupHistoryTotals {
        var trashed: Int64 = 0
        var permanent: Int64 = 0
        var measuredDelta: Int64 = 0
        var legacy: Int64 = 0
        var trashOps = 0
        var permOps = 0
        for entry in entries {
            switch entry.actionKind {
            case .movedToTrash, .quarantined:
                trashed += entry.freedBytes
                trashOps += 1
            case .permanentlyDeleted:
                permanent += entry.freedBytes
                measuredDelta += entry.volumeDeltaBytes ?? 0
                permOps += 1
            case .legacy:
                legacy += entry.freedBytes
            }
        }
        return CleanupHistoryTotals(
            movedToTrashBytes: trashed,
            permanentlyFreedBytes: permanent,
            measuredVolumeDeltaBytes: measuredDelta,
            legacyBytes: legacy,
            movedToTrashCount: trashOps,
            permanentCount: permOps
        )
    }
}

public struct ScanProgress: Sendable {
    public let phase: String
    public let scannedCount: Int
    public let fraction: Double

    public init(phase: String, scannedCount: Int, fraction: Double) {
        self.phase = phase
        self.scannedCount = scannedCount
        self.fraction = min(1.0, max(0.0, fraction))
    }
}
