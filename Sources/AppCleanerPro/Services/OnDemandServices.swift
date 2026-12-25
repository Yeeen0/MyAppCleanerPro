import Foundation
import Observation
import SharedCore

// Heavy checks that start only when the user opens their screen or presses a button. None of them takes
// part in the full scan, in the launch of the app or in --smoke-scan.

@MainActor
public final class OnDemandServices {
    public let devStorage = DevStorageService()
    public let startup = StartupAuditService()
    public let freeSpace = FreeSpaceService()
    public let updates = UpdateService()
    /// Read once: a handful of folder listings.
    public private(set) lazy var casks = HomebrewCaskIndex()

    public init() {}
}

/// Developer caches, virtual machines and local AI models.
@MainActor
@Observable
public final class DevStorageService {
    public private(set) var items: [DevStorageItem] = []
    public private(set) var isLoading = false
    public private(set) var hasLoaded = false

    public init() {}

    public func load() {
        guard !isLoading else { return }
        isLoading = true
        Task.detached(priority: .userInitiated) { [weak self] in
            DirectorySizeCache.shared.beginSession()
            defer { DirectorySizeCache.shared.endSession() }
            await self?.show(DevStorageScanner().scan())
        }
    }

    private func show(_ found: [DevStorageItem]) {
        items = found
        isLoading = false
        hasLoaded = true
    }

    /// Files to delete for one item. An Ollama model also owns blobs, minus those shared with other models.
    public static func removalTargets(for item: DevStorageItem) -> [(url: URL, sizeBytes: Int64)] {
        guard item.url.path.contains("/.ollama/models/manifests/") else { return [(item.url, item.sizeBytes)] }
        return OllamaLibrary().removalURLs(forManifest: item.url).map {
            ($0, MetadataHelper.fastDirectorySizeIncludingHidden(at: $0))
        }
    }

    public func drop(_ item: DevStorageItem) { items.removeAll { $0.id == item.id } }
}

/// Programs that start by themselves, with their signatures.
@MainActor
@Observable
public final class StartupAuditService {
    public private(set) var items: [PersistenceItem] = []
    public private(set) var isLoading = false
    public private(set) var hasLoaded = false
    public private(set) var busyID: String?
    public var lastError: String?

    public init() {}

    public func load() {
        guard !isLoading else { return }
        isLoading = true
        Task.detached(priority: .userInitiated) { [weak self] in
            await self?.show(PersistenceAuditor.scan())
        }
    }

    private func show(_ found: [PersistenceItem]) {
        items = found
        isLoading = false
        hasLoaded = true
        busyID = nil
    }

    public func setEnabled(_ enabled: Bool, item: PersistenceItem) {
        guard busyID == nil else { return }
        busyID = item.id
        Task.detached(priority: .userInitiated) { [weak self] in
            let error = PersistenceAuditor.setEnabled(enabled, item: item)
            let items = PersistenceAuditor.scan()
            await self?.finishToggle(error: error, items: items)
        }
    }

    private func finishToggle(error: String?, items: [PersistenceItem]) {
        lastError = error
        show(items)
    }
}

/// Space that ordinary cleaning cannot reach: Time Machine snapshots and local copies of iCloud files.
@MainActor
@Observable
public final class FreeSpaceService {
    public private(set) var snapshots: [TimeMachineSnapshot] = []
    public private(set) var cloudFiles: [CloudFile] = []
    public private(set) var isLoading = false
    public private(set) var hasLoaded = false
    public private(set) var isWorking = false
    public var message: String?

    public init() {}

    public func load() {
        guard !isLoading else { return }
        isLoading = true
        Task.detached(priority: .userInitiated) { [weak self] in
            let snapshots = TimeMachineSnapshots.list()
            await self?.show(snapshots)
            let files = CloudFileScanner.scan()
            await self?.show(files)
        }
    }

    private func show(_ found: [TimeMachineSnapshot]) { snapshots = found }

    private func show(_ found: [CloudFile]) {
        cloudFiles = found
        isLoading = false
        hasLoaded = true
    }

    public func delete(_ snapshot: TimeMachineSnapshot) {
        guard !isWorking else { return }
        guard let command = AdminCommandPolicy.deleteSnapshotShellCommand(stamp: snapshot.stamp) else {
            message = "Некорректный формат штампа снимка Time Machine."
            return
        }
        isWorking = true
        message = nil
        Task.detached(priority: .userInitiated) { [weak self] in
            let result = HelperLocator.runShellAsAdministrator(command)
            let remaining = TimeMachineSnapshots.list()
            let isGone = !remaining.contains { $0.stamp == snapshot.stamp }
            let text = isGone ? "Снимок удалён" : (result.stderr.contains("-128") ? "Удаление снимка отменено" : "Снимок удалить не удалось")
            await self?.finish(snapshots: remaining, message: text)
        }
    }

    private func finish(snapshots remaining: [TimeMachineSnapshot], message text: String) {
        snapshots = remaining
        message = text
        isWorking = false
    }

    public func evict(_ files: [CloudFile]) {
        guard !isWorking, !files.isEmpty else { return }
        isWorking = true
        message = nil
        Task.detached(priority: .userInitiated) { [weak self] in
            var done: [CloudFile] = []
            var problems: [String] = []
            for file in files {
                do {
                    try CloudFileScanner.evict(file)
                    done.append(file)
                } catch {
                    problems.append("\(file.url.lastPathComponent): \(error.localizedDescription)")
                }
            }
            await self?.finish(evicted: done, problems: problems)
        }
    }

    private func finish(evicted: [CloudFile], problems: [String]) {
        let gone = Set(evicted.map(\.id))
        cloudFiles.removeAll { gone.contains($0.id) }
        let freed = evicted.reduce(Int64(0)) { $0 + $1.sizeBytes }
        var parts: [String] = []
        if !evicted.isEmpty { parts.append("Выгружено \(RUFormat.files(evicted.count)) (\(RUFormat.bytes(freed))). Файлы остались в iCloud.") }
        parts.append(contentsOf: problems.prefix(3))
        message = parts.joined(separator: "\n")
        isWorking = false
    }
}

/// Looks for newer versions of apps that publish a Sparkle feed. The only part of the app that uses the
/// network, and only after the button is pressed.
@MainActor
@Observable
public final class UpdateService {
    public struct Update: Identifiable, Equatable, Sendable {
        public var id: String { appPath }
        public let appPath: String
        public let appName: String
        public let installed: String
        public let available: String
    }

    public private(set) var updates: [Update] = []
    public private(set) var isChecking = false
    public private(set) var checkedCount = 0
    public private(set) var totalCount = 0
    public private(set) var failedCount = 0
    public private(set) var lastCheck: Date?

    private enum Outcome: Sendable {
        case newer(Update)
        case current
        case failed
    }

    public init() {}

    public func check(apps: [InstalledAppItem]) {
        guard !isChecking else { return }
        isChecking = true
        updates = []
        checkedCount = 0
        failedCount = 0
        totalCount = 0
        let candidates = apps.filter { !$0.isSystemApp }.map { (url: $0.url, name: $0.name) }
        Task { [weak self] in
            let sources = await Task.detached(priority: .userInitiated) {
                candidates.compactMap { UpdateSource(appURL: $0.url, name: $0.name) }
            }.value
            self?.totalCount = sources.count
            await withTaskGroup(of: Outcome.self) { group in
                var waiting = sources.makeIterator()
                for _ in 0..<6 { if let next = waiting.next() { group.addTask { await Self.look(up: next) } } }
                while let outcome = await group.next() {
                    self?.record(outcome)
                    if let next = waiting.next() { group.addTask { await Self.look(up: next) } }
                }
            }
            self?.isChecking = false
            self?.lastCheck = Date()
        }
    }

    private func record(_ outcome: Outcome) {
        checkedCount += 1
        switch outcome {
        case .newer(let update):
            updates.append(update)
            updates.sort { $0.appName.localizedCaseInsensitiveCompare($1.appName) == .orderedAscending }
        case .failed: failedCount += 1
        case .current: break
        }
    }

    nonisolated private static func look(up source: UpdateSource) async -> Outcome {
        var request = URLRequest(url: source.feedURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.setValue("AppCleanerPro/\(AppVersion.current)", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200, data.count < 10_000_000 else { return .failed }
        let system = ProcessInfo.processInfo.operatingSystemVersion
        let version = "\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)"
        guard let latest = AppcastParser.latest(in: AppcastParser.parse(data), systemVersion: version) else { return .failed }
        guard AppcastParser.isNewer(latest, thanBuild: source.build, shortVersion: source.shortVersion) else { return .current }
        return .newer(Update(
            appPath: source.appPath, appName: source.appName,
            installed: source.shortVersion ?? source.build ?? "?", available: latest.displayVersion
        ))
    }
}
