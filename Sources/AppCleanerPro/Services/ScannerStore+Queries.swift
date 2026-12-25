import Foundation
import SharedCore

extension ScannerStore {
    public var historyTotals: CleanupHistoryTotals {
        CleanupHistoryTotals.summarize(history)
    }

    /// Reclaimed permanently (plus legacy pre-v3.2 records). Never double-counts Trash + Empty Trash.
    public var totalFreedAllTime: Int64 {
        historyTotals.permanentlyFreedBytes + historyTotals.legacyBytes
    }

    public var totalMovedToTrashAllTime: Int64 {
        historyTotals.movedToTrashBytes
    }

    public var totalMeasuredVolumeFreedAllTime: Int64 {
        historyTotals.measuredVolumeDeltaBytes
    }

    public func categoryCount(_ category: SafetyCategory) -> Int { summary.categories[category]?.count ?? 0 }
    public func categoryBytes(_ category: SafetyCategory) -> Int64 { summary.categories[category]?.bytes ?? 0 }
    public func sectionBytes(_ section: ClutterSection) -> Int64 { summary.sectionBytes[section] ?? 0 }
    public func sectionCount(_ section: ClutterSection) -> Int { summary.sectionCounts[section] ?? 0 }

    /// Items for the one-click cleanup. Only what the scanner is sure about: a clone or a doubtful leftover
    /// has another category and is not here.
    public func mustDeleteClutterItems() -> [ClutterItem] {
        clutter.filter { $0.category == .mustDelete && !$0.isProtected && !$0.isOriginalCopy }
    }

    // MARK: - Universal App Internal Data Helpers
    public var totalSafeInternalBytes: Int64 {
        summary.internalBytes[.safeToDelete]?.bytes ?? 0
    }

    public var totalReviewInternalBytes: Int64 {
        summary.internalBytes[.reviewHeavy]?.bytes ?? 0
    }

    public var totalEssentialInternalBytes: Int64 {
        summary.internalBytes[.essentialKeep]?.bytes ?? 0
    }

    public var safeInternalCount: Int {
        summary.internalBytes[.safeToDelete]?.count ?? 0
    }

    public func internalAudit(for app: InstalledAppItem) -> AppInternalAuditGroup? {
        let appStd = app.url.standardizedFileURL.path
        if let byBundle = appInternalAudits.first(where: {
            guard let bp = $0.appBundlePath else { return false }
            return URL(fileURLWithPath: bp).standardizedFileURL.path == appStd
        }) {
            return byBundle
        }
        let lowName = app.name.lowercased()
        let lowBundle = app.bundleID.lowercased()
        return appInternalAudits.first(where: { group in
            let gn = group.appName.lowercased()
            return gn == lowName
                || (gn.count >= 4 && (lowName.contains(gn) || gn.contains(lowName)))
                || (lowBundle.contains("microsoft.word") && gn == "microsoft office")
                || (lowBundle.contains("microsoft.excel") && gn == "microsoft office")
                || (lowBundle.contains("microsoft.powerpoint") && gn == "microsoft office")
                || (lowBundle.contains("microsoft.outlook") && gn == "microsoft office")
                || (lowBundle.contains("microsoft.teams") && gn == "microsoft teams")
                || (lowBundle.contains("google.chrome") && gn == "google chrome")
                || (lowBundle.contains("vscode") && gn == "visual studio code")
        })
    }

    public func allSafeInternalItems() -> [AppInternalDataItem] {
        appInternalAudits.flatMap { $0.items.filter { $0.safety == .safeToDelete } }
    }

    public func cleanSafeInternalData(for group: AppInternalAuditGroup) {
        let safe = group.items
            .filter { $0.safety == .safeToDelete && !VerdictEngine.isHardCriticalPath($0.url.path) }
            .map { (url: $0.url, sizeBytes: $0.sizeBytes) }
        guard !safe.isEmpty else {
            showToast("У «\(group.appName)» нет безопасного кэша для очистки")
            return
        }
        deleteSubpaths(safe, summary: "Безопасная очистка: \(group.appName)", permanent: false)
    }

    public func cleanAllSafeInternalData() {
        let safe = allSafeInternalItems()
            .filter { !VerdictEngine.isHardCriticalPath($0.url.path) }
            .map { (url: $0.url, sizeBytes: $0.sizeBytes) }
        guard !safe.isEmpty else {
            showToast("Безопасного внутреннего мусора не найдено")
            return
        }
        deleteSubpaths(safe, summary: "Безопасная очистка скрытых данных (\(RUFormat.items(safe.count)))", permanent: false)
    }
}
