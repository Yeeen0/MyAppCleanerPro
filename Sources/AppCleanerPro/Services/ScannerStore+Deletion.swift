import Foundation
import SharedCore

/// Compact per-transaction delta for Undo (stores ONLY items touched by that deletion, never full scan array copies).
struct UndoStateDelta: Sendable {
    var removedApps: [InstalledAppItem] = []
    var modifiedAppsBefore: [InstalledAppItem] = []
    var removedClutter: [ClutterItem] = []
    var removedHidden: [HiddenDataItem] = []
    var modifiedAuditsBefore: [AppInternalAuditGroup] = []
    var removedSteamGames: [SteamGameItem] = []
    var removedSteamInternals: [HiddenDataItem] = []
    var removedLocalGames: [LocalGameItem] = []

    var isEmpty: Bool {
        removedApps.isEmpty && modifiedAppsBefore.isEmpty && removedClutter.isEmpty
            && removedHidden.isEmpty && modifiedAuditsBefore.isEmpty
            && removedSteamGames.isEmpty && removedSteamInternals.isEmpty && removedLocalGames.isEmpty
    }
}

/// One undoable deletion (standard ~/.Trash batch and/or private root quarantine batch).
public struct UndoEntry: Identifiable, Sendable {
    public let id: UUID
    public let planID: UUID?
    public let date: Date
    public let summary: String
    public let batch: TrashBatch?
    public let quarantineBatchID: UUID?
    let generation: Int
    let delta: UndoStateDelta?

    init(
        id: UUID,
        planID: UUID? = nil,
        date: Date = Date(),
        summary: String,
        batch: TrashBatch?,
        quarantineBatchID: UUID?,
        generation: Int,
        delta: UndoStateDelta?
    ) {
        self.id = id
        self.planID = planID
        self.date = date
        self.summary = summary
        self.batch = batch
        self.quarantineBatchID = quarantineBatchID
        self.generation = generation
        self.delta = delta
    }

    public var isTrashRestorable: Bool {
        guard let batch else { return false }
        return batch.records.contains {
            MetadataHelper.entryExists(atPath: $0.trashedURL.path)
                && !MetadataHelper.entryExists(atPath: $0.originalURL.path)
        }
    }

    public var isRestorable: Bool {
        isTrashRestorable || quarantineBatchID != nil
    }

    public func isRestorable(activeQuarantineIDs: Set<UUID>, hasLoadedQuarantine: Bool) -> Bool {
        if isTrashRestorable { return true }
        guard let qID = quarantineBatchID else { return false }
        if !hasLoadedQuarantine { return true }
        return activeQuarantineIDs.contains(qID)
    }
}

/// Combines persisted Trash+Quarantine entries with live root quarantine records into a single
/// chronologically ordered Undo stack (`#11`) so mixed Trash+Quarantine survives restarts as ONE command.
public enum UndoStackMerger {
    public static func merge(
        persisted: [PersistedTrashUndoEntry],
        quarantine: [QuarantineBatchRecord],
        maxEntries: Int = 20
    ) -> [UndoEntry] {
        let activeQIDs = Set(quarantine.filter { !$0.activeItems.isEmpty }.map(\.id))
        var linkedQIDs = Set<UUID>()
        var combined: [UndoEntry] = []

        for entry in persisted {
            if let qID = entry.quarantineBatchID {
                linkedQIDs.insert(qID)
            }
            let liveBatch = entry.isTrashRestorable ? entry.toTrashBatch() : nil
            let liveQID = entry.quarantineBatchID.flatMap { activeQIDs.contains($0) ? $0 : nil }
            guard liveBatch != nil || liveQID != nil else { continue }
            combined.append(UndoEntry(
                id: entry.id,
                planID: entry.planID,
                date: entry.date,
                summary: entry.summary,
                batch: liveBatch,
                quarantineBatchID: liveQID,
                generation: -1,
                delta: nil
            ))
        }

        for qBatch in quarantine where !qBatch.activeItems.isEmpty && !linkedQIDs.contains(qBatch.id) {
            combined.append(UndoEntry(
                id: qBatch.id,
                planID: nil,
                date: qBatch.createdAt,
                summary: qBatch.summary,
                batch: nil,
                quarantineBatchID: qBatch.id,
                generation: -1,
                delta: nil
            ))
        }

        combined.sort { lhs, rhs in
            if lhs.date != rhs.date { return lhs.date < rhs.date }
            return lhs.id.uuidString < rhs.id.uuidString
        }
        return Array(combined.suffix(maxEntries))
    }
}

extension ScannerStore {
    // MARK: - Pipeline

    /// Executes an immutable `DeletionPlan` snapshot built prior to user confirmation.
    public func execute(_ plan: DeletionPlan) {
        executePlans([plan])
    }

    /// Executes one or more strictly separated `DeletionPlan` snapshots in sequence (e.g., Trash vs ~/.Trash permanent).
    public func executePlans(_ rawPlans: [DeletionPlan]) {
        guard !isMutatingFiles else {
            showToast("Операция с файлами уже выполняется. Дождитесь завершения или нажмите «Остановить».")
            return
        }
        let plans = rawPlans.filter { !$0.isEmpty }
        guard !plans.isEmpty else {
            if !rawPlans.isEmpty {
                lastTrashError = "Все выбранные объекты защищены: это компоненты macOS, папки верхнего уровня или последняя копия файла. Удалять их нельзя."
            }
            return
        }

        let allNames = plans.flatMap { $0.items.map { $0.url.lastPathComponent } }
        smartDeleteWatcher?.suppress(filenames: allNames)
        let helper = HelperLocator.path()
        let jobs = plans.map { $0.toJob(helperPath: helper) }
        let totalItems = jobs.reduce(0) { $0 + $1.targets.count }
        let firstJob = jobs[0]
        if firstJob.permanent {
            SoundEngine.shared.trigger(.commit, operationID: firstJob.plan?.id.uuidString ?? UUID().uuidString, settings: settings)
        }

        let flag = CancelFlag()
        deleteFlag = flag
        receiptResampleTask?.cancel()
        receiptResampleTask = nil
        latestReceipt = nil
        isDeleting = true
        isStoppingDeletion = false
        deletion = DeletionProgress(
            label: firstJob.permanent ? "Удаление навсегда..." : "Перемещение в Корзину...",
            fraction: 0.02,
            totalCount: totalItems,
            currentItem: firstJob.targets.first?.url.lastPathComponent ?? ""
        )

        let startConsentEpoch = PrivacyHistoryCoordinator.shared.currentState().epoch
        let store = WeakRef(self)
        Task.detached(priority: .userInitiated) {
            var completedRuns: [(DeletionReport, DeletionJob)] = []
            for job in jobs {
                if flag.isCancelled { break }
                // Security invariant (#15): NEVER proceed to a subsequent permanent deletion plan
                // if a preceding job in the same sequence failed or was cancelled.
                if job.permanent, let prev = completedRuns.last, (!prev.0.errors.isEmpty || prev.0.wasCancelled) {
                    break
                }
                let report = DeletionRunner.run(
                    job,
                    isCancelled: { flag.isCancelled },
                    onPhase: { label, total in
                        Task { @MainActor in store.value?.showDeletionPhase(label, total: total) }
                    },
                    onProgress: { progress in
                        Task { @MainActor in store.value?.showDeletionProgress(progress) }
                    }
                )
                completedRuns.append((report, job))
            }
            await store.value?.finishDeletions(completedRuns, startConsentEpoch: startConsentEpoch)
        }
    }

    func delete(
        _ targets: [DeletionJob.Target],
        summary: String,
        permanent: Bool = false,
        quitRunning: Bool = true
    ) {
        let mode: DeletionMode = permanent ? .permanentDelete : .trash
        let items = targets.map { t in
            DeletionPlanItem(
                url: t.url,
                kindLabel: "Объект",
                provenance: .proven(summary),
                riskCategory: .userFile,
                mode: mode,
                sizeBytes: t.sizeBytes,
                isProtected: t.isProtected,
                reason: summary
            )
        }
        let plan = DeletionPlan(summary: summary, mode: mode, quitRunning: quitRunning, items: items)
        guard !plan.isEmpty else {
            if !targets.isEmpty {
                lastTrashError = "Все выбранные объекты защищены: это компоненты macOS, папки верхнего уровня или последняя копия файла. Удалять их нельзя."
            }
            return
        }
        execute(plan)
    }

    /// Asks the running deletion to stop after the current item. `isDeleting` stays true until it really has:
    /// before, a second deletion could start while the root helper was still working on the first one.
    public func cancelActiveDeletion() {
        guard isDeleting else { return }
        deleteFlag?.cancel()
        isStoppingDeletion = true
        deletion.label = "Останавливаю после текущего файла..."
    }

    private func showDeletionPhase(_ label: String, total: Int) {
        guard isDeleting, !isStoppingDeletion else { return }
        deletion = DeletionProgress(label: label, fraction: 0.05, totalCount: total)
    }

    private func showDeletionProgress(_ progress: PrivilegedDeleteProgress) {
        guard isDeleting, !isStoppingDeletion else { return }
        deletion = DeletionProgress(
            label: progress.phase, fraction: progress.fraction, currentIndex: progress.currentIndex,
            totalCount: progress.totalCount, currentItem: progress.currentItemName, completedBytes: progress.completedBytes
        )
    }

    private func finishDeletions(_ runs: [(DeletionReport, DeletionJob)], startConsentEpoch: Int) {
        isDeleting = false
        isStoppingDeletion = false
        deleteFlag = nil
        deletion = DeletionProgress()

        var allRemoved = Set<String>()
        var allErrors: [String] = []
        var anyNeedsFDA = false
        var newReceipts: [OperationReceipt] = []

        for (report, job) in runs {
            let now = Date()
            let trashBatch = report.trashed.isEmpty ? nil : TrashBatch(date: now, summary: job.summary, records: report.trashed)
            var linkedUndoID: UUID? = nil
            if trashBatch != nil || report.quarantineBatchID != nil {
                let delta = captureUndoDelta(for: report.removedPaths)
                let entryID = trashBatch?.id ?? report.quarantineBatchID ?? UUID()
                linkedUndoID = entryID
                undoStack.append(UndoEntry(
                    id: entryID,
                    planID: job.plan?.id,
                    date: now,
                    summary: job.summary,
                    batch: trashBatch,
                    quarantineBatchID: report.quarantineBatchID,
                    generation: scanGeneration,
                    delta: delta.isEmpty ? nil : delta
                ))
                if undoStack.count > 20 { undoStack.removeFirst() }
            }

            let targetCount = job.targets.count
            let succeeded = report.trashed.count + report.quarantinedCount + report.permanentlyDeletedCount
            let itemErrorsCount = report.operationError != nil
                ? max(0, report.errors.count - 1)
                : report.errors.count
            let remaining = max(0, targetCount - succeeded - report.absentCount - report.stubCount - itemErrorsCount)
            let itemNames = report.removedPaths.map { URL(fileURLWithPath: $0).lastPathComponent }.sorted()
            let receipt = OperationReceipt(
                planID: job.plan?.id ?? UUID(),
                undoEntryID: linkedUndoID,
                summary: job.summary,
                mode: job.permanent ? .permanentDelete : (report.quarantinedCount > 0 && report.trashed.isEmpty ? .rootQuarantine : .trash),
                movedToTrash: report.trashed.count,
                quarantined: report.quarantinedCount,
                permanentlyDeleted: report.permanentlyDeletedCount,
                absentCount: report.absentCount,
                failed: itemErrorsCount,
                skipped: report.stubCount,
                remaining: remaining,
                processedAllocatedBytes: report.freedBytes,
                observations: report.volumeObservations,
                cancelled: report.wasCancelled,
                needsFDA: report.needsFDA,
                operationError: report.operationError,
                itemNames: itemNames,
                errorSamples: Array(report.errors.prefix(8))
            )
            newReceipts.append(receipt)

            allRemoved.formUnion(report.removedPaths)
            allErrors.append(contentsOf: report.errors)
            anyNeedsFDA = anyNeedsFDA || report.needsFDA
        }

        // After any permanent deletion (including emptyTrash), prune Undo Trash records whose trashed file is gone (`#12`).
        if runs.contains(where: { $0.1.permanent && $0.0.permanentlyDeletedCount > 0 }) {
            pruneVanishedTrashUndoRecords()
        }

        if !newReceipts.isEmpty {
            receipts.insert(contentsOf: newReceipts.reversed(), at: 0)
            if receipts.count > 40 { receipts = Array(receipts.prefix(40)) }
            OperationReceiptStore.saveSerialized(receipts)
            if let mostRecent = newReceipts.last {
                latestReceipt = mostRecent
                scheduleSinglePostOpResample(for: mostRecent)
            }
        }

        persistUndoJournal()
        refreshQuarantineBatches()
        removeFromState(allRemoved)
        history = CleanupService.loadHistory()
        if !allRemoved.isEmpty {
            let anyFailed = !allErrors.isEmpty
            let anyCancelled = runs.contains(where: { $0.0.wasCancelled })
            if !anyFailed && !anyCancelled {
                let cue: SoundCueKind = runs.contains(where: { $0.1.permanent && $0.0.permanentlyDeletedCount > 0 }) ? .delete : .trash
                let opID = newReceipts.last?.planID.uuidString ?? UUID().uuidString
                SoundEngine.shared.trigger(cue, operationID: opID, settings: settings)
            }

            if settings.storageTimelineEnabled {
                // Track regrowth ONLY for proven caches/logs (`#27`), with consentEpoch guard (`#19`).
                let provenCaches: [(path: String, cleanedBytes: Int64)] = runs.flatMap { report, job -> [(String, Int64)] in
                    guard let planItems = job.plan?.items else { return [] }
                    return planItems.compactMap { item in
                        let std = item.url.standardizedFileURL.path
                        guard report.removedPaths.contains(std),
                              item.provenance.isProven,
                              item.riskCategory == .cacheOrLog,
                              item.sizeBytes >= 5_000_000 else { return nil }
                        return (std, item.sizeBytes)
                    }
                }
                if !provenCaches.isEmpty {
                    let fdaNow = hasFullDiskAccess
                    let storeRef = WeakRef(self)
                    Task.detached(priority: .utility) {
                        let entries: [(path: String, cleanedBytes: Int64, remainderBytes: Int64)] = provenCaches.map { pair in
                            let rem: Int64 = MetadataHelper.entryExists(atPath: pair.path)
                                ? MetadataHelper.fastDirectorySizeIncludingHidden(at: URL(fileURLWithPath: pair.path))
                                : 0
                            return (pair.path, pair.cleanedBytes, rem)
                        }
                        if let updated = PrivacyHistoryCoordinator.shared.commitCacheCleanup(
                            epoch: startConsentEpoch,
                            entries: entries,
                            scopeFDA: fdaNow
                        ) {
                            await storeRef.value?.applyRegrowthArchive(updated, expectedEpoch: startConsentEpoch)
                        }
                    }
                }
            }
        }

        if !allErrors.isEmpty && newReceipts.isEmpty {
            lastTrashNeedsFDA = anyNeedsFDA
            lastTrashError = allErrors.prefix(12).joined(separator: "\n")
                + (allErrors.count > 12 ? "\n…и ещё \(allErrors.count - 12)" : "")
        }

        if runs.count == 1, let first = runs.first, newReceipts.isEmpty {
            announce(first.0, permanent: first.1.permanent)
        }
    }

    private var activeQuarantineIDs: Set<UUID> {
        Set(quarantineBatches.filter { !$0.activeItems.isEmpty }.map(\.id))
    }

    func isEntryRestorable(_ entry: UndoEntry) -> Bool {
        entry.isRestorable(activeQuarantineIDs: activeQuarantineIDs, hasLoadedQuarantine: hasLoadedQuarantineBatches)
    }

    public var topRestorableUndoID: UUID? {
        undoStack.last(where: { isEntryRestorable($0) })?.id
    }

    public func canUndoReceipt(_ receipt: OperationReceipt) -> Bool {
        guard !isMutatingFiles, let undoID = receipt.undoEntryID else { return false }
        return topRestorableUndoID == undoID
    }

    public func undoReceipt(_ receipt: OperationReceipt) {
        guard let undoID = receipt.undoEntryID else {
            showToast("Эта операция не поддерживает возврат")
            return
        }
        latestReceipt = nil
        presentedReceipt = nil
        undoLastDeletion(expectedID: undoID)
    }

    public func resampleReceipt(_ receipt: OperationReceipt) {
        guard !isMutatingFiles else { return }
        let obs = receipt.observations
        let receiptID = receipt.id
        let expectedMutation = diskMutationVersion
        Task.detached(priority: .utility) { [weak self] in
            let updated = VolumeSampler.resample(observations: obs)
            await self?.applyResampledObservations(updated, forReceiptID: receiptID, expectedMutationVersion: expectedMutation)
        }
    }

    private func scheduleSinglePostOpResample(for receipt: OperationReceipt) {
        receiptResampleTask?.cancel()
        let obs = receipt.observations
        let receiptID = receipt.id
        let expectedMutation = diskMutationVersion
        receiptResampleTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled else { return }
            let updated = await Task.detached(priority: .utility) { VolumeSampler.resample(observations: obs) }.value
            guard !Task.isCancelled else { return }
            self?.applyResampledObservations(updated, forReceiptID: receiptID, expectedMutationVersion: expectedMutation)
        }
    }

    private func applyResampledObservations(_ updated: [VolumeObservation], forReceiptID id: UUID, expectedMutationVersion: Int) {
        // Never contaminate a prior receipt after an Undo, Purge, or subsequent deletion (`#16`).
        guard diskMutationVersion == expectedMutationVersion, !isMutatingFiles else { return }
        if let idx = receipts.firstIndex(where: { $0.id == id }) {
            receipts[idx] = receipts[idx].withUpdatedObservations(updated)
            OperationReceiptStore.saveSerialized(receipts)
        }
        if latestReceipt?.id == id {
            latestReceipt = latestReceipt?.withUpdatedObservations(updated)
        }
        if presentedReceipt?.id == id {
            presentedReceipt = presentedReceipt?.withUpdatedObservations(updated)
        }
        diskOverview = DiskOverview.readCurrentVolume(
            mustDeleteBytes: summary.reclaimable[.mustDelete] ?? 0,
            recommendedBytes: summary.reclaimable[.recommended] ?? 0,
            reviewBytes: summary.reclaimable[.review] ?? 0
        )
    }

    private func announce(_ report: DeletionReport, permanent: Bool) {
        let count = report.removedPaths.count
        let canUndo = !report.trashed.isEmpty || report.quarantineBatchID != nil
        let verb = permanent ? "Удалено навсегда" : (report.quarantineBatchID != nil && report.trashed.isEmpty ? "В системный карантин" : "В Корзину")
        if report.wasCancelled {
            showToast(count == 0 ? "Удаление остановлено" : "Остановлено. \(verb): \(RUFormat.items(count))", canUndo: canUndo)
        } else if report.errors.isEmpty && report.stubCount > 0 {
            let prefix = count == 0 ? "" : "\(verb): \(RUFormat.items(count)). "
            showToast("\(prefix)Пустые контейнеры (~\(RUFormat.bytes(report.stubBytes))) macOS уберёт после перезагрузки", canUndo: canUndo)
        } else if count > 0 {
            showToast("\(verb): \(RUFormat.items(count)) (\(RUFormat.bytes(report.freedBytes)))", canUndo: canUndo)
        }
    }

    // MARK: - State after deletion

    private func captureUndoDelta(for deletedPaths: Set<String>) -> UndoStateDelta {
        guard !deletedPaths.isEmpty else { return UndoStateDelta() }
        let removed = RemovedPathSet(deletedPaths)
        var delta = UndoStateDelta()

        for app in apps {
            if removed.contains(app.url) {
                delta.removedApps.append(app)
            } else if app.relatedFiles.contains(where: { removed.contains($0.url) || removed.containsDescendant(of: $0.url) }) {
                delta.modifiedAppsBefore.append(app)
            }
        }
        delta.removedClutter = clutter.filter { removed.contains($0.url) }
        delta.removedHidden = hiddenHeavyItems.filter { removed.contains($0.url) || removed.containsDescendant(of: $0.url) }
        delta.removedLocalGames = localGames.filter { removed.contains($0.url) || removed.containsDescendant(of: $0.url) }
        delta.modifiedAuditsBefore = appInternalAudits.filter { group in
            group.items.contains { removed.contains($0.url) || removed.containsDescendant(of: $0.url) }
        }
        delta.removedSteamGames = steamAudit.games.filter { removed.contains($0.gameURL) }
        delta.removedSteamInternals = steamAudit.internalCleanableFolders.filter { removed.contains($0.url) }
        return delta
    }

    func removeFromState(_ deletedPaths: Set<String>) {
        guard !deletedPaths.isEmpty else { return }
        for path in deletedPaths {
            DirectorySizeCache.shared.invalidate(path: path)
            diskExplorerCache.invalidate(path: path)
        }
        let removed = RemovedPathSet(deletedPaths)
        var parentsToRemeasure = Set<URL>()

        apps = apps.compactMap { app in
            if removed.contains(app.url) { return nil }
            let remaining = app.relatedFiles.filter { !removed.contains($0.url) }
            for file in remaining where removed.containsDescendant(of: file.url) {
                parentsToRemeasure.insert(file.url.standardizedFileURL)
            }
            return remaining.count == app.relatedFiles.count ? app : app.replacingFiles(remaining)
        }
        clutter = DuplicateGroupReconciler.normalized(clutter.filter { !removed.contains($0.url) })
        absoluteQueue.removeAll { removed.contains($0.url) }
        basket.removeAll { removed.contains($0.url) }
        growth.removeAll { removed.contains(URL(fileURLWithPath: $0.path)) }
        hiddenHeavyItems = hiddenHeavyItems.filter { item in
            if removed.contains(item.url) { return false }
            if removed.containsDescendant(of: item.url) {
                parentsToRemeasure.insert(item.url.standardizedFileURL)
            }
            return true
        }
        localGames = localGames.filter { game in
            if removed.contains(game.url) { return false }
            if removed.containsDescendant(of: game.url) {
                parentsToRemeasure.insert(game.url.standardizedFileURL)
            }
            return true
        }
        appInternalAudits = appInternalAudits.compactMap { group in
            let items = group.items.filter { item in
                if removed.contains(item.url) { return false }
                if removed.containsDescendant(of: item.url) {
                    parentsToRemeasure.insert(item.url.standardizedFileURL)
                }
                return true
            }
            guard !items.isEmpty else { return nil }
            return AppInternalAuditGroup(appName: group.appName, appBundlePath: group.appBundlePath, rootPaths: group.rootPaths, items: items)
        }
        steamAudit = SteamAuditResult(
            steamRootURL: steamAudit.steamRootURL,
            accounts: steamAudit.accounts,
            games: steamAudit.games.filter { !removed.contains($0.gameURL) },
            internalCleanableFolders: steamAudit.internalCleanableFolders.filter { !removed.contains($0.url) }
        )
        diskMutationVersion += 1
        refreshTotals()
        refreshTrashSize()
        persistCurrentScanSnapshot()

        // Re-measure parent folders whose subfolders were deleted OFF the main thread to avoid UI stalls.
        if !parentsToRemeasure.isEmpty {
            let urls = Array(parentsToRemeasure)
            let gen = scanGeneration
            Task.detached(priority: .userInitiated) { [weak self] in
                var freshSizes: [String: Int64] = [:]
                for url in urls {
                    freshSizes[url.standardizedFileURL.path] = MetadataHelper.measure(at: url, cache: nil).allocatedBytes
                }
                await self?.applyRecalculatedParentSizes(freshSizes, expectedGeneration: gen)
            }
        }
    }

    private func applyRecalculatedParentSizes(_ sizesByPath: [String: Int64], expectedGeneration: Int) {
        guard expectedGeneration == scanGeneration, !sizesByPath.isEmpty else { return }

        apps = apps.map { app in
            var changed = false
            let updatedFiles = app.relatedFiles.map { file -> RelatedFileItem in
                guard let fresh = sizesByPath[file.url.standardizedFileURL.path], fresh != file.sizeBytes else {
                    return file
                }
                changed = true
                return RelatedFileItem(
                    url: file.url, kind: file.kind, sizeBytes: fresh,
                    isSelected: file.isSelected, isProtected: file.isProtected,
                    provenance: file.provenance, riskCategory: file.riskCategory,
                    sharedOtherOwners: file.sharedOtherOwners
                )
            }
            return changed ? app.replacingFiles(updatedFiles) : app
        }
        hiddenHeavyItems = hiddenHeavyItems.map { item in
            guard let fresh = sizesByPath[item.url.standardizedFileURL.path], fresh != item.sizeBytes else { return item }
            return HiddenDataItem(
                title: item.title, subtitle: item.subtitle, url: item.url, sizeBytes: fresh,
                ageDays: item.ageDays, isDirectory: item.isDirectory, isHiddenDotfile: item.isHiddenDotfile,
                category: item.category, verdictReason: item.verdictReason, tags: item.tags
            )
        }
        localGames = localGames.map { game in
            guard let fresh = sizesByPath[game.url.standardizedFileURL.path], fresh != game.sizeBytes else { return game }
            return LocalGameItem(
                name: game.name, source: game.source, url: game.url, sizeBytes: fresh,
                ageDays: game.ageDays, isAppBundle: game.isAppBundle, relatedAppName: game.relatedAppName
            )
        }
        appInternalAudits = appInternalAudits.map { group in
            let updatedItems = group.items.map { item -> AppInternalDataItem in
                guard let fresh = sizesByPath[item.url.standardizedFileURL.path], fresh != item.sizeBytes else { return item }
                return AppInternalDataItem(
                    appName: item.appName, appBundlePath: item.appBundlePath, title: item.title,
                    relativePath: item.relativePath, url: item.url, sizeBytes: fresh, ageDays: item.ageDays,
                    safety: item.safety, explanation: item.explanation, kindLabel: item.kindLabel
                )
            }
            return AppInternalAuditGroup(appName: group.appName, appBundlePath: group.appBundlePath, rootPaths: group.rootPaths, items: updatedItems)
        }
        refreshTotals()
        persistCurrentScanSnapshot()
    }

    // MARK: - Persistent Undo & Root Quarantine

    public var canUndo: Bool {
        !isMutatingFiles && undoStack.contains(where: { isEntryRestorable($0) })
    }

    func loadPersistedUndoAndQuarantine() {
        Task.detached(priority: .utility) { [weak self] in
            let persistedTrash = UserUndoJournalStore.load()
            let quarantineLoaded: [QuarantineBatchRecord]
            switch RootQuarantineStore.loadForCurrentUser() {
            case .loaded(let journal):
                let uid = getuid()
                quarantineLoaded = journal.batches.filter { $0.ownerUID == uid && !$0.activeItems.isEmpty }
            case .empty, .corrupted:
                quarantineLoaded = []
            }
            await self?.applyPersistedUndo(trashEntries: persistedTrash, quarantine: quarantineLoaded)
        }
    }

    private func applyPersistedUndo(trashEntries: [PersistedTrashUndoEntry], quarantine: [QuarantineBatchRecord]) {
        quarantineBatches = quarantine
        hasLoadedQuarantineBatches = true
        let loadedMerged = UndoStackMerger.merge(persisted: trashEntries, quarantine: quarantine)
        if undoStack.isEmpty {
            undoStack = loadedMerged
        } else {
            // Preserve any new Undo entries created during the brief startup load window.
            let existingIDs = Set(undoStack.map(\.id))
            let combined = (loadedMerged.filter { !existingIDs.contains($0.id) } + undoStack)
                .sorted { $0.date < $1.date }
            undoStack = Array(combined.suffix(20))
        }
    }

    func persistUndoJournal() {
        let persisted = undoStack.compactMap { entry -> PersistedTrashUndoEntry? in
            let recs = entry.batch?.records ?? []
            guard !recs.isEmpty || entry.quarantineBatchID != nil else { return nil }
            return PersistedTrashUndoEntry(
                id: entry.id,
                planID: entry.planID,
                date: entry.date,
                summary: entry.summary,
                records: recs,
                quarantineBatchID: entry.quarantineBatchID
            )
        }
        UserUndoJournalStore.saveSerialized(persisted)
    }

    private func pruneVanishedTrashUndoRecords() {
        undoStack = undoStack.compactMap { entry in
            let survivingRecords = entry.batch?.records.filter {
                MetadataHelper.entryExists(atPath: $0.trashedURL.path)
            } ?? []
            let nextBatch = survivingRecords.isEmpty
                ? nil
                : TrashBatch(id: entry.id, date: entry.date, summary: entry.summary, records: survivingRecords)
            guard nextBatch != nil || entry.quarantineBatchID != nil else { return nil }
            return UndoEntry(
                id: entry.id,
                planID: entry.planID,
                date: entry.date,
                summary: entry.summary,
                batch: nextBatch,
                quarantineBatchID: entry.quarantineBatchID,
                generation: entry.generation,
                delta: entry.delta
            )
        }
    }

    public func refreshQuarantineBatches() {
        Task.detached(priority: .utility) { [weak self] in
            let batches: [QuarantineBatchRecord]
            switch RootQuarantineStore.loadForCurrentUser() {
            case .loaded(let journal):
                let uid = getuid()
                batches = journal.batches.filter { $0.ownerUID == uid && !$0.activeItems.isEmpty }
            case .empty, .corrupted:
                batches = []
            }
            await self?.applyQuarantineBatches(batches)
        }
    }

    private func applyQuarantineBatches(_ batches: [QuarantineBatchRecord]) {
        quarantineBatches = batches
        hasLoadedQuarantineBatches = true
        // Drop quarantine links from Undo entries whose quarantine batch is no longer active.
        let activeIDs = Set(batches.map(\.id))
        var changed = false
        undoStack = undoStack.compactMap { entry in
            guard let qID = entry.quarantineBatchID, !activeIDs.contains(qID) else { return entry }
            changed = true
            guard entry.isTrashRestorable else { return nil }
            return UndoEntry(
                id: entry.id,
                planID: entry.planID,
                date: entry.date,
                summary: entry.summary,
                batch: entry.batch,
                quarantineBatchID: nil,
                generation: entry.generation,
                delta: entry.delta
            )
        }
        if changed { persistUndoJournal() }
    }

    private struct DetailedUndoOutcome: Sendable {
        let combined: UndoOutcome
        let remainingTrashRecords: [TrashedFileRecord]
        let remainingQuarantineID: UUID?
    }

    public func undoLastDeletion(expectedID: UUID? = nil) {
        guard !isMutatingFiles else {
            showToast("Операция уже выполняется. Дождитесь завершения.")
            return
        }
        while let last = undoStack.last, !isEntryRestorable(last) {
            undoStack.removeLast()
        }
        guard let entry = undoStack.last else {
            persistUndoJournal()
            showToast("Нет доступных для восстановления файлов")
            return
        }
        if let expectedID, entry.id != expectedID {
            showToast("Эта операция больше не на вершине стека возврата")
            return
        }

        // Reserve (do NOT pop!) until actual outcome is known so cancel / partial failure retains retryability (`#12`).
        isUndoing = true
        receiptResampleTask?.cancel()
        receiptResampleTask = nil
        let helperPath = HelperLocator.path()

        Task.detached(priority: .userInitiated) { [weak self] in
            var restoredCount = 0
            var restoredBytes: Int64 = 0
            var failed: [(url: URL, reason: String)] = []
            var restoredURLs: [URL] = []
            var remainingTrashRecords: [TrashedFileRecord] = []
            var remainingQuarantineID: UUID? = entry.quarantineBatchID

            if let batch = entry.batch {
                // SoundEngine triggers a single unified `.undo` cue in `finishUndo` for Trash + Quarantine.
                let outcome = CleanupService.undoBatch(batch, playSound: false)
                restoredCount += outcome.restoredCount
                restoredBytes += outcome.restoredBytes
                failed.append(contentsOf: outcome.failed)
                restoredURLs.append(contentsOf: outcome.restoredURLs)
                let restoredOrigSet = Set(outcome.restoredURLs.map { $0.standardizedFileURL.path })
                remainingTrashRecords = batch.records.filter { rec in
                    !restoredOrigSet.contains(rec.originalURL.standardizedFileURL.path)
                        && MetadataHelper.entryExists(atPath: rec.trashedURL.path)
                }
            }

            if let qBatchID = entry.quarantineBatchID {
                if let helperPath {
                    let manifest = PrivilegedManifest(
                        operation: .restoreQuarantine,
                        batchID: qBatchID,
                        summary: "Восстановление из системного карантина"
                    )
                    let resp = CleanupService.runPrivilegedOperation(helperPath: helperPath, manifest: manifest)
                    var anyQuarantineFailure = (resp.fatalError != nil)
                    if let fatal = resp.fatalError {
                        failed.append((URL(fileURLWithPath: AppPaths.quarantineDir), fatal))
                    }
                    for r in resp.results {
                        let url = URL(fileURLWithPath: r.originalPath)
                        if r.success {
                            restoredCount += 1
                            restoredBytes += r.sizeBytes
                            restoredURLs.append(url)
                        } else {
                            anyQuarantineFailure = true
                            failed.append((url, r.error ?? "Не удалось восстановить из карантина"))
                        }
                    }
                    // Keep quarantine ID for retry if the batch still has active items or failed/was cancelled.
                    if !anyQuarantineFailure {
                        remainingQuarantineID = nil
                    } else if case .loaded(let j) = RootQuarantineStore.loadForCurrentUser(),
                              let b = j.batches.first(where: { $0.id == qBatchID }),
                              b.activeItems.isEmpty {
                        remainingQuarantineID = nil
                    }
                } else {
                    failed.append((URL(fileURLWithPath: AppPaths.quarantineDir), "Helper macguard-smc не найден"))
                }
            }

            let detailed = DetailedUndoOutcome(
                combined: UndoOutcome(
                    restoredCount: restoredCount,
                    restoredBytes: restoredBytes,
                    failed: failed,
                    restoredURLs: restoredURLs
                ),
                remainingTrashRecords: remainingTrashRecords,
                remainingQuarantineID: remainingQuarantineID
            )
            await self?.finishUndo(detailed, entry: entry)
        }
    }

    public func purgeQuarantineBatch(_ batchID: UUID) {
        guard !isMutatingFiles, let helperPath = HelperLocator.path() else { return }
        isPurgingQuarantine = true
        receiptResampleTask?.cancel()
        receiptResampleTask = nil
        Task.detached(priority: .userInitiated) { [weak self] in
            let manifest = PrivilegedManifest(
                operation: .purgeQuarantine,
                batchID: batchID,
                summary: "Очистка системного карантина"
            )
            let resp = CleanupService.runPrivilegedOperation(helperPath: helperPath, manifest: manifest)
            await self?.finishQuarantinePurge(resp)
        }
    }

    private func finishQuarantinePurge(_ resp: PrivilegedDeleteResponse) {
        isPurgingQuarantine = false
        diskMutationVersion += 1
        refreshQuarantineBatches()
        if let fatal = resp.fatalError {
            lastTrashError = fatal
        } else {
            let count = resp.results.filter(\.success).count
            showToast("Удалено из системного карантина: \(RUFormat.items(count))")
        }
    }

    private func finishUndo(_ detailed: DetailedUndoOutcome, entry: UndoEntry) {
        isUndoing = false
        let outcome = detailed.combined

        // Update reserved Undo entry in place: remove only if everything was restored; otherwise keep remainder (`#12`).
        if let idx = undoStack.firstIndex(where: { $0.id == entry.id }) {
            let nextBatch: TrashBatch? = detailed.remainingTrashRecords.isEmpty
                ? nil
                : TrashBatch(id: entry.id, date: entry.date, summary: entry.summary, records: detailed.remainingTrashRecords)
            if nextBatch == nil && detailed.remainingQuarantineID == nil {
                undoStack.remove(at: idx)
            } else {
                undoStack[idx] = UndoEntry(
                    id: entry.id,
                    planID: entry.planID,
                    date: entry.date,
                    summary: entry.summary,
                    batch: nextBatch,
                    quarantineBatchID: detailed.remainingQuarantineID,
                    generation: entry.generation,
                    delta: entry.delta
                )
            }
        }
        persistUndoJournal()
        refreshQuarantineBatches()

        if !outcome.failed.isEmpty {
            lastTrashError = outcome.failed.map { "\($0.url.lastPathComponent): \($0.reason)" }.joined(separator: "\n")
        }
        guard outcome.restoredCount > 0 else {
            showToast(detailed.remainingTrashRecords.isEmpty && detailed.remainingQuarantineID == nil
                      ? "Не удалось восстановить файлы"
                      : "Восстановление отменено или не завершено — повтор ⌘Z сохранён")
            return
        }
        SoundEngine.shared.trigger(.undo, operationID: "\(entry.id.uuidString)-\(outcome.restoredCount)", settings: settings)
        let restoredPathSet = Set(outcome.restoredURLs.map { $0.standardizedFileURL.path })
        if settings.storageTimelineEnabled, !restoredPathSet.isEmpty {
            let paths = Array(restoredPathSet)
            let storeRef = WeakRef(self)
            Task.detached(priority: .utility) {
                if let updated = PrivacyHistoryCoordinator.shared.invalidateUndo(restoredPaths: paths) {
                    await storeRef.value?.applyRegrowthArchive(updated)
                }
            }
        }
        for path in restoredPathSet {
            DirectorySizeCache.shared.invalidate(path: path)
            diskExplorerCache.invalidate(path: path)
        }
        diskMutationVersion += 1

        // Re-apply ONLY items whose URLs were actually restored in `outcome.restoredURLs` (`#12`)!
        if entry.generation == scanGeneration, let delta = entry.delta {
            var existingAppIDs = Set(apps.map(\.id))
            for restoredApp in delta.removedApps
            where restoredPathSet.contains(restoredApp.url.standardizedFileURL.path) && existingAppIDs.insert(restoredApp.id).inserted {
                let liveFiles = restoredApp.relatedFiles.filter {
                    restoredPathSet.contains($0.url.standardizedFileURL.path) || MetadataHelper.entryExists(atPath: $0.url.path)
                }
                apps.append(restoredApp.replacingFiles(liveFiles))
            }
            let modifiedByID = Dictionary(uniqueKeysWithValues: delta.modifiedAppsBefore.map { ($0.id, $0) })
            apps = apps.map { currentApp in
                guard let beforeApp = modifiedByID[currentApp.id] else { return currentApp }
                var knownPaths = Set(currentApp.relatedFiles.map { $0.url.standardizedFileURL.path })
                let readded = beforeApp.relatedFiles.filter {
                    let p = $0.url.standardizedFileURL.path
                    return restoredPathSet.contains(p) && knownPaths.insert(p).inserted
                }
                guard !readded.isEmpty else { return currentApp }
                return currentApp.replacingFiles(currentApp.relatedFiles + readded)
            }

            var existingClutterIDs = Set(clutter.map(\.id))
            for item in delta.removedClutter
            where restoredPathSet.contains(item.url.standardizedFileURL.path) && existingClutterIDs.insert(item.id).inserted {
                clutter.append(item)
            }
            clutter = DuplicateGroupReconciler.normalized(clutter)

            var existingHiddenIDs = Set(hiddenHeavyItems.map(\.id))
            for item in delta.removedHidden
            where restoredPathSet.contains(item.url.standardizedFileURL.path) && existingHiddenIDs.insert(item.id).inserted {
                hiddenHeavyItems.append(item)
            }

            var existingGameIDs = Set(localGames.map(\.id))
            for game in delta.removedLocalGames
            where restoredPathSet.contains(game.url.standardizedFileURL.path) && existingGameIDs.insert(game.id).inserted {
                localGames.append(game)
            }

            for beforeGroup in delta.modifiedAuditsBefore {
                let restoredItems = beforeGroup.items.filter { restoredPathSet.contains($0.url.standardizedFileURL.path) }
                guard !restoredItems.isEmpty else { continue }
                if let idx = appInternalAudits.firstIndex(where: { $0.id == beforeGroup.id }) {
                    var known = Set(appInternalAudits[idx].items.map { $0.url.standardizedFileURL.path })
                    let merged = appInternalAudits[idx].items + restoredItems.filter { known.insert($0.url.standardizedFileURL.path).inserted }
                    appInternalAudits[idx] = AppInternalAuditGroup(
                        appName: beforeGroup.appName, appBundlePath: beforeGroup.appBundlePath,
                        rootPaths: beforeGroup.rootPaths, items: merged
                    )
                } else {
                    appInternalAudits.append(AppInternalAuditGroup(
                        appName: beforeGroup.appName, appBundlePath: beforeGroup.appBundlePath,
                        rootPaths: beforeGroup.rootPaths, items: restoredItems
                    ))
                }
            }

            var steamGames = steamAudit.games
            var existingSteamIDs = Set(steamGames.map(\.id))
            for g in delta.removedSteamGames
            where restoredPathSet.contains(g.gameURL.standardizedFileURL.path) && existingSteamIDs.insert(g.id).inserted {
                steamGames.append(g)
            }
            var steamInternals = steamAudit.internalCleanableFolders
            var existingSteamIntIDs = Set(steamInternals.map(\.id))
            for i in delta.removedSteamInternals
            where restoredPathSet.contains(i.url.standardizedFileURL.path) && existingSteamIntIDs.insert(i.id).inserted {
                steamInternals.append(i)
            }
            steamAudit = SteamAuditResult(
                steamRootURL: steamAudit.steamRootURL,
                accounts: steamAudit.accounts,
                games: steamGames,
                internalCleanableFolders: steamInternals
            )

            refreshTotals()
            refreshTrashSize()
            persistCurrentScanSnapshot()
        } else {
            refreshTrashSize()
        }
        let remainderNote = (!detailed.remainingTrashRecords.isEmpty || detailed.remainingQuarantineID != nil)
            ? " (часть осталась для повтора ⌘Z)"
            : ""
        showToast("Восстановлено: \(RUFormat.items(outcome.restoredCount)) (\(RUFormat.bytes(outcome.restoredBytes)))\(remainderNote)")
    }

    // MARK: - What can be deleted

    public func resetApp(_ app: InstalledAppItem) {
        let plan = DeletionPlan.forAppReset(app, dependencyIndex: appDependencyIndex)
        guard !plan.isEmpty else {
            showToast(plan.blockedConflicts.first?.reason ?? "У «\(app.name)» нет выбранных данных для сброса")
            return
        }
        inspectedApp = nil
        execute(plan)
    }

    public func cleanAppCacheOnly(_ app: InstalledAppItem) {
        let plan = DeletionPlan.forAppCacheOnly(app, dependencyIndex: appDependencyIndex)
        guard !plan.isEmpty else {
            showToast("У «\(app.name)» нет подтверждённого кэша для очистки")
            return
        }
        execute(plan)
    }

    public func deleteSelectedFilesOfApp(_ app: InstalledAppItem, permanent: Bool = false) {
        let plan = DeletionPlan.forAppSelectedFiles(app, mode: permanent ? .permanentDelete : .trash, dependencyIndex: appDependencyIndex)
        guard !plan.isEmpty else {
            if let reason = plan.blockedConflicts.first?.reason { showToast(reason) }
            return
        }
        inspectedApp = nil
        smartDeleteApp = nil
        execute(plan)
    }

    public func trashClutterItems(_ items: [ClutterItem], title: String) {
        let check = DuplicateGroupReconciler.splitBySurvivingCopy(
            deleting: items.filter { !$0.isOriginalCopy && !$0.isProtected }, all: clutter
        )
        if !check.refused.isEmpty {
            lastTrashError = "Оставлено \(RUFormat.files(check.refused.count)): вторая копия с тех пор удалена или изменилась, и на диске больше нет такого же файла. Запустите новое сканирование."
        }
        let plan = DeletionPlan.forClutterItems(check.allowed, summary: title, mode: .trash)
        guard !plan.isEmpty else { return }
        execute(plan)
    }

    public func deleteSubpaths(_ items: [(url: URL, sizeBytes: Int64)], summary: String, permanent: Bool = false) {
        delete(items.map { (url: $0.url, sizeBytes: $0.sizeBytes, isProtected: false) }, summary: summary, permanent: permanent)
    }

    public func emptyTrash() {
        guard !isMutatingFiles else {
            showToast("Операция уже выполняется. Дождитесь завершения.")
            return
        }
        Task.detached(priority: .userInitiated) { [weak self] in
            let trash = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
            let children = (try? FileManager.default.contentsOfDirectory(at: trash, includingPropertiesForKeys: nil)) ?? []
            let targets: [DeletionJob.Target] = children.map {
                (url: $0, sizeBytes: MetadataHelper.fastDirectorySizeIncludingHidden(at: $0), isProtected: false)
            }
            await self?.emptyTrash(targets)
        }
    }

    private func emptyTrash(_ targets: [DeletionJob.Target]) {
        guard !isMutatingFiles else { return }
        guard !targets.isEmpty else {
            showToast("Корзина уже пуста")
            return
        }
        // Do NOT clear Trash Undo entries before deletion completes (`#12`): `finishDeletions` prunes only actually deleted records.
        delete(targets, summary: "Очистка Корзины", permanent: true, quitRunning: false)
    }

    public func buildAbsoluteQueuePlan(permanent: Bool) -> DeletionPlan {
        let mode: DeletionMode = permanent ? .permanentDelete : .trash
        let title = permanent
            ? "Удаление навсегда (\(RUFormat.items(absoluteQueue.count)))"
            : "Принудительно в Корзину (\(RUFormat.items(absoluteQueue.count)))"
        let items = absoluteQueue.map { entry in
            DeletionPlanItem(
                url: entry.url,
                title: entry.title,
                kindLabel: entry.kindLabel,
                provenance: .proven("Добавлено в очередь Абсолютного удалильщика"),
                riskCategory: .appData,
                mode: mode,
                sizeBytes: entry.sizeBytes,
                reason: entry.kindLabel
            )
        }
        return DeletionPlan(summary: title, mode: mode, quitRunning: true, items: items)
    }

    public func executeAbsoluteQueue(permanent: Bool) {
        execute(buildAbsoluteQueuePlan(permanent: permanent))
    }

    // MARK: - Collector basket

    public var basketBytes: Int64 { basket.reduce(0) { $0 + $1.sizeBytes } }

    public func isInBasket(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return basket.contains { path == $0.id || path.hasPrefix($0.id + "/") }
    }

    public func toggleBasket(_ item: FolderChildItem) {
        let new = AbsoluteTargetItem(url: item.url, title: item.name, kindLabel: item.isDirectory ? "Папка" : "Файл", sizeBytes: item.sizeBytes)
        if basket.contains(where: { $0.id == new.id }) {
            basket.removeAll { $0.id == new.id }
        } else if !item.isHardProtected, !isInBasket(item.url) {
            // A folder absorbs what was picked inside it earlier, so nothing is counted twice.
            basket.removeAll { $0.id.hasPrefix(new.id + "/") }
            basket.append(new)
        }
    }

    public func trashBasket() {
        deleteSubpaths(basket.map { ($0.url, $0.sizeBytes) }, summary: "Корзина сбора (\(RUFormat.items(basket.count)))")
    }

    // MARK: - Absolute Deleter Queue Management
    public func sendAppToAbsoluteDeleter(_ app: InstalledAppItem) {
        addAbsoluteAppWithTails(app)
        inspectedApp = nil
        selectedDestination = .absoluteDeleter
    }

    public func addAbsoluteAppWithTails(_ app: InstalledAppItem) {
        let selection = DeletionPlan.absoluteQueueFiles(for: app, dependencyIndex: appDependencyIndex)
        for f in selection.included {
            let item = AbsoluteTargetItem(url: f.url, title: f.url.lastPathComponent, kindLabel: f.kind.rawValue, sizeBytes: f.sizeBytes)
            if !absoluteQueue.contains(where: { $0.id == item.id }) {
                absoluteQueue.append(item)
            }
        }
        if !selection.rejectedSIP.isEmpty {
            absoluteRejectedNotice = "Пропущены критические файлы macOS (SIP): \(selection.rejectedSIP.joined(separator: ", "))"
        } else {
            absoluteRejectedNotice = nil
        }
    }

    public func addAbsoluteURLs(_ urls: [URL]) {
        Task.detached(priority: .userInitiated) { [weak self] in
            var found: [AbsoluteTargetItem] = []
            var rejected: [String] = []
            let scanner = AppScanner()

            for url in urls {
                if VerdictEngine.isHardCriticalPath(url.path) {
                    rejected.append(url.lastPathComponent)
                } else if url.pathExtension.lowercased() == "app" {
                    let selection = DeletionPlan.absoluteQueueFiles(for: scanner.inspectSingleApp(at: url))
                    rejected.append(contentsOf: selection.rejectedSIP)
                    for file in selection.included {
                        found.append(AbsoluteTargetItem(url: file.url, kindLabel: file.kind.rawValue, sizeBytes: file.sizeBytes))
                    }
                } else {
                    let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                    found.append(AbsoluteTargetItem(
                        url: url, kindLabel: isFolder ? "Папка" : "Файл",
                        sizeBytes: MetadataHelper.fastDirectorySizeIncludingHidden(at: url)
                    ))
                }
            }
            await self?.appendAbsolute(found, rejected: rejected)
        }
    }

    private func appendAbsolute(_ items: [AbsoluteTargetItem], rejected: [String]) {
        var known = Set(absoluteQueue.map(\.id))
        absoluteQueue.append(contentsOf: items.filter { known.insert($0.id).inserted })
        absoluteRejectedNotice = rejected.isEmpty
            ? nil
            : "Удалять нельзя, это часть macOS или защищённая папка: \(rejected.joined(separator: ", "))"
    }

    public func removeAbsoluteTarget(_ item: AbsoluteTargetItem) {
        absoluteQueue.removeAll { $0.id == item.id }
    }

    public func clearAbsoluteQueue() {
        absoluteQueue.removeAll()
        absoluteRejectedNotice = nil
    }
}
