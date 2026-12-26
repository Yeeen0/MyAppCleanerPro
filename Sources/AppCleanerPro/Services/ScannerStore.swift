import Foundation
import Observation
import AppKit
import SharedCore

/// State of the whole application. Behaviour lives in topical extensions:
/// `+Scan` (scanning and saved results), `+Deletion` (Trash, shred, undo), `+Protection` (settings and locks),
/// `+Queries` (derived data for the views).
@MainActor
@Observable
public final class ScannerStore {
    public var apps: [InstalledAppItem] = []
    public var clutter: [ClutterItem] = []
    public var diskOverview: DiskOverview = DiskOverview.readCurrentVolume()
    public var summary = ScanSummary()
    public var history: [CleanupHistoryEntry] = []
    public var settings: AppSettings = AppSettingsStore.load()
    public var hasFullDiskAccess: Bool = CleanupService.hasFullDiskAccess()

    public var undoStack: [UndoEntry] = []
    public var receipts: [OperationReceipt] = OperationReceiptStore.load()
    public var latestReceipt: OperationReceipt?
    public var presentedReceipt: OperationReceipt?
    public var quarantineBatches: [QuarantineBatchRecord] = []
    public var smartDeleteActive: Bool = false
    public var smartWatchActive: Bool = false
    public var smartDeleteApp: InstalledAppItem?
    public var absoluteQueue: [AbsoluteTargetItem] = []
    public var absoluteRejectedNotice: String?
    /// Collector basket of the disk map: files and folders picked on different levels.
    public var basket: [AbsoluteTargetItem] = []

    public var steamAudit: SteamAuditResult = .empty
    public var localGames: [LocalGameItem] = []
    public var hiddenHeavyItems: [HiddenDataItem] = []
    public var appInternalAudits: [AppInternalAuditGroup] = []
    public var isRefreshingHidden: Bool = false
    public var focusedInternalAppName: String?
    public var diskExplorerTargetURL: URL?
    public var trashBytes: Int64 = 0
    public var growth: [ScanGrowthItem] = []
    public var finderShowsHiddenFiles: Bool = FinderHiddenFilesHelper.isShowingHiddenFiles()

    public var isScanning: Bool = false
    public var isStoppingScan: Bool = false
    public var isDeleting: Bool = false
    public var isStoppingDeletion: Bool = false
    public var isUndoing: Bool = false
    public var isPurgingQuarantine: Bool = false
    public var hasLoadedQuarantineBatches: Bool = false
    /// Unified file-mutation lock across deletion, Undo, quarantine purge, and empty trash (`#12`).
    public var isMutatingFiles: Bool { isDeleting || isUndoing || isPurgingQuarantine }
    public var deletion = DeletionProgress()
    public var hasCompletedScan: Bool = false
    /// True for the short moment between launch and the saved scan appearing on screen.
    public var isLoadingSavedScan: Bool = false
    public var scanPhase: String = ""
    public var scanProgress: Double = 0.0
    public var scannedCount: Int = 0
    public var lastScanDate: Date?
    public var lastScanDuration: Double?
    public var loadedFromCache: Bool = false
    public var scanHistory: [ScanHistoryRecord] = []
    public var timelineSnapshots: [StorageTimelineSnapshot] = StorageTimelineStore.loadArchive().snapshots
    public var regrowthArchive: RegrowthArchive = RegrowthStore.load()
    /// Lightweight reverse-ownership index synchronized with `apps` (zero disk I/O on MainActor).
    @ObservationIgnored public var appDependencyIndex: AppDependencyIndex = AppDependencyIndex(apps: [], appGroupsProvider: { _ in [] })

    public var selectedDestination: SidebarDestination = .dashboard
    public var isPaletteOpen: Bool = false
    public var inspectedApp: InstalledAppItem?
    public var pendingURLCommand: AppURLCommand?
    public var toast: Toast?
    public var showSafeCleanupConfirm: Bool = false
    public var lastTrashError: String?
    public var lastTrashNeedsFDA: Bool = false

    /// Incremented after every deletion and Undo so Disk Explorer invalidates and refreshes its view.
    public var diskMutationVersion: Int = 0
    /// Isolated bounded LRU size cache for Disk Explorer (never holds global `DirectorySizeCache.shared` open).
    @ObservationIgnored public let diskExplorerCache = DirectorySizeCache(maxEntries: 512, alwaysActive: true)

    @ObservationIgnored var scanFlag: CancelFlag?
    @ObservationIgnored var deleteFlag: CancelFlag?
    @ObservationIgnored var receiptResampleTask: Task<Void, Never>?
    @ObservationIgnored var smartDeleteWatcher: SmartDeleteWatcher?
    @ObservationIgnored var workspaceWatcher: WorkspaceChangeWatcher?
    /// Changes with every new scan, so results that belong to an older one are not put back by undo.
    @ObservationIgnored var scanGeneration = 0
    /// Set by the app: battery commands from `appcleanerpro://battery` links.
    @ObservationIgnored public var onBatteryCommand: ((AppURLCommand.BatteryChange) -> Void)?

    public struct DeletionProgress: Equatable {
        public var label = ""
        public var fraction = 0.0
        public var currentIndex = 0
        public var totalCount = 0
        public var currentItem = ""
        public var completedBytes: Int64 = 0
    }

    public struct Toast: Identifiable, Equatable {
        public let id = UUID()
        public let text: String
        public let canUndo: Bool
    }

    public init() {
        configureSmartDeleteWatcher()
        configureWorkspaceWatcher()
        loadSavedScan()
    }

    // MARK: - Toasts

    public func showToast(_ text: String, canUndo: Bool = false) {
        let next = Toast(text: text, canUndo: canUndo)
        toast = next
        Task {
            try? await Task.sleep(nanoseconds: canUndo ? 5_500_000_000 : 3_200_000_000)
            // Compared by id: the same text shown again must get its full time.
            if toast?.id == next.id { toast = nil }
        }
    }

    // MARK: - Links from Finder, Shortcuts and scripts

    /// All incoming `appcleanerpro://` URLs are treated as untrusted input:
    /// `.open` and `.toggleHiddenFiles` (harmless reversible Finder hidden-files toggle) run immediately;
    /// `.setHidden` and `.queueForDeletion` ALWAYS require explicit UI confirmation;
    /// `.battery` requires confirmation unless the user opted into `settings.allowUnconfirmedBatteryURLs`.
    public func handleCustomURL(_ url: URL) {
        guard let command = AppURLCommand.parse(url) else {
            showToast("Отклонена некорректная ссылка appcleanerpro://")
            return
        }
        if command.requiresConfirmation(allowUnconfirmedBatteryURLs: settings.allowUnconfirmedBatteryURLs) {
            bringMainWindowToFront()
            pendingURLCommand = command
            return
        }
        executeURLCommand(command)
    }

    public func confirmPendingURLCommand() {
        guard let command = pendingURLCommand else { return }
        pendingURLCommand = nil
        executeURLCommand(command)
    }

    private func executeURLCommand(_ command: AppURLCommand) {
        switch command {
        case .open:
            bringMainWindowToFront()
        case .toggleHiddenFiles:
            toggleFinderHiddenFiles()
        case .setHidden(let hidden, let paths):
            setHiddenFlag(hidden, paths: paths)
        case .queueForDeletion(let paths):
            if !paths.isEmpty { addAbsoluteURLs(paths.map { URL(fileURLWithPath: $0) }) }
            selectedDestination = .absoluteDeleter
            bringMainWindowToFront()
        case .battery(let change):
            onBatteryCommand?(change)
            showToast("Настройки зарядки изменены")
        }
    }

    public func cancelPendingURLCommand() {
        pendingURLCommand = nil
    }

    /// Computes Storage Replay slice comparisons against a historical day key using the local-only HMAC key.
    public func timelineComparisons(
        baselineDayKey: String,
        forNodes nodes: [DiskTreeNode]
    ) -> (comparisons: [String: DiskSliceComparison], scopeMismatchNote: String?) {
        guard let baseline = timelineSnapshots.first(where: { $0.dayKey == baselineDayKey }),
              let keyData = StorageTimelineStore.loadOrCreateKey() else {
            return ([:], nil)
        }
        var currentMap: [String: Int64] = [:]
        for n in nodes where n.allocatedBytes > 0 {
            currentMap[n.url.standardizedFileURL.path] = n.allocatedBytes
        }
        return StorageTimeline.compare(
            baseline: baseline,
            currentSizesByPath: currentMap,
            currentFDA: hasFullDiskAccess,
            keyData: keyData
        )
    }

    /// Returns the honest cache regrowth observation band for a path when Storage Replay is enabled.
    func applyRegrowthArchive(_ archive: RegrowthArchive) {
        regrowthArchive = archive
    }

    public func regrowthBand(forPath path: String) -> RegrowthBand {
        guard settings.storageTimelineEnabled,
              !regrowthArchive.records.isEmpty,
              let keyData = StorageTimelineStore.loadOrCreateKey() else {
            return .insufficient
        }
        return RegrowthTracker.band(forPath: path, in: regrowthArchive, keyData: keyData)
    }

    /// Re-orders Need Space candidates strictly within their existing `RecoveryCostTier` when `.keepForWeek` is active.
    public func orderedPlannerCandidates(
        _ candidates: [CleanupPlanCandidate],
        horizon: CleanupHorizonMode
    ) -> [CleanupPlanCandidate] {
        guard horizon == .keepForWeek, settings.storageTimelineEnabled else { return candidates }
        let keyData = StorageTimelineStore.loadOrCreateKey()
        return RegrowthTracker.orderedWithinTiers(candidates, mode: horizon, archive: regrowthArchive, keyData: keyData)
    }

    /// Deletes local Storage Replay history, regrowth observations, and the local HMAC key without affecting Undo journals.
    public func clearStorageTimeline() {
        StorageTimelineStore.clearAll()
        RegrowthStore.clear()
        timelineSnapshots = []
        regrowthArchive = RegrowthArchive()
        showToast("История роста (Storage Replay), наблюдения кэшей и локальный ключ очищены")
    }

    func bringMainWindowToFront() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.windows.first(where: { $0.canBecomeMain })?.makeKeyAndOrderFront(nil)
    }

    private func setHiddenFlag(_ hidden: Bool, paths: [String]) {
        let safePaths = paths.filter { !VerdictEngine.isHardCriticalPath($0) }
        guard !safePaths.isEmpty else { return }
        Task.detached(priority: .userInitiated) { [weak self] in
            let changed = ProcessRunner.run("/usr/bin/chflags", [hidden ? "hidden" : "nohidden"] + safePaths, timeout: 10).succeeded
            await self?.showToast(changed ? "\(hidden ? "Скрыто" : "Показано"): \(safePaths.count)" : "Не удалось изменить видимость файлов")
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
            await self?.showToast(next ? "Скрытые файлы теперь видны в Finder" : "Скрытые файлы снова скрыты в Finder")
        }
    }
}
