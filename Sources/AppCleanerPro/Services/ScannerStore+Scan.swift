import Foundation
import SharedCore

extension ScannerStore {
    // MARK: - Saved results

    /// Reads the last scan off the main thread, so the window appears at once however large the file is.
    func loadSavedScan() {
        isLoadingSavedScan = true
        loadPersistedUndoAndQuarantine()
        Task.detached(priority: .userInitiated) { [weak self] in
            let snapshot = ScanCacheStore.load()
            let records = ScanCacheStore.loadScanHistory()
            let cleanups = CleanupService.loadHistory()
            await self?.showSaved(snapshot, records: records, cleanups: cleanups)
            guard let snapshot else { return }

            // Quietly drop what has been removed outside the app since then.
            let missing = Self.missingPaths(in: snapshot)
            let trash = Self.measureTrash()
            await self?.finishLoading(missing: missing, trash: trash)
        }
    }

    private func showSaved(_ snapshot: SavedScanSnapshot?, records: [ScanHistoryRecord], cleanups: [CleanupHistoryEntry]) {
        isLoadingSavedScan = false
        scanHistory = records
        history = cleanups
        // The user may already have started a new scan.
        guard let snapshot, !isScanning, !hasCompletedScan else { return }
        apps = snapshot.apps
        clutter = DuplicateGroupReconciler.normalized(snapshot.clutter)
        steamAudit = snapshot.steamAudit
        localGames = snapshot.localGames
        hiddenHeavyItems = snapshot.hiddenHeavyItems
        appInternalAudits = snapshot.appInternalAudits
        trashBytes = snapshot.trashBytes
        lastScanDate = snapshot.savedAt
        lastScanDuration = snapshot.durationSeconds
        hasCompletedScan = true
        loadedFromCache = true
        refreshTotals()

        // Quietly refresh once on launch if saved scan is stale (> 12h) and Low Power Mode is off.
        if settings.autoRescanWhenStale,
           !ProcessInfo.processInfo.isLowPowerModeEnabled,
           Date().timeIntervalSince(snapshot.savedAt) >= 12 * 3600 {
            startFullScan()
        }
    }

    private func finishLoading(missing: Set<String>, trash: Int64) {
        trashBytes = trash
        guard loadedFromCache, !missing.isEmpty else { return }
        removeFromState(missing)
    }

    nonisolated static func missingPaths(in snapshot: SavedScanSnapshot) -> Set<String> {
        let urls = snapshot.apps.map(\.url) + snapshot.clutter.map(\.url)
            + snapshot.localGames.map(\.url)
            + snapshot.hiddenHeavyItems.map(\.url) + snapshot.appInternalAudits.flatMap(\.items).map(\.url)
        return Set(urls.map(\.standardizedFileURL.path).filter { !MetadataHelper.entryExists(atPath: $0) })
    }

    nonisolated static func measureTrash() -> Int64 {
        MetadataHelper.fastDirectorySizeIncludingHidden(
            at: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
        )
    }

    func persistCurrentScanSnapshot() {
        guard hasCompletedScan else { return }
        let snapshot = SavedScanSnapshot(
            savedAt: lastScanDate ?? Date(),
            durationSeconds: lastScanDuration ?? 0,
            apps: apps,
            clutter: clutter,
            steamAudit: steamAudit,
            localGames: localGames,
            hiddenHeavyItems: hiddenHeavyItems,
            appInternalAudits: appInternalAudits,
            trashBytes: trashBytes
        )
        SnapshotWriter.shared.save(snapshot)
    }

    public func clearSavedScan() {
        SnapshotWriter.shared.clear()
        apps.removeAll()
        clutter.removeAll()
        localGames.removeAll()
        hiddenHeavyItems.removeAll()
        appInternalAudits.removeAll()
        growth.removeAll()
        steamAudit = .empty
        hasCompletedScan = false
        loadedFromCache = false
        lastScanDate = nil
        lastScanDuration = nil
        refreshTotals()
        showToast("Сохранённый скан очищен")
    }

    // MARK: - Full scan

    private struct ScanResult: Sendable {
        let snapshot: SavedScanSnapshot
        let sizeIndex: ScanSizeIndex
        let observedCacheSizes: [String: Int64]
        let scopeFDA: Bool
        let historyRecord: ScanHistoryRecord
        let growth: [ScanGrowthItem]
        let growthScopeMismatchNote: String?
    }

    public func startFullScan() {
        guard !isScanning else { return }
        let flag = CancelFlag()
        let currentSettings = settings
        let startMutationVersion = diskMutationVersion
        let startConsentEpoch = PrivacyHistoryCoordinator.shared.currentState().epoch
        scanFlag = flag
        isScanning = true
        isStoppingScan = false
        scanProgress = 0.02
        scanPhase = "Подготовка к полному сканированию Mac..."
        scannedCount = 0
        hasFullDiskAccess = CleanupService.hasFullDiskAccess()

        let store = WeakRef(self)
        Task.detached(priority: .userInitiated) {
            let result = Self.performScan(settings: currentSettings, flag: flag) { phase, count, fraction in
                Task { @MainActor in store.value?.showProgress(phase: phase, count: count, fraction: fraction) }
            }
            await store.value?.finishScan(
                result,
                startMutationVersion: startMutationVersion,
                startConsentEpoch: startConsentEpoch
            )
        }
    }

    /// The scan really ends when the background work notices the flag; until then the button says "stopping".
    /// Results of a stopped scan are thrown away. They used to replace the good ones, on screen and on disk.
    public func cancelScan() {
        guard isScanning else { return }
        scanFlag?.cancel()
        isStoppingScan = true
        scanPhase = "Останавливаю сканирование..."
    }

    private func showProgress(phase: String, count: Int, fraction: Double) {
        guard isScanning, !isStoppingScan else { return }
        scanPhase = phase
        scannedCount = count
        // Parallel workers report out of order, and a bar that jumps back looks broken.
        scanProgress = max(scanProgress, fraction)
    }

    private func finishScan(_ result: ScanResult?, startMutationVersion: Int, startConsentEpoch: Int) {
        scanFlag = nil
        isScanning = false
        isStoppingScan = false
        guard let result else {
            scanPhase = "Сканирование остановлено"
            scanProgress = 0
            showToast("Сканирование остановлено, прежние результаты сохранены")
            return
        }
        // Discard stale scan BEFORE saving or publishing if a deletion/Undo mutated files mid-scan (`#25`).
        guard diskMutationVersion == startMutationVersion else {
            scanPhase = "Снимок устарел из-за удаления во время скана"
            scanProgress = 0
            showToast("Во время сканирования изменялись файлы — устаревший результат отклонён, запустите скан повторно")
            return
        }

        scanGeneration += 1
        let snapshot = result.snapshot
        SnapshotWriter.shared.save(snapshot)
        let sizeIndex = result.sizeIndex
        let observedCaches = result.observedCacheSizes
        let scopeFDA = result.scopeFDA
        let historyRecord = result.historyRecord
        Task.detached(priority: .utility) { [weak self] in
            ScanGrowth.save(sizeIndex)
            ScanCacheStore.appendScanHistory(historyRecord)
            let updatedHistory = ScanCacheStore.loadScanHistory()
            let freeBytes = DiskOverview.readCurrentVolume().freeBytes
            // Single serialized owner with monotonic consentEpoch: if user revoked/cleared Replay mid-scan,
            // `commitScan` returns nil and NEVER creates key or archives on disk (`#19`).
            let committed = PrivacyHistoryCoordinator.shared.commitScan(
                epoch: startConsentEpoch,
                sizeIndex: sizeIndex,
                scopeFDA: scopeFDA,
                freeBytes: freeBytes,
                observedCacheSizes: observedCaches
            )
            await self?.applyPostScanHistory(
                history: updatedHistory,
                committed: committed,
                expectedEpoch: startConsentEpoch
            )
        }

        apps = snapshot.apps
        clutter = snapshot.clutter
        steamAudit = snapshot.steamAudit
        localGames = snapshot.localGames
        appInternalAudits = snapshot.appInternalAudits
        hiddenHeavyItems = snapshot.hiddenHeavyItems
        trashBytes = snapshot.trashBytes
        lastScanDuration = snapshot.durationSeconds
        lastScanDate = snapshot.savedAt
        growth = result.growth
        growthScopeMismatchNote = result.growthScopeMismatchNote
        loadedFromCache = false
        hasCompletedScan = true
        scanProgress = 1.0
        scanPhase = "Сканирование завершено"
        refreshTotals()
        SoundEngine.shared.trigger(.scan, operationID: "scan-\(scanGeneration)", settings: settings)
        showToast(String(format: "Скан завершён за %.1f сек и сохранён", snapshot.durationSeconds))
    }

    private func applyPostScanHistory(
        history: [ScanHistoryRecord],
        committed: (timeline: StorageTimelineArchive, regrowth: RegrowthArchive, keyData: Data)?,
        expectedEpoch: Int
    ) {
        scanHistory = history
        if let committed {
            applyTimelineCommit(
                snapshots: committed.timeline.snapshots,
                regrowth: committed.regrowth,
                keyData: committed.keyData,
                expectedEpoch: expectedEpoch
            )
        }
    }

    nonisolated private static func performScan(
        settings: AppSettings,
        flag: CancelFlag,
        report: @escaping @Sendable (_ phase: String, _ count: Int, _ fraction: Double) -> Void
    ) -> ScanResult? {
        let startedAt = Date()
        let throttle = ProgressThrottle()
        let isCancelled: @Sendable () -> Bool = { flag.isCancelled }
        DirectorySizeCache.shared.beginSession()
        defer { DirectorySizeCache.shared.endSession() }

        let foundApps = AppScanner().scanAllApps(
            settings: settings,
            onProgress: { if throttle.shouldPass() { report($0.phase, $0.scannedCount, $0.fraction * 0.55) } },
            isCancelled: isCancelled
        )
        if flag.isCancelled { return nil }

        let foundClutter = DeepDiskScanner().scanAll(
            installedApps: foundApps,
            settings: settings,
            onProgress: { report($0.phase, foundApps.count + $0.scannedCount, 0.55 + $0.fraction * 0.35) },
            isCancelled: isCancelled
        )
        if flag.isCancelled { return nil }

        report("Анализ скрытых данных всех приложений, игр и Steam...", foundApps.count + foundClutter.count, 0.90)
        let steam = HiddenDataScanner.scanSteam()
        let games = HiddenDataScanner.scanLocalGames(installedApps: foundApps, isCancelled: isCancelled)
        let audits = HiddenDataScanner.scanAllAppsInternalData(installedApps: foundApps, isCancelled: isCancelled)
        let heavy = HiddenDataScanner.scanHiddenHeavyItems(isCancelled: isCancelled)
        let trash = measureTrash()
        if flag.isCancelled { return nil }

        let snapshot = SavedScanSnapshot(
            savedAt: Date(),
            durationSeconds: Date().timeIntervalSince(startedAt),
            apps: foundApps,
            clutter: foundClutter,
            steamAudit: steam,
            localGames: games,
            hiddenHeavyItems: heavy,
            appInternalAudits: audits,
            trashBytes: trash
        )

        let fdaNow = CleanupService.hasFullDiskAccess()
        let volUUID = VolumeSampler.readFreshVolumeInfo(atMountPath: "/").volumeUUID
        let sizes = ScanSizeIndex(snapshot: snapshot, scopeFDA: fdaNow, volumeAlias: volUUID)
        let growthCheck = ScanGrowth.load().map { ScanGrowth.compareWithScope(previous: $0, current: sizes) }

        // Collect ONLY proven cache/log paths observed in this scan (including small/0-byte caches, `#27`).
        var observedCaches: [String: Int64] = [:]
        for app in foundApps {
            for file in app.relatedFiles where file.provenance.isProven && file.riskCategory == .cacheOrLog {
                observedCaches[file.url.standardizedFileURL.path] = max(0, file.sizeBytes)
            }
        }
        for item in foundClutter where item.section == .cachesAndDev {
            observedCaches[item.url.standardizedFileURL.path] = max(0, item.sizeBytes)
        }

        let totals = ScanSummary(apps: foundApps, clutter: foundClutter, audits: [], localGames: games)
        let historyRecord = ScanHistoryRecord(
            date: snapshot.savedAt,
            durationSeconds: snapshot.durationSeconds,
            appsCount: foundApps.count,
            clutterCount: foundClutter.count,
            reclaimableBytes: (totals.reclaimable[.mustDelete] ?? 0) + (totals.reclaimable[.recommended] ?? 0),
            freeDiskBytes: DiskOverview.readCurrentVolume().freeBytes
        )
        return ScanResult(
            snapshot: snapshot,
            sizeIndex: sizes,
            observedCacheSizes: observedCaches,
            scopeFDA: fdaNow,
            historyRecord: historyRecord,
            growth: growthCheck?.items ?? [],
            growthScopeMismatchNote: growthCheck?.scopeMismatchNote
        )
    }

    // MARK: - Partial refreshes

    public func refreshHiddenAndSteam() {
        guard !isRefreshingHidden, !isScanning else { return }
        isRefreshingHidden = true
        let currentApps = apps
        Task.detached(priority: .userInitiated) { [weak self] in
            DirectorySizeCache.shared.beginSession()
            defer { DirectorySizeCache.shared.endSession() }
            let steam = HiddenDataScanner.scanSteam()
            let games = HiddenDataScanner.scanLocalGames(installedApps: currentApps)
            let audits = HiddenDataScanner.scanAllAppsInternalData(installedApps: currentApps)
            let heavy = HiddenDataScanner.scanHiddenHeavyItems()
            await self?.applyHidden(steam: steam, localGames: games, audits: audits, heavy: heavy, trash: Self.measureTrash())
        }
    }

    private func applyHidden(steam: SteamAuditResult, localGames games: [LocalGameItem], audits: [AppInternalAuditGroup], heavy: [HiddenDataItem], trash: Int64) {
        isRefreshingHidden = false
        steamAudit = steam
        localGames = games
        appInternalAudits = audits
        hiddenHeavyItems = heavy
        trashBytes = trash
        refreshTotals()
        persistCurrentScanSnapshot()
    }

    public func refreshTrashSize() {
        Task.detached(priority: .utility) { [weak self] in
            let size = Self.measureTrash()
            await self?.setTrashSize(size)
        }
    }

    /// Targeted low-cost refresh triggered by `WorkspaceChangeWatcher` (FSEvents).
    /// Inspects only the specific changed `.app` bundles instead of rescanning all 90+ apps.
    func refreshForWorkspaceChanges(_ changes: WorkspaceChangeWatcher.ChangeSet) {
        guard settings.smartWatchEnabled, !isScanning, !isDeleting else { return }
        guard !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        let currentSettings = settings
        let previousPaths = Set(apps.map { $0.url.standardizedFileURL.path })
        let currentApps = apps

        Task.detached(priority: .utility) { [weak self] in
            DirectorySizeCache.shared.beginSession()
            defer { DirectorySizeCache.shared.endSession() }

            var updatedApps: [InstalledAppItem]?
            var updatedGames: [LocalGameItem]?
            var updatedInstallers: [ClutterItem]?

            if !changes.changedAppURLs.isEmpty {
                let scanner = AppScanner()
                var merged = currentApps
                for url in changes.changedAppURLs {
                    let std = url.standardizedFileURL.path
                    DirectorySizeCache.shared.invalidate(path: std)
                    merged.removeAll { $0.url.standardizedFileURL.path == std }
                    if MetadataHelper.entryExists(atPath: std), !MetadataHelper.isSymbolicLink(at: url) {
                        let inspected = scanner.inspectSingleApp(at: url, settings: currentSettings)
                        merged.append(inspected)
                    }
                }
                merged.sort { lhs, rhs in
                    if lhs.category.sortRank != rhs.category.sortRank {
                        return lhs.category.sortRank < rhs.category.sortRank
                    }
                    return lhs.totalBytes > rhs.totalBytes
                }
                updatedApps = merged
                if changes.gamesChanged {
                    updatedGames = HiddenDataScanner.scanLocalGames(installedApps: merged)
                }
            } else if changes.appsDirectoryNeedsDiscovery {
                let foundApps = AppScanner().scanAllApps(settings: currentSettings)
                updatedApps = foundApps
                if changes.gamesChanged {
                    updatedGames = HiddenDataScanner.scanLocalGames(installedApps: foundApps)
                }
            } else if changes.gamesChanged {
                updatedGames = HiddenDataScanner.scanLocalGames(installedApps: currentApps)
            }

            if changes.downloadsChanged {
                let baseApps = updatedApps ?? currentApps
                updatedInstallers = DeepDiskScanner().scanInstallers(installedApps: baseApps)
            }

            await self?.applyWorkspaceRefresh(
                apps: updatedApps,
                games: updatedGames,
                installers: updatedInstallers,
                previousAppPaths: previousPaths
            )
        }
    }

    private func applyWorkspaceRefresh(
        apps newApps: [InstalledAppItem]?,
        games newGames: [LocalGameItem]?,
        installers newInstallers: [ClutterItem]?,
        previousAppPaths: Set<String>
    ) {
        guard !isScanning else { return }
        if let newApps {
            apps = newApps
            let added = newApps.first { !$0.isSystemApp && !previousAppPaths.contains($0.url.standardizedFileURL.path) }
            if let added, !previousAppPaths.isEmpty {
                showToast("Обнаружено новое приложение: \(added.name)")
            }
        }
        if let newGames {
            localGames = newGames
        }
        if let newInstallers {
            let kept = clutter.filter { $0.section != .installers }
            clutter = (kept + newInstallers).sorted { lhs, rhs in
                if lhs.category.sortRank != rhs.category.sortRank {
                    return lhs.category.sortRank < rhs.category.sortRank
                }
                return lhs.sizeBytes > rhs.sizeBytes
            }
        }
        refreshTotals()
        persistCurrentScanSnapshot()
    }

    private func setTrashSize(_ size: Int64) { trashBytes = size }

    public func inspectDroppedURLs(_ urls: [URL]) {
        guard let first = urls.first(where: { $0.pathExtension.lowercased() == "app" }) else {
            showToast("Перетащите файл приложения с расширением .app")
            return
        }
        let currentSettings = settings
        Task.detached(priority: .userInitiated) { [weak self] in
            let inspected = AppScanner().inspectSingleApp(at: first, settings: currentSettings)
            await self?.inspect(inspected)
        }
    }

    private func inspect(_ app: InstalledAppItem) { inspectedApp = app }

    /// Recomputes everything derived from the results. Called once after each change.
    func refreshTotals() {
        appDependencyIndex = AppDependencyIndex(apps: apps, appGroupsProvider: { _ in [] })
        summary = ScanSummary(apps: apps, clutter: clutter, audits: appInternalAudits, localGames: localGames)
        diskOverview = DiskOverview.readCurrentVolume(
            mustDeleteBytes: summary.reclaimable[.mustDelete] ?? 0,
            recommendedBytes: summary.reclaimable[.recommended] ?? 0,
            reviewBytes: summary.reclaimable[.review] ?? 0
        )
    }
}

/// Writes `last-scan.json` in strict monotonic order so a slow older write can never land after a newer one (`#25`).
final class SnapshotWriter: @unchecked Sendable {
    static let shared = SnapshotWriter()
    private let queue = DispatchQueue(label: "com.appcleanerpro.snapshot", qos: .utility)
    private let lock = NSLock()
    private var version: Int = 0

    func save(_ snapshot: SavedScanSnapshot) {
        lock.lock()
        version += 1
        let myVersion = version
        lock.unlock()
        queue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let current = (myVersion == self.version)
            self.lock.unlock()
            guard current else { return }
            ScanCacheStore.save(snapshot)
        }
    }

    func clear() {
        lock.lock()
        version += 1
        let myVersion = version
        lock.unlock()
        queue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let current = (myVersion == self.version)
            self.lock.unlock()
            guard current else { return }
            ScanCacheStore.clear()
        }
    }
}
