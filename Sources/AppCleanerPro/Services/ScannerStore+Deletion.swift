import Foundation
import SharedCore

/// One undoable deletion together with the lists as they looked before it.
public struct UndoEntry: Identifiable, Sendable {
    public var id: UUID { batch.id }
    public let batch: TrashBatch
    let generation: Int
    let apps: [InstalledAppItem]
    let clutter: [ClutterItem]
    let hidden: [HiddenDataItem]
    let audits: [AppInternalAuditGroup]
    let steam: SteamAuditResult
    let localGames: [LocalGameItem]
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

        let flag = CancelFlag()
        deleteFlag = flag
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

        for (report, job) in runs {
            if !report.trashed.isEmpty {
                undoStack.append(UndoEntry(
                    batch: TrashBatch(summary: job.summary, records: report.trashed), generation: scanGeneration,
                    apps: apps, clutter: clutter, hidden: hiddenHeavyItems, audits: appInternalAudits, steam: steamAudit, localGames: localGames
                ))
                if undoStack.count > 20 { undoStack.removeFirst() }
            }
            allRemoved.formUnion(report.removedPaths)
            allErrors.append(contentsOf: report.errors)
            anyNeedsFDA = anyNeedsFDA || report.needsFDA
        }

        removeFromState(allRemoved)
        history = CleanupService.loadHistory()
        if !allRemoved.isEmpty, settings.playSounds { SoundPlayer.playTrashSound(enabled: true) }

        if !allErrors.isEmpty {
            lastTrashNeedsFDA = anyNeedsFDA
            lastTrashError = allErrors.prefix(12).joined(separator: "\n")
                + (allErrors.count > 12 ? "\n…и ещё \(allErrors.count - 12)" : "")
        }

        if runs.count == 1, let first = runs.first {
            announce(first.0, permanent: first.1.permanent)
        } else if runs.count > 1 {
            let trashedCount = runs.filter { !$0.1.permanent }.reduce(0) { $0 + $1.0.removedPaths.count }
            let permCount = runs.filter { $0.1.permanent }.reduce(0) { $0 + $1.0.removedPaths.count }
            let canUndo = runs.contains { !$0.0.trashed.isEmpty }
            var parts: [String] = []
            if trashedCount > 0 { parts.append("В Корзину: \(RUFormat.items(trashedCount))") }
            if permCount > 0 { parts.append("Удалено навсегда: \(RUFormat.items(permCount))") }
            if !parts.isEmpty {
                showToast(parts.joined(separator: " · "), canUndo: canUndo)
            }
        }
    }

    private func announce(_ report: DeletionReport, permanent: Bool) {
        let count = report.removedPaths.count
        let canUndo = !report.trashed.isEmpty
        let verb = permanent ? "Удалено навсегда" : "В Корзину"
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

    func removeFromState(_ deletedPaths: Set<String>) {
        guard !deletedPaths.isEmpty else { return }
        let removed = RemovedPathSet(deletedPaths)

        apps = apps.compactMap { app in
            if removed.contains(app.url) { return nil }
            let files = app.relatedFiles.filter { !removed.contains($0.url) }
            return files.count == app.relatedFiles.count ? app : app.replacingFiles(files)
        }
        clutter = DuplicateGroupReconciler.normalized(clutter.filter { !removed.contains($0.url) })
        absoluteQueue.removeAll { removed.contains($0.url) }
        basket.removeAll { removed.contains($0.url) }
        growth.removeAll { removed.contains(URL(fileURLWithPath: $0.path)) }
        hiddenHeavyItems.removeAll { removed.contains($0.url) }
        localGames.removeAll { removed.contains($0.url) }
        appInternalAudits = appInternalAudits.compactMap { group in
            let items = group.items.filter { !removed.contains($0.url) }
            guard !items.isEmpty else { return nil }
            return AppInternalAuditGroup(appName: group.appName, appBundlePath: group.appBundlePath, rootPaths: group.rootPaths, items: items)
        }
        steamAudit = SteamAuditResult(
            steamRootURL: steamAudit.steamRootURL,
            accounts: steamAudit.accounts,
            games: steamAudit.games.filter { !removed.contains($0.gameURL) },
            internalCleanableFolders: steamAudit.internalCleanableFolders.filter { !removed.contains($0.url) }
        )
        refreshTotals()
        refreshTrashSize()
        persistCurrentScanSnapshot()
    }

    // MARK: - Undo

    public var canUndo: Bool { !undoStack.isEmpty && !isDeleting }

    public func undoLastDeletion() {
        guard !isDeleting, let entry = undoStack.popLast() else { return }
        let playSound = settings.playSounds
        Task.detached(priority: .userInitiated) { [weak self] in
            let outcome = CleanupService.undoBatch(entry.batch, playSound: playSound)
            await self?.finishUndo(outcome, entry: entry)
        }
    }

    private func finishUndo(_ outcome: UndoOutcome, entry: UndoEntry) {
        if !outcome.failed.isEmpty {
            lastTrashError = outcome.failed.map { "\($0.url.lastPathComponent): \($0.reason)" }.joined(separator: "\n")
        }
        guard outcome.restoredCount > 0 else {
            showToast("Не удалось восстановить файлы")
            return
        }
        // Put the restored items back on screen, unless a newer scan has replaced the lists meanwhile.
        if entry.generation == scanGeneration {
            apps = entry.apps
            clutter = entry.clutter
            hiddenHeavyItems = entry.hidden
            appInternalAudits = entry.audits
            steamAudit = entry.steam
            localGames = entry.localGames
            let missing = Set(outcome.failed.map { $0.url.standardizedFileURL.path }.filter { !MetadataHelper.entryExists(atPath: $0) })
            refreshTotals()
            refreshTrashSize()
            persistCurrentScanSnapshot()
            removeFromState(missing)
        }
        showToast("Восстановлено из Корзины: \(RUFormat.items(outcome.restoredCount)) (\(RUFormat.bytes(outcome.restoredBytes)))")
    }

    // MARK: - What can be deleted

    public func resetApp(_ app: InstalledAppItem) {
        let plan = DeletionPlan.forAppReset(app)
        guard !plan.isEmpty else {
            showToast("У «\(app.name)» нет выбранных данных для сброса")
            return
        }
        inspectedApp = nil
        execute(plan)
    }

    public func cleanAppCacheOnly(_ app: InstalledAppItem) {
        let plan = DeletionPlan.forAppCacheOnly(app)
        guard !plan.isEmpty else {
            showToast("У «\(app.name)» нет кэша для очистки")
            return
        }
        execute(plan)
    }

    public func deleteSelectedFilesOfApp(_ app: InstalledAppItem, permanent: Bool = false) {
        let plan = DeletionPlan.forAppSelectedFiles(app, mode: permanent ? .permanentDelete : .trash)
        guard !plan.isEmpty else { return }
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
        // Whatever was waiting there can no longer be restored.
        undoStack.removeAll()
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
        let selection = DeletionPlan.absoluteQueueFiles(for: app)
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
