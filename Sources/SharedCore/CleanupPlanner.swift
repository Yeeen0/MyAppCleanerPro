import Foundation

/// Cost-of-recovery tiers for the guided "Мне нужно N ГБ" cleanup planner.
public enum RecoveryCostTier: Int, CaseIterable, Identifiable, Comparable, Sendable {
    /// Automatically recreated by macOS or the app (caches, logs, AI models, render files).
    case regeneratesAutomatically = 0
    /// Re-downloadable or rebuildable (installers, dev build caches, orphaned app remnants).
    case redownloadOrRebuild = 1
    /// Personal files, unused apps, games, creative libraries — NEVER auto-selected.
    case manualPersonalData = 2

    public var id: Int { rawValue }

    public static func < (lhs: RecoveryCostTier, rhs: RecoveryCostTier) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var title: String {
        switch self {
        case .regeneratesAutomatically: return "Восстановится само"
        case .redownloadOrRebuild: return "Пересоберётся или перекачается"
        case .manualPersonalData: return "Личные данные и приложения (только вручную)"
        }
    }

    public var subtitle: String {
        switch self {
        case .regeneratesAutomatically: return "Кэши, логи, рендер-файлы и офлайн ИИ-модели — удалять безопаснее всего."
        case .redownloadOrRebuild: return "Забытые установщики, кэши сборок разработчика и остатки удалённых программ."
        case .manualPersonalData: return "Крупные файлы, редко используемые программы и игры — никогда не выбираются автоматически."
        }
    }
}

public struct CleanupPlanCandidate: Identifiable, Equatable, Sendable {
    public var id: String { url.standardizedFileURL.path }
    public let url: URL
    public let title: String
    public let subtitle: String
    public let sizeBytes: Int64
    public let tier: RecoveryCostTier
    public let provenance: DeletionProvenance
    public let riskCategory: DeletionRiskCategory
    public let isAutoSelected: Bool
    public let reason: String

    public init(
        url: URL,
        title: String,
        subtitle: String,
        sizeBytes: Int64,
        tier: RecoveryCostTier,
        provenance: DeletionProvenance,
        riskCategory: DeletionRiskCategory,
        isAutoSelected: Bool,
        reason: String
    ) {
        self.url = url
        self.title = title
        self.subtitle = subtitle
        self.sizeBytes = sizeBytes
        self.tier = tier
        self.provenance = provenance
        self.riskCategory = riskCategory
        self.isAutoSelected = isAutoSelected
        self.reason = reason
    }
}

public struct GuidedCleanupPlan: Equatable, Sendable {
    public let targetBytes: Int64
    public let candidates: [CleanupPlanCandidate]

    public init(targetBytes: Int64, candidates: [CleanupPlanCandidate]) {
        self.targetBytes = targetBytes
        self.candidates = candidates
    }

    public var autoSelectedBytes: Int64 {
        candidates.filter(\.isAutoSelected).reduce(0) { $0 + $1.sizeBytes }
    }

    public var maxAutomaticBytes: Int64 {
        candidates.filter { $0.tier != .manualPersonalData }.reduce(0) { $0 + $1.sizeBytes }
    }

    public var reachesTargetAutomatically: Bool {
        autoSelectedBytes >= targetBytes
    }

    public func candidates(in tier: RecoveryCostTier) -> [CleanupPlanCandidate] {
        candidates.filter { $0.tier == tier }
    }
}

/// Builds a prioritized "Мне нужно N ГБ" cleanup plan ordered strictly by cost of recovery,
/// path-deduplicated, and guaranteed NEVER to auto-select personal data, apps, or creative libraries.
public enum CleanupPlanner {
    public static func buildPlan(
        targetBytes: Int64,
        apps: [InstalledAppItem],
        clutter: [ClutterItem],
        audits: [AppInternalAuditGroup],
        localGames: [LocalGameItem] = [],
        unusedThresholdDays: Int = 90
    ) -> GuidedCleanupPlan {
        var seenPaths = Set<String>()
        var raw: [(url: URL, title: String, subtitle: String, sizeBytes: Int64, tier: RecoveryCostTier, prov: DeletionProvenance, risk: DeletionRiskCategory, reason: String)] = []

        func addIfNew(
            url: URL,
            title: String,
            subtitle: String,
            sizeBytes: Int64,
            tier: RecoveryCostTier,
            prov: DeletionProvenance,
            risk: DeletionRiskCategory,
            reason: String
        ) {
            let std = url.standardizedFileURL.path
            guard sizeBytes >= 1_000_000,
                  !VerdictEngine.isHardCriticalPath(std),
                  seenPaths.insert(std).inserted else { return }
            raw.append((url, title, subtitle, sizeBytes, tier, prov, risk, reason))
        }

        // Tier 0: Regenerates automatically (safe internal app caches/AI models + safe clutter caches/logs)
        for group in audits {
            for item in group.items where item.safety == .safeToDelete {
                addIfNew(
                    url: item.url,
                    title: "\(group.appName): \(item.title)",
                    subtitle: item.relativePath,
                    sizeBytes: item.sizeBytes,
                    tier: .regeneratesAutomatically,
                    prov: .proven("Безопасный внутренний кэш (\(item.kindLabel))"),
                    risk: .cacheOrLog,
                    reason: item.explanation
                )
            }
        }

        for item in clutter where !item.isProtected && !item.isOriginalCopy {
            switch item.section {
            case .cachesAndDev:
                let isBackup = item.category == .review
                addIfNew(
                    url: item.url,
                    title: item.title,
                    subtitle: item.subtitle,
                    sizeBytes: item.sizeBytes,
                    tier: isBackup ? .manualPersonalData : (item.subtitle.contains("Dev") || item.title.contains("Xcode") || item.title.contains("Gradle") || item.title.contains("npm") || item.title.contains("Cargo") ? .redownloadOrRebuild : .regeneratesAutomatically),
                    prov: .proven("Системный / кэш-раздел (\(item.section.title))"),
                    risk: isBackup ? .userFile : .cacheOrLog,
                    reason: item.verdictReason
                )
            case .installers:
                addIfNew(
                    url: item.url,
                    title: item.title,
                    subtitle: item.subtitle,
                    sizeBytes: item.sizeBytes,
                    tier: .redownloadOrRebuild,
                    prov: .proven("Установщик / образ"),
                    risk: .appData,
                    reason: item.verdictReason
                )
            case .orphans:
                let isManual = item.category != .mustDelete
                addIfNew(
                    url: item.url,
                    title: item.title,
                    subtitle: item.subtitle,
                    sizeBytes: item.sizeBytes,
                    tier: isManual ? .manualPersonalData : .redownloadOrRebuild,
                    prov: isManual ? .nameHeuristic("Возможный остаток — требует проверки") : .proven("Остаток удалённой программы"),
                    risk: isManual ? .userProjectOrLibrary : .appData,
                    reason: item.verdictReason
                )
            case .duplicates:
                let isClone = item.category == .review
                if !isClone {
                    addIfNew(
                        url: item.url,
                        title: item.title,
                        subtitle: item.subtitle,
                        sizeBytes: item.sizeBytes,
                        tier: .redownloadOrRebuild,
                        prov: .proven("Точный дубликат SHA-256 (оригинал защищён)"),
                        risk: .userFile,
                        reason: item.verdictReason
                    )
                }
            case .largeFiles:
                addIfNew(
                    url: item.url,
                    title: item.title,
                    subtitle: item.subtitle,
                    sizeBytes: item.sizeBytes,
                    tier: .manualPersonalData,
                    prov: .proven("Крупный личный файл / пакет"),
                    risk: .userFile,
                    reason: item.verdictReason
                )
            case .launchItems, .pluginsAndWidgets:
                break
            }
        }

        // Tier 2 (Manual only): Unused apps & local games
        for app in apps where !app.isProtected && !app.isHardProtected && !app.isRunning {
            let unused = app.unusedDays ?? 0
            if unused >= unusedThresholdDays || app.category == .mustDelete || app.category == .recommended {
                addIfNew(
                    url: app.url,
                    title: app.name,
                    subtitle: unused > 0 ? "Не открывалось \(RUFormat.days(unused))" : "Редко используется",
                    sizeBytes: app.totalBytes,
                    tier: .manualPersonalData,
                    prov: .proven("Установленное приложение"),
                    risk: .appBundle,
                    reason: app.verdictReason
                )
            }
        }

        for game in localGames where !game.isAppBundle {
            addIfNew(
                url: game.url,
                title: game.name,
                subtitle: game.source,
                sizeBytes: game.sizeBytes,
                tier: .manualPersonalData,
                prov: .proven("Игровая папка"),
                risk: .userProjectOrLibrary,
                reason: "Локальная игра — удаляйте только если больше не играете."
            )
        }

        // Sort strictly by tier ascending, then largest first within each tier.
        raw.sort { lhs, rhs in
            if lhs.tier != rhs.tier { return lhs.tier < rhs.tier }
            return lhs.sizeBytes > rhs.sizeBytes
        }

        // Auto-select ONLY from Tier 0 and Tier 1 until targetBytes is reached.
        // Tier 2 (manualPersonalData) is NEVER auto-selected.
        var accumulated: Int64 = 0
        let candidates = raw.map { entry -> CleanupPlanCandidate in
            let autoSelect: Bool
            if entry.tier != .manualPersonalData && accumulated < targetBytes {
                autoSelect = true
                accumulated += entry.sizeBytes
            } else {
                autoSelect = false
            }
            return CleanupPlanCandidate(
                url: entry.url,
                title: entry.title,
                subtitle: entry.subtitle,
                sizeBytes: entry.sizeBytes,
                tier: entry.tier,
                provenance: entry.prov,
                riskCategory: entry.risk,
                isAutoSelected: autoSelect,
                reason: entry.reason
            )
        }

        return GuidedCleanupPlan(targetBytes: max(1, targetBytes), candidates: candidates)
    }

    public static func toDeletionPlan(
        selected candidates: [CleanupPlanCandidate],
        targetBytes: Int64,
        allCandidates: [CleanupPlanCandidate] = []
    ) -> DeletionPlan {
        let selectedPaths = Set(candidates.map { $0.url.standardizedFileURL.path })
        let guarded = allCandidates
            .filter { !selectedPaths.contains($0.url.standardizedFileURL.path) }
            .map { $0.url.standardizedFileURL.path }
        let items = candidates.map { c in
            DeletionPlanItem(
                url: c.url,
                title: c.title,
                kindLabel: c.tier.title,
                provenance: c.provenance,
                riskCategory: c.riskCategory,
                mode: .trash,
                sizeBytes: c.sizeBytes,
                reason: c.reason
            )
        }
        return DeletionPlan(
            summary: "План очистки (цель \(RUFormat.bytes(targetBytes)))",
            mode: .trash,
            quitRunning: false,
            items: items,
            guardedDescendantPaths: guarded
        )
    }
}
