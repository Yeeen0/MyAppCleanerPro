import Foundation
import Darwin
import Observation
import AppKit
import SharedCore

public enum SidebarDestination: Hashable, Identifiable {
    case dashboard
    case apps
    case hiddenAndSteam
    case diskExplorer
    case memory
    case absoluteDeleter
    case category(SafetyCategory)
    case deepFiles(ClutterSection)
    case battery
    case settings

    public var id: String {
        switch self {
        case .dashboard: return "dashboard"
        case .apps: return "apps"
        case .hiddenAndSteam: return "hiddenAndSteam"
        case .diskExplorer: return "diskExplorer"
        case .memory: return "memory"
        case .absoluteDeleter: return "absoluteDeleter"
        case .category(let c): return "cat:\(c.rawValue)"
        case .deepFiles(let s): return "sec:\(s.rawValue)"
        case .battery: return "battery"
        case .settings: return "settings"
        }
    }
}

public struct AbsoluteTargetItem: Identifiable, Hashable, Sendable {
    public var id: String { url.standardizedFileURL.path }
    public let url: URL
    public let title: String
    public let kindLabel: String
    public let sizeBytes: Int64

    public init(url: URL, title: String? = nil, kindLabel: String = "Объект", sizeBytes: Int64) {
        self.url = url
        self.title = title ?? url.lastPathComponent
        self.kindLabel = kindLabel
        self.sizeBytes = sizeBytes
    }
}

private final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    func isCancelled() -> Bool {
        lock.lock()
        let v = cancelled
        lock.unlock()
        return v
    }
}

@MainActor
@Observable
public final class ScannerStore {
    public var apps: [InstalledAppItem] = []
    public var clutter: [ClutterItem] = []
    public var diskOverview: DiskOverview = DiskOverview.readCurrentVolume()
    public var history: [CleanupHistoryEntry] = CleanupService.loadHistory()
    public var settings: AppSettings = AppSettingsStore.load()
    public var hasFullDiskAccess: Bool = CleanupService.hasFullDiskAccess()

    public var undoStack: [TrashBatch] = []
    public var smartDeleteActive: Bool = false
    public var smartDeleteApp: InstalledAppItem?
    public var absoluteQueue: [AbsoluteTargetItem] = []
    public var absoluteRejectedNotice: String?

    public var steamAudit: SteamAuditResult = SteamAuditResult(steamRootURL: nil, accounts: [], games: [], internalCleanableFolders: [])
    public var hiddenHeavyItems: [HiddenDataItem] = []
    public var appInternalAudits: [AppInternalAuditGroup] = []
    public var focusedInternalAppName: String? = nil
    public var trashBytes: Int64 = 0
    public var finderShowsHiddenFiles: Bool = FinderHiddenFilesHelper.isShowingHiddenFiles()

    public var isScanning: Bool = false
    public var isDeleting: Bool = false
    public var deletingLabel: String = ""
    public var deleteProgress: Double = 0.0
    public var deleteCurrentIndex: Int = 0
    public var deleteTotalCount: Int = 0
    public var deleteCurrentItem: String = ""
    public var deleteCompletedBytes: Int64 = 0
    public var hasCompletedScan: Bool = false
    public var scanPhase: String = ""
    public var scanProgress: Double = 0.0
    public var scannedCount: Int = 0
    public var lastScanDate: Date?
    public var lastScanDuration: Double?
    public var loadedFromCache: Bool = false
    public var scanHistory: [ScanHistoryRecord] = ScanCacheStore.loadScanHistory()

    public var selectedDestination: SidebarDestination = .dashboard
    public var inspectedApp: InstalledAppItem?
    public var toastMessage: String?
    public var toastCanUndo: Bool = false
    public var showSafeCleanupConfirm: Bool = false
    public var lastTrashError: String?
    public var lastTrashNeedsFDA: Bool = false

    private var cancelFlag: CancelFlag?
    private var activeDeleteProcess: Process?
    private var smartDeleteWatcher: SmartDeleteWatcher?

    public init() {
        configureSmartDeleteWatcher()
        loadSavedScanIfAvailable()
    }

    private func loadSavedScanIfAvailable() {
        guard let snap = ScanCacheStore.load() else { return }
        apps = snap.apps
        clutter = snap.clutter
        steamAudit = snap.steamAudit
        hiddenHeavyItems = snap.hiddenHeavyItems
        appInternalAudits = snap.appInternalAudits
        trashBytes = snap.trashBytes
        lastScanDate = snap.savedAt
        lastScanDuration = snap.durationSeconds
        hasCompletedScan = true
        loadedFromCache = true
        recomputeDiskOverview()

        // Silently prune items that were removed outside AppCleaner Pro since last launch.
        Task.detached(priority: .utility) { [weak self] in
            let fm = FileManager.default
            let missingApps = Set(snap.apps.filter { !fm.fileExists(atPath: $0.url.path) }.map { $0.url.standardizedFileURL.path })
            let missingClutter = Set(snap.clutter.filter { !fm.fileExists(atPath: $0.url.path) }.map { $0.url.standardizedFileURL.path })
            let missingHidden = Set(snap.hiddenHeavyItems.filter { !fm.fileExists(atPath: $0.url.path) }.map { $0.url.standardizedFileURL.path })
            let missingInternal = Set(snap.appInternalAudits.flatMap(\.items).filter { !fm.fileExists(atPath: $0.url.path) }.map { $0.url.standardizedFileURL.path })
            let missingAll = missingApps.union(missingClutter).union(missingHidden).union(missingInternal)
            let trashSz = MetadataHelper.fastDirectorySizeIncludingHidden(
                at: fm.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
            )
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.trashBytes = trashSz
                if !missingAll.isEmpty {
                    self.removeDeletedPathsFromState(missingAll)
                    self.recomputeDiskOverview()
                }
            }
        }
    }

    private func persistCurrentScanSnapshot() {
        guard hasCompletedScan else { return }
        let snap = SavedScanSnapshot(
            savedAt: lastScanDate ?? Date(),
            durationSeconds: lastScanDuration ?? 0,
            apps: apps,
            clutter: clutter,
            steamAudit: steamAudit,
            hiddenHeavyItems: hiddenHeavyItems,
            appInternalAudits: appInternalAudits,
            trashBytes: trashBytes
        )
        Task.detached(priority: .utility) {
            ScanCacheStore.save(snap)
        }
    }

    public func clearSavedScan() {
        ScanCacheStore.clear()
        apps.removeAll()
        clutter.removeAll()
        hiddenHeavyItems.removeAll()
        appInternalAudits.removeAll()
        steamAudit = SteamAuditResult(steamRootURL: nil, accounts: [], games: [], internalCleanableFolders: [])
        hasCompletedScan = false
        loadedFromCache = false
        lastScanDate = nil
        lastScanDuration = nil
        recomputeDiskOverview()
        showToast("Сохранённый скан очищен")
    }

    public var totalFreedAllTime: Int64 {
        history.reduce(0) { $0 + $1.freedBytes }
    }

    public var canUndo: Bool {
        !undoStack.isEmpty
    }

    public var lastUndoTitle: String? {
        undoStack.last?.summary
    }

    private func helperExecutablePath() -> String? {
        let bundleHelper = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/macguard-smc").path
        if FileManager.default.isExecutableFile(atPath: bundleHelper) {
            return bundleHelper
        }
        if FileManager.default.isExecutableFile(atPath: AppPaths.daemonBinaryPath) {
            return AppPaths.daemonBinaryPath
        }
        let sibling = URL(fileURLWithPath: CommandLine.arguments[0])
            .deletingLastPathComponent()
            .appendingPathComponent("macguard-smc").path
        if FileManager.default.isExecutableFile(atPath: sibling) {
            return sibling
        }
        return nil
    }

    private func configureSmartDeleteWatcher() {
        let watcher = SmartDeleteWatcher { [weak self] trashedURL in
            Task.detached(priority: .userInitiated) {
                let inspected = AppScanner().inspectTrashedApp(at: trashedURL)
                await MainActor.run { [weak self] in
                    guard let self, let inspected else { return }
                    self.smartDeleteApp = inspected
                    NSApp.activate(ignoringOtherApps: true)
                    if let win = NSApp.windows.first(where: { $0.isVisible || $0.canBecomeMain }) {
                        win.makeKeyAndOrderFront(nil)
                    }
                }
            }
        }
        smartDeleteWatcher = watcher
        if settings.smartDeleteEnabled {
            watcher.start()
        }
        smartDeleteActive = watcher.isRunning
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

    private func reevaluateAllAppsProtection() {
        for idx in apps.indices {
            let old = apps[idx]
            let userLocked = settings.isUserProtected(path: old.url.path)
            let verdict = VerdictEngine.evaluateApp(
                name: old.name, bundleID: old.bundleID, url: old.url,
                architecture: old.architecture, isSystemApp: old.isSystemApp,
                isRunning: old.isRunning, isInDownloads: old.isInDownloads,
                appBundleBytes: old.appBundleBytes, supportDataBytes: old.supportDataBytes,
                cacheBytes: old.cacheBytes, totalBytes: old.totalBytes,
                unusedDays: old.unusedDays, ageDays: old.ageDays,
                useCount: old.useCount, hasLaunchItems: old.hasLaunchItems,
                userLocked: userLocked, protectRunningApps: settings.protectRunningApps
            )
            let updatedFiles = old.relatedFiles.map { f in
                let fp = verdict.isHardProtected || VerdictEngine.isHardCriticalPath(f.url.path)
                return RelatedFileItem(url: f.url, kind: f.kind, sizeBytes: f.sizeBytes, isSelected: fp ? false : f.isSelected, isProtected: fp)
            }
            apps[idx] = InstalledAppItem(
                name: old.name, bundleID: old.bundleID, version: old.version, url: old.url,
                architecture: old.architecture, isSystemApp: old.isSystemApp, isRunning: old.isRunning,
                isProtected: verdict.isProtected, isHardProtected: verdict.isHardProtected,
                isInDownloads: old.isInDownloads, isUserLocked: userLocked,
                isAlreadyInTrash: old.isAlreadyInTrash, appBundleBytes: old.appBundleBytes,
                supportDataBytes: old.supportDataBytes, cacheBytes: old.cacheBytes,
                totalBytes: old.totalBytes, lastUsedDate: old.lastUsedDate, dateAdded: old.dateAdded,
                useCount: old.useCount, unusedDays: old.unusedDays, ageDays: old.ageDays,
                category: verdict.category, verdictReason: verdict.reason, tags: verdict.tags,
                relatedFiles: updatedFiles
            )
        }
        recomputeDiskOverview()
    }

    public func checkTrashNow() {
        Task.detached(priority: .userInitiated) { [weak self] in
            let found = AppScanner().scanTrashForAppsWithLeftovers()
            await MainActor.run { [weak self] in
                guard let self else { return }
                if let first = found.first {
                    self.smartDeleteApp = first
                } else {
                    self.showToast("В Корзине нет приложений с оставшимися хвостами")
                }
            }
        }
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
            var toAdd: [AbsoluteTargetItem] = []
            var rejected: [String] = []
            let scanner = AppScanner()

            for url in urls {
                if VerdictEngine.isHardCriticalPath(url.path) {
                    rejected.append(url.lastPathComponent)
                    continue
                }
                if url.pathExtension.lowercased() == "app" {
                    let inspected = scanner.inspectSingleApp(at: url)
                    for f in inspected.relatedFiles {
                        if VerdictEngine.isHardCriticalPath(f.url.path) {
                            rejected.append(f.url.lastPathComponent)
                        } else {
                            toAdd.append(AbsoluteTargetItem(url: f.url, title: f.url.lastPathComponent, kindLabel: f.kind.rawValue, sizeBytes: f.sizeBytes))
                        }
                    }
                } else {
                    let sz = MetadataHelper.fastDirectorySizeIncludingHidden(at: url)
                    let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                    toAdd.append(AbsoluteTargetItem(url: url, title: url.lastPathComponent, kindLabel: isDir ? "Папка" : "Файл", sizeBytes: sz))
                }
            }

            let finalToAdd = toAdd
            let finalRejected = rejected
            await MainActor.run { [weak self] in
                guard let self else { return }
                for item in finalToAdd where !self.absoluteQueue.contains(where: { $0.id == item.id }) {
                    self.absoluteQueue.append(item)
                }
                if !finalRejected.isEmpty {
                    self.absoluteRejectedNotice = "⛔️ Категорически запрещено (SIP / ядро macOS): \(finalRejected.joined(separator: ", "))"
                } else {
                    self.absoluteRejectedNotice = nil
                }
            }
        }
    }

    public func removeAbsoluteTarget(_ item: AbsoluteTargetItem) {
        absoluteQueue.removeAll { $0.id == item.id }
    }

    public func clearAbsoluteQueue() {
        absoluteQueue.removeAll()
        absoluteRejectedNotice = nil
    }

    public func cancelActiveDeletion() {
        if let p = activeDeleteProcess, p.isRunning {
            p.terminate()
        }
        activeDeleteProcess = nil
        isDeleting = false
        deletingLabel = ""
        deleteProgress = 0
        deleteCurrentItem = ""
        showToast("Удаление остановлено")
    }

    public func handleCustomURL(_ url: URL) {
        guard url.scheme?.lowercased() == "appcleanerpro" else { return }
        let host = (url.host ?? "").lowercased()
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let paths = comps?.queryItems?.filter { $0.name == "path" }.compactMap(\.value) ?? []

        switch host {
        case "toggle-hidden":
            toggleFinderHiddenFiles()
        case "hide-item":
            setHiddenFlag(true, paths: paths)
        case "unhide-item":
            setHiddenFlag(false, paths: paths)
        case "absolute-delete":
            let urls = paths.map { URL(fileURLWithPath: $0) }
            if !urls.isEmpty {
                addAbsoluteURLs(urls)
            }
            selectedDestination = .absoluteDeleter
            bringMainWindowToFront()
        case "open":
            bringMainWindowToFront()
        default:
            bringMainWindowToFront()
        }
    }

    private func bringMainWindowToFront() {
        NSApp.activate(ignoringOtherApps: true)
        if let win = NSApp.windows.first(where: { $0.canBecomeMain }) {
            win.makeKeyAndOrderFront(nil)
        }
    }

    private func setHiddenFlag(_ hidden: Bool, paths: [String]) {
        let safePaths = paths.filter { !VerdictEngine.isHardCriticalPath($0) }
        guard !safePaths.isEmpty else { return }
        Task.detached(priority: .userInitiated) { [weak self] in
            for path in safePaths {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/chflags")
                p.arguments = [hidden ? "hidden" : "nohidden", path]
                p.standardOutput = FileHandle.nullDevice
                p.standardError = FileHandle.nullDevice
                try? p.run()
                p.waitUntilExit()
            }
            await MainActor.run { [weak self] in
                self?.showToast(hidden ? "Скрыто: \(safePaths.count)" : "Показано: \(safePaths.count)")
            }
        }
    }

    // MARK: - Unified Deletion with Automatic Root Escalation + Live Progress
    private func executeDeletePipeline(
        targets: [(url: URL, sizeBytes: Int64, isProtected: Bool)],
        summaryTitle: String,
        permanent: Bool,
        quitRunning: Bool = true,
        afterComplete: (@MainActor (Set<String>) -> Void)? = nil
    ) {
        guard !isDeleting else {
            showToast("Удаление уже выполняется — дождитесь завершения или нажмите «Остановить».")
            return
        }
        let filtered = targets.filter { !VerdictEngine.isHardCriticalPath($0.url.path) }
        guard !filtered.isEmpty else {
            lastTrashError = "Все выбранные объекты защищены системой (SIP / ядро macOS) — их удалять категорически нельзя."
            return
        }

        smartDeleteWatcher?.suppress(filenames: filtered.map { $0.url.lastPathComponent })
        let dedup = CleanupService.deduplicateParentChildPaths(filtered)
        isDeleting = true
        deletingLabel = permanent ? "Абсолютное уничтожение..." : "Удаление в Корзину..."
        deleteProgress = 0.02
        deleteCurrentIndex = 0
        deleteTotalCount = dedup.count
        deleteCurrentItem = dedup.first?.url.lastPathComponent ?? "Подготовка..."
        deleteCompletedBytes = 0

        let helper = helperExecutablePath()
        let playSounds = settings.playSounds
        let trashDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash").path
        let uid = getuid()
        let gid = getgid()

        Task.detached(priority: .userInitiated) { [weak self] in
            var allMovedPaths = Set<String>()
            var allRecords: [TrashedFileRecord] = []
            var allErrors: [String] = []
            var allBenignStubURLs: [URL] = []
            var allBenignStubBytes: Int64 = 0
            var needsFDA = false
            var totalFreed: Int64 = 0

            let progressHandler: @Sendable (PrivilegedDeleteProgress) -> Void = { [weak self] prog in
                Task { @MainActor [weak self] in
                    guard let self, self.isDeleting else { return }
                    self.deleteProgress = prog.fraction
                    self.deleteCurrentIndex = prog.currentIndex
                    self.deleteTotalCount = prog.totalCount
                    self.deleteCurrentItem = prog.currentItemName
                    self.deleteCompletedBytes = prog.completedBytes
                    self.deletingLabel = prog.phase
                }
            }
            let procHandler: @Sendable (Process) -> Void = { [weak self] proc in
                Task { @MainActor [weak self] in
                    self?.activeDeleteProcess = proc
                }
            }

            if permanent {
                // Step 1: Remove locally inside AppCleaner Pro first so it inherits Full Disk Access
                // for TCC-protected user containers (~/Library/Containers/*, Group Containers/*).
                let localOutcome = CleanupService.shredLocally(items: dedup, quitRunning: quitRunning)
                for u in localOutcome.movedURLs {
                    allMovedPaths.insert(u.standardizedFileURL.path)
                }
                totalFreed += localOutcome.freedBytes
                allBenignStubURLs.append(contentsOf: localOutcome.benignStubURLs)
                allBenignStubBytes += localOutcome.benignStubBytes
                if localOutcome.needsFDA { needsFDA = true }
                for f in localOutcome.failed {
                    allErrors.append("\(f.url.lastPathComponent): \(f.reason)")
                }

                // Step 2: Only escalate root-owned / non-container permission-denied items in ONE admin prompt.
                if !localOutcome.needsElevation.isEmpty {
                    let elevCount = localOutcome.needsElevation.count
                    await MainActor.run { [weak self] in
                        self?.deletingLabel = "Запрос прав администратора (\(RUFormat.items(elevCount)))..."
                        self?.deleteTotalCount = elevCount
                        self?.deleteCurrentIndex = 0
                        self?.deleteProgress = 0.05
                    }
                    if let helper {
                        let req = PrivilegedDeleteRequest(
                            paths: localOutcome.needsElevation.map { $0.url.path },
                            mode: "shred",
                            trashDir: trashDir,
                            uid: uid,
                            gid: gid,
                            quitRunningApps: quitRunning
                        )
                        let resp = CleanupService.runPrivilegedDelete(
                            helperPath: helper,
                            request: req,
                            onProcessStarted: procHandler,
                            onProgress: progressHandler
                        )
                        if let fatal = resp.fatalError {
                            allErrors.append(fatal)
                        }
                        for r in resp.results {
                            if r.success {
                                allMovedPaths.insert(URL(fileURLWithPath: r.originalPath).standardizedFileURL.path)
                                totalFreed += r.sizeBytes
                            } else if let err = r.error {
                                allErrors.append("\(URL(fileURLWithPath: r.originalPath).lastPathComponent): \(err)")
                            }
                        }
                    } else {
                        allErrors.append("Не найден helper-модуль macguard-smc для удаления с правами root.")
                    }
                }
            } else {
                // Step 1: Fast unprivileged move to Trash.
                let outcome = CleanupService.moveToTrash(
                    items: dedup,
                    summaryTitle: summaryTitle,
                    recordHistory: false,
                    playSound: false,
                    quitRunning: quitRunning
                )
                for u in outcome.movedURLs {
                    allMovedPaths.insert(u.standardizedFileURL.path)
                }
                if let b = outcome.batch {
                    allRecords.append(contentsOf: b.records)
                }
                totalFreed += outcome.freedBytes
                allBenignStubURLs.append(contentsOf: outcome.benignStubURLs)
                allBenignStubBytes += outcome.benignStubBytes
                if outcome.needsFDA { needsFDA = true }
                for f in outcome.failed {
                    allErrors.append("\(f.url.lastPathComponent): \(f.reason)")
                }

                // Step 2: Automatically escalate ANY permission-denied items in ONE admin prompt!
                if !outcome.needsElevation.isEmpty {
                    let elevCount = outcome.needsElevation.count
                    await MainActor.run { [weak self] in
                        self?.deletingLabel = "Запрос прав администратора (\(RUFormat.items(elevCount)))..."
                        self?.deleteTotalCount = elevCount
                        self?.deleteCurrentIndex = 0
                        self?.deleteProgress = 0.05
                    }
                    if let helper {
                        let req = PrivilegedDeleteRequest(
                            paths: outcome.needsElevation.map { $0.url.path },
                            mode: "trash",
                            trashDir: trashDir,
                            uid: uid,
                            gid: gid,
                            quitRunningApps: quitRunning
                        )
                        let resp = CleanupService.runPrivilegedDelete(
                            helperPath: helper,
                            request: req,
                            onProcessStarted: procHandler,
                            onProgress: progressHandler
                        )
                        if let fatal = resp.fatalError {
                            allErrors.append(fatal)
                        }
                        for r in resp.results {
                            let origURL = URL(fileURLWithPath: r.originalPath)
                            if r.success {
                                allMovedPaths.insert(origURL.standardizedFileURL.path)
                                totalFreed += r.sizeBytes
                                if let tp = r.trashedPath {
                                    allRecords.append(TrashedFileRecord(
                                        originalURL: origURL,
                                        trashedURL: URL(fileURLWithPath: tp),
                                        sizeBytes: r.sizeBytes
                                    ))
                                }
                            } else if let err = r.error {
                                allErrors.append("\(origURL.lastPathComponent): \(err)")
                            }
                        }
                    } else {
                        allErrors.append("Нет прав доступа, а helper macguard-smc не найден.")
                    }
                }
            }

            if !allMovedPaths.isEmpty {
                CleanupService.appendHistory(CleanupHistoryEntry(
                    itemCount: allMovedPaths.count,
                    freedBytes: totalFreed,
                    summary: summaryTitle
                ))
                if playSounds {
                    await MainActor.run { SoundPlayer.playTrashSound(enabled: true) }
                }
            }

            let undoBatch: TrashBatch? = (!permanent && !allRecords.isEmpty)
                ? TrashBatch(summary: summaryTitle, records: allRecords)
                : nil

            let finalMoved = allMovedPaths
            let finalErrors = allErrors
            let finalFreed = totalFreed
            let finalStubCount = allBenignStubURLs.count
            let finalStubBytes = allBenignStubBytes
            let finalNeedsFDA = needsFDA || allErrors.contains {
                $0.contains("Доступ к диску") || $0.contains("Full Disk Access")
            }

            await MainActor.run { [weak self] in
                guard let self else { return }
                self.activeDeleteProcess = nil
                self.isDeleting = false
                self.deleteProgress = 1.0
                self.deleteCurrentItem = ""
                if let undoBatch {
                    self.undoStack.append(undoBatch)
                }
                self.removeDeletedPathsFromState(finalMoved)
                afterComplete?(finalMoved)
                self.history = CleanupService.loadHistory()
                self.recomputeDiskOverview()

                if !finalErrors.isEmpty {
                    self.lastTrashNeedsFDA = finalNeedsFDA
                    self.lastTrashError = finalErrors.joined(separator: "\n")
                } else {
                    self.lastTrashNeedsFDA = false
                }
                if finalErrors.isEmpty && finalStubCount > 0 {
                    let prefix = finalMoved.isEmpty ? "Удалено!" : "\(permanent ? "Уничтожено" : "В Корзину"): \(RUFormat.items(finalMoved.count))."
                    self.showToast("\(prefix) Системные заглушки контейнеров (~\(RUFormat.bytes(finalStubBytes))) macOS очистит после перезагрузки", canUndo: undoBatch != nil)
                } else if !finalMoved.isEmpty {
                    let verb = permanent ? "Уничтожено навсегда" : "В Корзину"
                    self.showToast("\(verb): \(RUFormat.items(finalMoved.count)) (\(RUFormat.bytes(finalFreed)))", canUndo: undoBatch != nil)
                }
            }
        }
    }

    private func removeDeletedPathsFromState(_ deletedPaths: Set<String>) {
        guard !deletedPaths.isEmpty else { return }
        func isDeleted(_ path: String) -> Bool {
            let std = URL(fileURLWithPath: path).standardizedFileURL.path
            return deletedPaths.contains { std == $0 || std.hasPrefix($0 + "/") }
        }
        apps.removeAll { isDeleted($0.url.path) }
        for idx in apps.indices {
            apps[idx].relatedFiles.removeAll { isDeleted($0.url.path) }
            let newCache = apps[idx].relatedFiles.filter { $0.kind.isCacheLike }.reduce(Int64(0)) { $0 + $1.sizeBytes }
            let newSupport = apps[idx].relatedFiles.filter { $0.kind != .appBundle && !$0.kind.isCacheLike }.reduce(Int64(0)) { $0 + $1.sizeBytes }
            let newTotal = apps[idx].relatedFiles.reduce(Int64(0)) { $0 + $1.sizeBytes }
            let old = apps[idx]
            apps[idx] = InstalledAppItem(
                name: old.name, bundleID: old.bundleID, version: old.version, url: old.url,
                architecture: old.architecture, isSystemApp: old.isSystemApp, isRunning: old.isRunning,
                isProtected: old.isProtected, isHardProtected: old.isHardProtected,
                isInDownloads: old.isInDownloads, isUserLocked: old.isUserLocked,
                isAlreadyInTrash: old.isAlreadyInTrash, appBundleBytes: old.appBundleBytes,
                supportDataBytes: newSupport, cacheBytes: newCache, totalBytes: newTotal,
                lastUsedDate: old.lastUsedDate, dateAdded: old.dateAdded, useCount: old.useCount,
                unusedDays: old.unusedDays, ageDays: old.ageDays, category: old.category,
                verdictReason: old.verdictReason, tags: old.tags, relatedFiles: old.relatedFiles
            )
        }
        clutter.removeAll { isDeleted($0.url.path) }
        absoluteQueue.removeAll { isDeleted($0.url.path) }
        hiddenHeavyItems.removeAll { isDeleted($0.url.path) }
        appInternalAudits = appInternalAudits.compactMap { group in
            let remaining = group.items.filter { !isDeleted($0.url.path) }
            guard !remaining.isEmpty else { return nil }
            return AppInternalAuditGroup(
                appName: group.appName,
                appBundlePath: group.appBundlePath,
                rootPaths: group.rootPaths,
                items: remaining
            )
        }
        let remainingGames = steamAudit.games.filter { !isDeleted($0.gameURL.path) }
        let remainingInternal = steamAudit.internalCleanableFolders.filter { !isDeleted($0.url.path) }
        steamAudit = SteamAuditResult(
            steamRootURL: steamAudit.steamRootURL,
            accounts: steamAudit.accounts,
            games: remainingGames,
            internalCleanableFolders: remainingInternal
        )
        refreshTrashSize()
        persistCurrentScanSnapshot()
    }

    public func refreshTrashSize() {
        Task.detached(priority: .utility) { [weak self] in
            let trashURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
            let sz = MetadataHelper.fastDirectorySizeIncludingHidden(at: trashURL)
            await MainActor.run { [weak self] in
                self?.trashBytes = sz
            }
        }
    }

    public func toggleFinderHiddenFiles() {
        let next = !finderShowsHiddenFiles
        finderShowsHiddenFiles = next
        DistributedNotificationCenter.default().postNotificationName(
            NSNotification.Name("com.appcleanerpro.hiddenFilesChanged"),
            object: next ? "1" : "0",
            userInfo: nil,
            deliverImmediately: true
        )
        Task.detached(priority: .userInitiated) { [weak self] in
            FinderHiddenFilesHelper.setShowingHiddenFiles(next)
            await MainActor.run { [weak self] in
                self?.showToast(next ? "Скрытые файлы теперь ВИДНЫ в Finder" : "Скрытые файлы снова СКРЫТЫ в Finder")
            }
        }
    }

    public func resetApp(_ app: InstalledAppItem) {
        let targets = app.relatedFiles
            .filter { $0.kind != .appBundle && !VerdictEngine.isHardCriticalPath($0.url.path) }
            .map { (url: $0.url, sizeBytes: $0.sizeBytes, isProtected: false) }
        guard !targets.isEmpty else {
            showToast("У «\(app.name)» нет данных для сброса")
            return
        }
        inspectedApp = nil
        executeDeletePipeline(targets: targets, summaryTitle: "Сброс приложения: \(app.name)", permanent: false, quitRunning: true)
    }

    public func deleteSubpaths(_ items: [(url: URL, sizeBytes: Int64)], summary: String, permanent: Bool = false) {
        let targets = items
            .filter { !VerdictEngine.isHardCriticalPath($0.url.path) }
            .map { (url: $0.url, sizeBytes: $0.sizeBytes, isProtected: false) }
        guard !targets.isEmpty else { return }
        executeDeletePipeline(targets: targets, summaryTitle: summary, permanent: permanent, quitRunning: true)
    }

    public func emptyTrash() {
        let trashURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
        guard let children = try? FileManager.default.contentsOfDirectory(at: trashURL, includingPropertiesForKeys: nil) else { return }
        let targets = children.map { (url: $0, sizeBytes: MetadataHelper.fastDirectorySizeIncludingHidden(at: $0), isProtected: false) }
        guard !targets.isEmpty else {
            showToast("Корзина уже пуста")
            return
        }
        executeDeletePipeline(targets: targets, summaryTitle: "Очистка Корзины", permanent: true, quitRunning: false)
    }

    // MARK: - Universal App Internal Data Helpers
    public var totalSafeInternalBytes: Int64 {
        appInternalAudits.reduce(0) { $0 + $1.safeToDeleteBytes }
    }

    public var totalReviewInternalBytes: Int64 {
        appInternalAudits.reduce(0) { $0 + $1.reviewBytes }
    }

    public var totalEssentialInternalBytes: Int64 {
        appInternalAudits.reduce(0) { $0 + $1.essentialBytes }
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

    public func refreshHiddenAndSteam() {
        let currentApps = apps
        Task.detached(priority: .userInitiated) { [weak self] in
            DirectorySizeCache.shared.beginSession()
            defer { DirectorySizeCache.shared.endSession() }
            let steam = HiddenDataScanner.scanSteam()
            let internalAudits = HiddenDataScanner.scanAllAppsInternalData(installedApps: currentApps)
            let heavy = HiddenDataScanner.scanHiddenHeavyItems()
            let trashSz = MetadataHelper.fastDirectorySizeIncludingHidden(
                at: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
            )
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.steamAudit = steam
                self.appInternalAudits = internalAudits
                self.hiddenHeavyItems = heavy
                self.trashBytes = trashSz
                self.persistCurrentScanSnapshot()
            }
        }
    }

    // MARK: - Scan Operations
    public func startFullScan() {
        guard !isScanning else { return }
        let flag = CancelFlag()
        cancelFlag = flag
        let currentSettings = settings
        let startedAt = Date()
        isScanning = true
        loadedFromCache = false
        scanProgress = 0.02
        scanPhase = "Подготовка к полному сканированию Mac..."
        scannedCount = 0
        hasFullDiskAccess = CleanupService.hasFullDiskAccess()

        weak var weakStore = self
        Task.detached(priority: .userInitiated) {
            DirectorySizeCache.shared.beginSession()
            defer { DirectorySizeCache.shared.endSession() }

            let appScanner = AppScanner()
            let foundApps = appScanner.scanAllApps(
                settings: currentSettings,
                onProgress: { p in
                    Task { @MainActor in
                        guard let store = weakStore, store.isScanning else { return }
                        store.scanPhase = p.phase
                        store.scannedCount = p.scannedCount
                        store.scanProgress = p.fraction * 0.55
                    }
                },
                isCancelled: { flag.isCancelled() }
            )

            if flag.isCancelled() {
                await MainActor.run {
                    weakStore?.isScanning = false
                    weakStore?.scanPhase = "Сканирование остановлено"
                }
                return
            }

            let diskScanner = DeepDiskScanner()
            let foundClutter = diskScanner.scanAll(
                installedApps: foundApps,
                settings: currentSettings,
                onProgress: { p in
                    Task { @MainActor in
                        guard let store = weakStore, store.isScanning else { return }
                        store.scanPhase = p.phase
                        store.scannedCount = foundApps.count + p.scannedCount
                        store.scanProgress = 0.55 + p.fraction * 0.35
                    }
                },
                isCancelled: { flag.isCancelled() }
            )

            await MainActor.run {
                weakStore?.scanPhase = "Анализ скрытых данных всех приложений и Steam..."
                weakStore?.scanProgress = 0.90
            }
            let steamRes = HiddenDataScanner.scanSteam()
            let internalAudits = HiddenDataScanner.scanAllAppsInternalData(installedApps: foundApps)
            let hiddenRes = HiddenDataScanner.scanHiddenHeavyItems()
            let trashSz = MetadataHelper.fastDirectorySizeIncludingHidden(
                at: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
            )
            let elapsed = Date().timeIntervalSince(startedAt)

            let snap = SavedScanSnapshot(
                savedAt: Date(),
                durationSeconds: elapsed,
                apps: foundApps,
                clutter: foundClutter,
                steamAudit: steamRes,
                hiddenHeavyItems: hiddenRes,
                appInternalAudits: internalAudits,
                trashBytes: trashSz
            )
            ScanCacheStore.save(snap)

            let reclaimable = foundApps.filter { ($0.category == .mustDelete || $0.category == .recommended) && !$0.isProtected }.reduce(Int64(0)) { $0 + $1.totalBytes }
                + foundClutter.filter { ($0.category == .mustDelete || $0.category == .recommended) && !$0.isProtected }.reduce(Int64(0)) { $0 + $1.sizeBytes }
            let freeVol = DiskOverview.readCurrentVolume().freeBytes
            ScanCacheStore.appendScanHistory(ScanHistoryRecord(
                date: snap.savedAt,
                durationSeconds: elapsed,
                appsCount: foundApps.count,
                clutterCount: foundClutter.count,
                reclaimableBytes: reclaimable,
                freeDiskBytes: freeVol
            ))
            let updatedHistory = ScanCacheStore.loadScanHistory()

            await MainActor.run {
                guard let store = weakStore else { return }
                store.apps = foundApps
                store.clutter = foundClutter
                store.steamAudit = steamRes
                store.appInternalAudits = internalAudits
                store.hiddenHeavyItems = hiddenRes
                store.trashBytes = trashSz
                store.lastScanDuration = elapsed
                store.lastScanDate = snap.savedAt
                store.scanHistory = updatedHistory
                store.recomputeDiskOverview()
                store.isScanning = false
                store.hasCompletedScan = true
                store.scanProgress = 1.0
                store.scanPhase = "Сканирование завершено"
                store.showToast(String(format: "Скан завершён за %.1f сек и сохранён", elapsed))
            }
        }
    }

    public func cancelScan() {
        cancelFlag?.cancel()
        isScanning = false
        scanPhase = "Остановлено"
    }

    public func inspectDroppedURLs(_ urls: [URL]) {
        guard let first = urls.first(where: { $0.pathExtension.lowercased() == "app" }) else {
            showToast("Перетащите файл приложения с расширением .app")
            return
        }
        let currentSettings = settings
        Task.detached(priority: .userInitiated) { [weak self] in
            let scanner = AppScanner()
            let inspected = scanner.inspectSingleApp(at: first, settings: currentSettings)
            await MainActor.run { [weak self] in
                self?.inspectedApp = inspected
            }
        }
    }

    public func recomputeDiskOverview() {
        let mustApps = apps.filter { $0.category == .mustDelete && !$0.isProtected }.reduce(Int64(0)) { $0 + $1.totalBytes }
        let recApps = apps.filter { $0.category == .recommended && !$0.isProtected }.reduce(Int64(0)) { $0 + $1.totalBytes }
        let revApps = apps.filter { $0.category == .review && !$0.isProtected }.reduce(Int64(0)) { $0 + $1.totalBytes }

        let mustClutter = clutter.filter { $0.category == .mustDelete && !$0.isProtected }.reduce(Int64(0)) { $0 + $1.sizeBytes }
        let recClutter = clutter.filter { $0.category == .recommended && !$0.isProtected }.reduce(Int64(0)) { $0 + $1.sizeBytes }
        let revClutter = clutter.filter { $0.category == .review && !$0.isProtected }.reduce(Int64(0)) { $0 + $1.sizeBytes }

        diskOverview = DiskOverview.readCurrentVolume(
            mustDeleteBytes: mustApps + mustClutter,
            recommendedBytes: recApps + recClutter,
            reviewBytes: revApps + revClutter
        )
    }

    public func categoryCount(_ cat: SafetyCategory) -> Int {
        apps.filter { $0.category == cat }.count + clutter.filter { $0.category == cat }.count
    }

    public func categoryBytes(_ cat: SafetyCategory) -> Int64 {
        apps.filter { $0.category == cat }.reduce(Int64(0)) { $0 + $1.totalBytes }
            + clutter.filter { $0.category == cat }.reduce(Int64(0)) { $0 + $1.sizeBytes }
    }

    public func sectionBytes(_ section: ClutterSection) -> Int64 {
        clutter.filter { $0.section == section && !$0.isOriginalCopy && !$0.isProtected }.reduce(Int64(0)) { $0 + $1.sizeBytes }
    }

    public func sectionCount(_ section: ClutterSection) -> Int {
        clutter.filter { $0.section == section }.count
    }

    public func cleanAppCacheOnly(_ app: InstalledAppItem) {
        let targets = app.relatedFiles
            .filter { $0.kind.isCacheLike && !$0.isProtected }
            .map { (url: $0.url, sizeBytes: $0.sizeBytes, isProtected: $0.isProtected) }
        guard !targets.isEmpty else {
            showToast("У «\(app.name)» нет кэша для очистки")
            return
        }
        executeDeletePipeline(targets: targets, summaryTitle: "Очистка кэша: \(app.name)", permanent: false, quitRunning: false)
    }

    public func deleteSelectedFilesOfApp(_ app: InstalledAppItem, permanent: Bool = false) {
        let targets = app.relatedFiles
            .filter { $0.isSelected && !VerdictEngine.isHardCriticalPath($0.url.path) }
            .map { (url: $0.url, sizeBytes: $0.sizeBytes, isProtected: false) }
        guard !targets.isEmpty else { return }
        let prefix = permanent ? "Абсолютное удаление" : (app.isAlreadyInTrash ? "SmartDelete: хвосты" : "Удаление")
        inspectedApp = nil
        smartDeleteApp = nil
        executeDeletePipeline(targets: targets, summaryTitle: "\(prefix): \(app.name)", permanent: permanent, quitRunning: true)
    }

    public func trashClutterItems(_ items: [ClutterItem], title: String) {
        let targets = items
            .filter { !VerdictEngine.isHardCriticalPath($0.url.path) && !$0.isOriginalCopy }
            .map { (url: $0.url, sizeBytes: $0.sizeBytes, isProtected: false) }
        guard !targets.isEmpty else { return }
        executeDeletePipeline(targets: targets, summaryTitle: title, permanent: false, quitRunning: true)
    }

    public func executeAbsoluteQueue(permanent: Bool) {
        let targets = absoluteQueue
            .map { (url: $0.url, sizeBytes: $0.sizeBytes, isProtected: false) }
        guard !targets.isEmpty else { return }
        let title = permanent
            ? "Абсолютное уничтожение (\(RUFormat.items(targets.count)))"
            : "Принудительно в Корзину (\(RUFormat.items(targets.count)))"
        executeDeletePipeline(targets: targets, summaryTitle: title, permanent: permanent, quitRunning: true)
    }

    public func undoLastDeletion() {
        guard let batch = undoStack.popLast() else { return }
        let outcome = CleanupService.undoBatch(batch, playSound: settings.playSounds)
        if !outcome.failed.isEmpty {
            lastTrashError = outcome.failed.map { "\($0.url.lastPathComponent): \($0.reason)" }.joined(separator: "\n")
        }
        if outcome.restoredCount > 0 {
            showToast("Восстановлено из Корзины: \(RUFormat.items(outcome.restoredCount)) (\(RUFormat.bytes(outcome.restoredBytes)))")
            recomputeDiskOverview()
        } else {
            showToast("Не удалось восстановить файлы")
        }
    }

    public func mustDeleteClutterItems() -> [ClutterItem] {
        clutter.filter { $0.category == .mustDelete && !$0.isProtected && !$0.isOriginalCopy }
    }

    public func showToast(_ text: String, canUndo: Bool = false) {
        toastMessage = text
        toastCanUndo = canUndo
        Task {
            try? await Task.sleep(nanoseconds: canUndo ? 5_500_000_000 : 3_200_000_000)
            if toastMessage == text {
                toastMessage = nil
                toastCanUndo = false
            }
        }
    }
}
