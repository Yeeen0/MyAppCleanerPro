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

    func delete(
        _ targets: [DeletionJob.Target],
        summary: String,
        permanent: Bool = false,
        quitRunning: Bool = true
    ) {
        guard !isDeleting else {
            showToast("Удаление уже выполняется. Дождитесь завершения или нажмите «Остановить».")
            return
        }
        let allowed = targets.filter { !$0.isProtected && !VerdictEngine.isHardCriticalPath($0.url.path) }
        guard !allowed.isEmpty else {
            if !targets.isEmpty {
                lastTrashError = "Все выбранные объекты защищены: это компоненты macOS, папки верхнего уровня или последняя копия файла. Удалять их нельзя."
            }
            return
        }

        smartDeleteWatcher?.suppress(filenames: allowed.map { $0.url.lastPathComponent })
        let job = DeletionJob(
            targets: CleanupService.deduplicateParentChildPaths(allowed),
            permanent: permanent, quitRunning: quitRunning, summary: summary, helperPath: HelperLocator.path()
        )
        let flag = CancelFlag()
        deleteFlag = flag
        isDeleting = true
        isStoppingDeletion = false
        deletion = DeletionProgress(
            label: permanent ? "Удаление навсегда..." : "Перемещение в Корзину...", fraction: 0.02,
            totalCount: job.targets.count, currentItem: job.targets.first?.url.lastPathComponent ?? ""
        )

        let store = WeakRef(self)
        Task.detached(priority: .userInitiated) {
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
            await store.value?.finishDeletion(report, job: job)
        }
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

    private func finishDeletion(_ report: DeletionReport, job: DeletionJob) {
        isDeleting = false
        isStoppingDeletion = false
        deleteFlag = nil
        deletion = DeletionProgress()

        if !report.trashed.isEmpty {
            undoStack.append(UndoEntry(
                batch: TrashBatch(summary: job.summary, records: report.trashed), generation: scanGeneration,
                apps: apps, clutter: clutter, hidden: hiddenHeavyItems, audits: appInternalAudits, steam: steamAudit, localGames: localGames
            ))
            if undoStack.count > 20 { undoStack.removeFirst() }
        }
        removeFromState(report.removedPaths)
        history = CleanupService.loadHistory()
        if !report.removedPaths.isEmpty, settings.playSounds { SoundPlayer.playTrashSound(enabled: true) }

        if !report.errors.isEmpty {
            lastTrashNeedsFDA = report.needsFDA
            lastTrashError = report.errors.prefix(12).joined(separator: "\n")
                + (report.errors.count > 12 ? "\n…и ещё \(report.errors.count - 12)" : "")
        }
        announce(report, permanent: job.permanent)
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
        let targets = app.relatedFiles.filter { $0.kind != .appBundle }.map(target)
        guard !targets.isEmpty else {
            showToast("У «\(app.name)» нет данных для сброса")
            return
        }
        inspectedApp = nil
        delete(targets, summary: "Сброс приложения: \(app.name)")
    }

    public func cleanAppCacheOnly(_ app: InstalledAppItem) {
        let targets = app.relatedFiles.filter { $0.kind.isCacheLike && !$0.isProtected }.map(target)
        guard !targets.isEmpty else {
            showToast("У «\(app.name)» нет кэша для очистки")
            return
        }
        delete(targets, summary: "Очистка кэша: \(app.name)", quitRunning: false)
    }

    public func deleteSelectedFilesOfApp(_ app: InstalledAppItem, permanent: Bool = false) {
        let targets = app.relatedFiles.filter(\.isSelected).map(target)
        guard !targets.isEmpty else { return }
        let prefix = permanent ? "Удаление навсегда" : (app.isAlreadyInTrash ? "SmartDelete: хвосты" : "Удаление")
        inspectedApp = nil
        smartDeleteApp = nil
        delete(targets, summary: "\(prefix): \(app.name)", permanent: permanent)
    }

    private func target(_ file: RelatedFileItem) -> DeletionJob.Target {
        (url: file.url, sizeBytes: file.sizeBytes, isProtected: file.isProtected)
    }

    public func trashClutterItems(_ items: [ClutterItem], title: String) {
        let check = DuplicateGroupReconciler.splitBySurvivingCopy(
            deleting: items.filter { !$0.isOriginalCopy && !$0.isProtected }, all: clutter
        )
        if !check.refused.isEmpty {
            lastTrashError = "Оставлено \(RUFormat.files(check.refused.count)): вторая копия с тех пор удалена или изменилась, и на диске больше нет такого же файла. Запустите новое сканирование."
        }
        delete(check.allowed.map { (url: $0.url, sizeBytes: $0.sizeBytes, isProtected: $0.isProtected) }, summary: title)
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

    public func executeAbsoluteQueue(permanent: Bool) {
        let title = permanent
            ? "Удаление навсегда (\(RUFormat.items(absoluteQueue.count)))"
            : "Принудительно в Корзину (\(RUFormat.items(absoluteQueue.count)))"
        deleteSubpaths(absoluteQueue.map { ($0.url, $0.sizeBytes) }, summary: title, permanent: permanent)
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
        var rejected: [String] = []
        for f in app.relatedFiles {
            if VerdictEngine.isHardCriticalPath(f.url.path) {
                rejected.append(f.url.lastPathComponent)
                continue
            }
            let item = AbsoluteTargetItem(url: f.url, title: f.url.lastPathComponent, kindLabel: f.kind.rawValue, sizeBytes: f.sizeBytes)
            if !absoluteQueue.contains(where: { $0.id == item.id }) {
                absoluteQueue.append(item)
            }
        }
        if !rejected.isEmpty {
            absoluteRejectedNotice = "Пропущены критические файлы macOS (SIP): \(rejected.joined(separator: ", "))"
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
                    for file in scanner.inspectSingleApp(at: url).relatedFiles {
                        if VerdictEngine.isHardCriticalPath(file.url.path) {
                            rejected.append(file.url.lastPathComponent)
                        } else {
                            found.append(AbsoluteTargetItem(url: file.url, kindLabel: file.kind.rawValue, sizeBytes: file.sizeBytes))
                        }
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
