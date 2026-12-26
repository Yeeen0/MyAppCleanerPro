import Foundation
import SharedCore

extension ScannerStore {
    func configureSmartDeleteWatcher() {
        let watcher = SmartDeleteWatcher { [weak self] trashedURL in
            Task.detached(priority: .userInitiated) {
                guard let inspected = AppScanner().inspectTrashedApp(at: trashedURL) else { return }
                await self?.presentTrashedApp(inspected, activate: true)
            }
        }
        smartDeleteWatcher = watcher
        if settings.smartDeleteEnabled { watcher.start() }
        smartDeleteActive = watcher.isRunning
    }

    func configureWorkspaceWatcher() {
        let watcher = WorkspaceChangeWatcher { [weak self] changes in
            Task { @MainActor in
                self?.refreshForWorkspaceChanges(changes)
            }
        }
        workspaceWatcher = watcher
        if settings.smartWatchEnabled { watcher.start() }
        smartWatchActive = watcher.isRunning
    }

    private func presentTrashedApp(_ app: InstalledAppItem?, activate: Bool = false) {
        guard let app else {
            showToast("В Корзине нет приложений с оставшимися хвостами")
            return
        }
        smartDeleteApp = app
        if activate { bringMainWindowToFront() }
    }

    public func updateSettings(_ mutate: (inout AppSettings) -> Void) {
        var next = settings
        mutate(&next)
        settings = next
        AppSettingsStore.save(next)

        if let watcher = smartDeleteWatcher {
            if next.smartDeleteEnabled {
                watcher.start()
            } else {
                watcher.stop()
            }
            smartDeleteActive = watcher.isRunning
        }

        if let watcher = workspaceWatcher {
            if next.smartWatchEnabled {
                watcher.start()
            } else {
                watcher.stop()
            }
            smartWatchActive = watcher.isRunning
        }

        reevaluateAllAppsProtection()
        persistCurrentScanSnapshot()
    }

    public func toggleUserProtection(for app: InstalledAppItem) {
        let std = app.url.standardizedFileURL.path
        updateSettings { s in
            if let idx = s.userProtectedPaths.firstIndex(where: { URL(fileURLWithPath: $0).standardizedFileURL.path == std }) {
                s.userProtectedPaths.remove(at: idx)
            } else {
                s.userProtectedPaths.append(std)
            }
        }
        let lockedNow = settings.isUserProtected(path: std)
        SoundEngine.shared.trigger(.lock, operationID: "lock-\(UUID().uuidString)", settings: settings)
        showToast(lockedNow ? "🔒 «\(app.name)» защищено от удаления" : "🔓 Защита снята с «\(app.name)»")
    }

    public func addUserProtectedApp(url: URL) {
        let std = url.standardizedFileURL.path
        guard url.pathExtension.lowercased() == "app" else { return }
        if !settings.isUserProtected(path: std) {
            updateSettings { $0.userProtectedPaths.append(std) }
            showToast("🔒 Добавлено в защиту: \(url.deletingPathExtension().lastPathComponent)")
        }
    }

    public func removeUserProtectedPath(_ path: String) {
        let std = URL(fileURLWithPath: path).standardizedFileURL.path
        updateSettings { s in
            s.userProtectedPaths.removeAll { URL(fileURLWithPath: $0).standardizedFileURL.path == std }
        }
    }

    func reevaluateAllAppsProtection() {
        for idx in apps.indices {
            let old = apps[idx]
            let userLocked = settings.isUserProtected(path: old.url.path)
            // Thresholds must match the scan; without the user's value every toggle reset the list to 90 days.
            let verdict = VerdictEngine.evaluateApp(
                name: old.name, bundleID: old.bundleID, url: old.url,
                architecture: old.architecture, isSystemApp: old.isSystemApp,
                isRunning: old.isRunning, isInDownloads: old.isInDownloads,
                appBundleBytes: old.appBundleBytes, supportDataBytes: old.supportDataBytes,
                cacheBytes: old.cacheBytes, totalBytes: old.totalBytes,
                unusedDays: old.unusedDays, ageDays: old.ageDays,
                useCount: old.useCount, hasLaunchItems: old.hasLaunchItems,
                userLocked: userLocked, protectRunningApps: settings.protectRunningApps,
                unusedThresholdDays: settings.unusedAppDaysThreshold
            )
            let updatedFiles = old.relatedFiles.map { f in
                let fp = verdict.isHardProtected || VerdictEngine.isHardCriticalPath(f.url.path)
                return RelatedFileItem(
                    url: f.url,
                    kind: f.kind,
                    sizeBytes: f.sizeBytes,
                    isSelected: fp ? false : f.isSelected,
                    isProtected: fp,
                    provenance: f.provenance,
                    riskCategory: f.riskCategory,
                    sharedOtherOwners: f.sharedOtherOwners
                )
            }
            apps[idx] = InstalledAppItem(
                name: old.name, bundleID: old.bundleID, version: old.version, url: old.url,
                architecture: old.architecture, isSystemApp: old.isSystemApp, isRunning: old.isRunning,
                isProtected: verdict.isProtected, isHardProtected: verdict.isHardProtected,
                isInDownloads: old.isInDownloads, isUserLocked: userLocked,
                isAlreadyInTrash: old.isAlreadyInTrash, hasLiveSiblingCopy: old.hasLiveSiblingCopy,
                appBundleBytes: old.appBundleBytes,
                supportDataBytes: old.supportDataBytes, cacheBytes: old.cacheBytes,
                totalBytes: old.totalBytes, lastUsedDate: old.lastUsedDate, dateAdded: old.dateAdded,
                useCount: old.useCount, unusedDays: old.unusedDays, ageDays: old.ageDays,
                category: verdict.category, verdictReason: verdict.reason, tags: verdict.tags,
                relatedFiles: updatedFiles
            )
        }
        refreshTotals()
    }

    public func checkTrashNow() {
        Task.detached(priority: .userInitiated) { [weak self] in
            let found = AppScanner().scanTrashForAppsWithLeftovers()
            await self?.presentTrashedApp(found.first)
        }
    }
}
