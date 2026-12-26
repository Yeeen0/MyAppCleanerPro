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
    public let summary: String
    public let batch: TrashBatch?
    public let quarantineBatchID: UUID?
    let generation: Int
    let delta: UndoStateDelta?

    public var isRestorable: Bool {
        if let batch, batch.records.contains(where: {
            MetadataHelper.entryExists(atPath: $0.trashedURL.path)
                && !MetadataHelper.entryExists(atPath: $0.originalURL.path)
        }) {
            return true
        }
        if quarantineBatchID != nil {
            return true
        }
        return false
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
        guard !isDeleting else {
            showToast("Удаление уже выполняется. Дождитесь завершения или нажмите «Остановить».")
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
            await store.value?.finishDeletions(completedRuns)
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

    private func finishDeletions(_ runs: [(DeletionReport, DeletionJob)]) {
        isDeleting = false
        isStoppingDeletion = false
        deleteFlag = nil
        deletion = DeletionProgress()

        var allRemoved = Set<String>()
        var allErrors: [String] = []
        var anyNeedsFDA = false
        var newReceipts: [OperationReceipt] = []

        for (report, job) in runs {
            let trashBatch = report.trashed.isEmpty ? nil : TrashBatch(summary: job.summary, records: report.trashed)
            var linkedUndoID: UUID? = nil
            if trashBatch != nil || report.quarantineBatchID != nil {
                let delta = captureUndoDelta(for: report.removedPaths)
                let entryID = trashBatch?.id ?? report.quarantineBatchID ?? UUID()
                linkedUndoID = entryID
                undoStack.append(UndoEntry(
                    id: entryID,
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
            let remaining = max(0, targetCount - succeeded - report.errors.count)
            let itemNames = report.removedPaths.map { URL(fileURLWithPath: $0).lastPathComponent }.sorted()
            let receipt = OperationReceipt(
                planID: job.plan?.id ?? UUID(),
                undoEntryID: linkedUndoID,
                summary: job.summary,
                mode: job.permanent ? .permanentDelete : (report.quarantinedCount > 0 && report.trashed.isEmpty ? .rootQuarantine : .trash),
                movedToTrash: report.trashed.count,
                quarantined: report.quarantinedCount,
                permanentlyDeleted: report.permanentlyDeletedCount,
                failed: report.errors.count,
                skipped: report.stubCount,
                remaining: remaining,
                processedAllocatedBytes: report.freedBytes,
                observations: report.volumeObservations,
                cancelled: report.wasCancelled,
                needsFDA: report.needsFDA,
                itemNames: itemNames,
                errorSamples: Array(report.errors.prefix(8))
            )
            newReceipts.append(receipt)

            allRemoved.formUnion(report.removedPaths)
            allErrors.append(contentsOf: report.errors)
            anyNeedsFDA = anyNeedsFDA || report.needsFDA
        }

        if !newReceipts.isEmpty {
            receipts.insert(contentsOf: newReceipts.reversed(), at: 0)
            if receipts.count > 40 { receipts = Array(receipts.prefix(40)) }
            let toSave = receipts
            Task.detached(priority: .utility) { OperationReceiptStore.save(toSave) }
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
            let cue: SoundCueKind = runs.contains(where: { $0.1.permanent && $0.0.permanentlyDeletedCount > 0 }) ? .delete : .trash
            let opID = newReceipts.last?.planID.uuidString ?? UUID().uuidString
            SoundEngine.shared.trigger(cue, operationID: opID, settings: settings)

            if settings.storageTimelineEnabled {
                let cleanedPairs: [(path: String, bytes: Int64)] = runs.flatMap { report, job in
                    job.targets.compactMap { target -> (String, Int64)? in
                        let std = target.url.standardizedFileURL.path
                        guard report.removedPaths.contains(std), target.sizeBytes >= 5_000_000 else { return nil }
                        return (std, target.sizeBytes)
                    }
                }
                if !cleanedPairs.isEmpty {
                    let storeRef = WeakRef(self)
                    Task.detached(priority: .utility) {
                        guard let keyData = StorageTimelineStore.loadOrCreateKey() else { return }
                        var archive = RegrowthStore.load()
                        RegrowthTracker.recordCleanup(pathsAndBytes: cleanedPairs, into: &archive, keyData: keyData)
                        RegrowthStore.save(archive)
                        let updated = archive
                        await storeRef.value?.applyRegrowthArchive(updated)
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

    public var topRestorableUndoID: UUID? {
        undoStack.last(where: \.isRestorable)?.id
    }

    public func canUndoReceipt(_ receipt: OperationReceipt) -> Bool {
        guard !isDeleting, let undoID = receipt.undoEntryID else { return false }
        return topRestorableUndoID == undoID
    }

    public func undoReceipt(_ receipt: OperationReceipt) {
        guard canUndoReceipt(receipt) else {
            showToast("Эта операция больше не на вершине стека возврата")
            return
        }
        latestReceipt = nil
        presentedReceipt = nil
        undoLastDeletion()
    }

    public func resampleReceipt(_ receipt: OperationReceipt) {
        let obs = receipt.observations
        let receiptID = receipt.id
        Task.detached(priority: .utility) { [weak self] in
            let updated = VolumeSampler.resample(observations: obs)
            await self?.applyResampledObservations(updated, forReceiptID: receiptID)
        }
    }

    private func scheduleSinglePostOpResample(for receipt: OperationReceipt) {
        receiptResampleTask?.cancel()
        let obs = receipt.observations
        let receiptID = receipt.id
        receiptResampleTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled else { return }
            let updated = await Task.detached(priority: .utility) { VolumeSampler.resample(observations: obs) }.value
            guard !Task.isCancelled else { return }
            self?.applyResampledObservations(updated, forReceiptID: receiptID)
        }
    }

    private func applyResampledObservations(_ updated: [VolumeObservation], forReceiptID id: UUID) {
        if let idx = receipts.firstIndex(where: { $0.id == id }) {
            receipts[idx] = receipts[idx].withUpdatedObservations(updated)
            let toSave = receipts
            Task.detached(priority: .utility) { OperationReceiptStore.save(toSave) }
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

    public var canUndo: Bool { undoStack.contains(where: \.isRestorable) && !isDeleting }

    func loadPersistedUndoAndQuarantine() {
        Task.detached(priority: .utility) { [weak self] in
            let persistedTrash = UserUndoJournalStore.load()
            let quarantineLoaded: [QuarantineBatchRecord]
            switch RootQuarantineStore.load() {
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
        guard undoStack.isEmpty else { return }
        var restored: [UndoEntry] = trashEntries.map { entry in
            UndoEntry(
                id: entry.id,
                summary: entry.summary,
                batch: entry.toTrashBatch(),
                quarantineBatchID: nil,
                generation: -1,
                delta: nil
            )
        }
        for qBatch in quarantine {
            restored.append(UndoEntry(
                id: qBatch.id,
                summary: qBatch.summary,
                batch: nil,
                quarantineBatchID: qBatch.id,
                generation: -1,
                delta: nil
            ))
        }
        undoStack = Array(restored.suffix(20))
    }

    func persistUndoJournal() {
        let persisted = undoStack.compactMap { entry -> PersistedTrashUndoEntry? in
            guard let batch = entry.batch else { return nil }
            return PersistedTrashUndoEntry(id: batch.id, date: batch.date, summary: batch.summary, records: batch.records)
        }
        Task.detached(priority: .utility) {
            UserUndoJournalStore.save(persisted)
        }
    }

    public func refreshQuarantineBatches() {
        Task.detached(priority: .utility) { [weak self] in
            let batches: [QuarantineBatchRecord]
            switch RootQuarantineStore.load() {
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
    }

    public func undoLastDeletion() {
        guard !isDeleting else { return }
        while let last = undoStack.last, !last.isRestorable {
            undoStack.removeLast()
        }
        guard let entry = undoStack.popLast() else {
            persistUndoJournal()
            showToast("Нет доступных для восстановления файлов")
            return
        }
        persistUndoJournal()
        let helperPath = HelperLocator.path()
        Task.detached(priority: .userInitiated) { [weak self] in
            var restoredCount = 0
            var restoredBytes: Int64 = 0
            var failed: [(url: URL, reason: String)] = []
            var restoredURLs: [URL] = []

            if let batch = entry.batch {
                // SoundEngine triggers a single unified `.undo` cue in `finishUndo` for Trash + Quarantine.
                let outcome = CleanupService.undoBatch(batch, playSound: false)
                restoredCount += outcome.restoredCount
                restoredBytes += outcome.restoredBytes
                failed.append(contentsOf: outcome.failed)
                restoredURLs.append(contentsOf: outcome.restoredURLs)
            }

            if let qBatchID = entry.quarantineBatchID {
                if let helperPath {
                    let manifest = PrivilegedManifest(
                        operation: .restoreQuarantine,
                        batchID: qBatchID,
                        summary: "Восстановление из системного карантина"
                    )
                    let resp = CleanupService.runPrivilegedOperation(helperPath: helperPath, manifest: manifest)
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
                            failed.append((url, r.error ?? "Не удалось восстановить из карантина"))
                        }
                    }
                } else {
                    failed.append((URL(fileURLWithPath: AppPaths.quarantineDir), "Helper macguard-smc не найден"))
                }
            }

            let combined = UndoOutcome(
                restoredCount: restoredCount,
                restoredBytes: restoredBytes,
                failed: failed,
                restoredURLs: restoredURLs
            )
            await self?.finishUndo(combined, entry: entry)
        }
    }

    public func purgeQuarantineBatch(_ batchID: UUID) {
        guard !isDeleting, let helperPath = HelperLocator.path() else { return }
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
        refreshQuarantineBatches()
        if let fatal = resp.fatalError {
            lastTrashError = fatal
        } else {
            let count = resp.results.filter(\.success).count
            showToast("Удалено из системного карантина: \(RUFormat.items(count))")
        }
    }

    private func finishUndo(_ outcome: UndoOutcome, entry: UndoEntry) {
        refreshQuarantineBatches()
        if !outcome.failed.isEmpty {
            lastTrashError = outcome.failed.map { "\($0.url.lastPathComponent): \($0.reason)" }.joined(separator: "\n")
        }
        guard outcome.restoredCount > 0 else {
            showToast("Не удалось восстановить файлы")
            return
        }
        SoundEngine.shared.trigger(.undo, operationID: entry.id.uuidString, settings: settings)
        for url in outcome.restoredURLs {
            let std = url.standardizedFileURL.path
            DirectorySizeCache.shared.invalidate(path: std)
            diskExplorerCache.invalidate(path: std)
        }
        diskMutationVersion += 1

        // Re-apply the compact transaction delta unless a newer scan has replaced the lists meanwhile.
        if entry.generation == scanGeneration, let delta = entry.delta {
            var existingAppIDs = Set(apps.map(\.id))
            for restoredApp in delta.removedApps where existingAppIDs.insert(restoredApp.id).inserted {
                apps.append(restoredApp)
            }
            let modifiedByID = Dictionary(uniqueKeysWithValues: delta.modifiedAppsBefore.map { ($0.id, $0) })
            apps = apps.map { modifiedByID[$0.id] ?? $0 }

            var existingClutterIDs = Set(clutter.map(\.id))
            for item in delta.removedClutter where existingClutterIDs.insert(item.id).inserted {
                clutter.append(item)
            }
            clutter = DuplicateGroupReconciler.normalized(clutter)

            var existingHiddenIDs = Set(hiddenHeavyItems.map(\.id))
            let hiddenRestoreByID = Dictionary(uniqueKeysWithValues: delta.removedHidden.map { ($0.id, $0) })
            hiddenHeavyItems = hiddenHeavyItems.map { hiddenRestoreByID[$0.id] ?? $0 }
            for item in delta.removedHidden where existingHiddenIDs.insert(item.id).inserted {
                hiddenHeavyItems.append(item)
            }

            var existingGameIDs = Set(localGames.map(\.id))
            let gameRestoreByID = Dictionary(uniqueKeysWithValues: delta.removedLocalGames.map { ($0.id, $0) })
            localGames = localGames.map { gameRestoreByID[$0.id] ?? $0 }
            for game in delta.removedLocalGames where existingGameIDs.insert(game.id).inserted {
                localGames.append(game)
            }

            let auditRestoreByID = Dictionary(uniqueKeysWithValues: delta.modifiedAuditsBefore.map { ($0.id, $0) })
            var existingAuditIDs = Set(appInternalAudits.map(\.id))
            appInternalAudits = appInternalAudits.map { auditRestoreByID[$0.id] ?? $0 }
            for group in delta.modifiedAuditsBefore where existingAuditIDs.insert(group.id).inserted {
                appInternalAudits.append(group)
            }

            var steamGames = steamAudit.games
            var existingSteamIDs = Set(steamGames.map(\.id))
            for g in delta.removedSteamGames where existingSteamIDs.insert(g.id).inserted {
                steamGames.append(g)
            }
            var steamInternals = steamAudit.internalCleanableFolders
            var existingSteamIntIDs = Set(steamInternals.map(\.id))
            for i in delta.removedSteamInternals where existingSteamIntIDs.insert(i.id).inserted {
                steamInternals.append(i)
            }
            steamAudit = SteamAuditResult(
                steamRootURL: steamAudit.steamRootURL,
                accounts: steamAudit.accounts,
                games: steamGames,
                internalCleanableFolders: steamInternals
            )

            let missing = Set(outcome.failed.map { $0.url.standardizedFileURL.path }.filter { !MetadataHelper.entryExists(atPath: $0) })
            refreshTotals()
            refreshTrashSize()
            persistCurrentScanSnapshot()
            if !missing.isEmpty { removeFromState(missing) }
        } else {
            refreshTrashSize()
        }
        showToast("Восстановлено: \(RUFormat.items(outcome.restoredCount)) (\(RUFormat.bytes(outcome.restoredBytes)))")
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
        guard !targets.isEmpty else {
            showToast("Корзина уже пуста")
            return
        }
        // Whatever was waiting in ~/.Trash can no longer be restored; keep root quarantine entries intact.
        undoStack.removeAll { $0.quarantineBatchID == nil }
        persistUndoJournal()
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
