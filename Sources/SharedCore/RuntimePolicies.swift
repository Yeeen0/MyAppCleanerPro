import Foundation

/// Structured change set emitted by `WorkspaceEventFilter` / `WorkspaceChangeWatcher`.
public struct WorkspaceChangeSet: Equatable, Sendable {
    /// Specific top-level `.app` bundles that were created, updated (`Info.plist`), or deleted.
    public var changedAppURLs: Set<URL>
    /// True only when `/Applications` or `~/Applications` changed without naming a specific `.app`.
    public var appsDirectoryNeedsDiscovery: Bool
    public var gamesChanged: Bool
    public var downloadsChanged: Bool

    public var appsChanged: Bool { !changedAppURLs.isEmpty || appsDirectoryNeedsDiscovery }
    public var isEmpty: Bool { !appsChanged && !gamesChanged && !downloadsChanged }

    public init(
        changedAppURLs: Set<URL> = [],
        appsDirectoryNeedsDiscovery: Bool = false,
        gamesChanged: Bool = false,
        downloadsChanged: Bool = false
    ) {
        self.changedAppURLs = changedAppURLs
        self.appsDirectoryNeedsDiscovery = appsDirectoryNeedsDiscovery
        self.gamesChanged = gamesChanged
        self.downloadsChanged = downloadsChanged
    }

    public mutating func merge(_ other: WorkspaceChangeSet) {
        changedAppURLs.formUnion(other.changedAppURLs)
        appsDirectoryNeedsDiscovery = appsDirectoryNeedsDiscovery || other.appsDirectoryNeedsDiscovery
        gamesChanged = gamesChanged || other.gamesChanged
        downloadsChanged = downloadsChanged || other.downloadsChanged
    }
}

/// Pure, testable FSEvents classifier with Low Power Mode gating and `~/Games` cooldown.
public struct WorkspaceEventFilter: Sendable {
    public let homePath: String
    public let gamesCooldownSeconds: TimeInterval
    private var lastGamesTriggeredAt: Date?

    private static let installerExtensions: Set<String> = ["dmg", "pkg", "mpkg", "iso", "xip", "ipsw", "app"]

    public init(
        homePath: String = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path,
        gamesCooldownSeconds: TimeInterval = 45
    ) {
        self.homePath = URL(fileURLWithPath: homePath).standardizedFileURL.path
        self.gamesCooldownSeconds = max(0, gamesCooldownSeconds)
    }

    /// Classifies a batch of FSEvent paths, honoring Low Power Mode and the `~/Games` cooldown.
    public mutating func process(
        paths: [String],
        now: Date = Date(),
        isLowPowerMode: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled
    ) -> WorkspaceChangeSet {
        guard !isLowPowerMode else { return WorkspaceChangeSet() }

        let userAppsPrefix = "\(homePath)/Applications"
        let gamesPrefix = "\(homePath)/Games"
        let downloadsPrefix = "\(homePath)/Downloads"

        var batch = WorkspaceChangeSet()
        var sawRawAppRoot = false

        for raw in paths {
            let std = URL(fileURLWithPath: raw).standardizedFileURL.path
            if std == "/Applications" || std.hasPrefix("/Applications/") {
                if let appURL = Self.extractRelevantAppBundle(path: std, root: "/Applications") {
                    batch.changedAppURLs.insert(appURL)
                } else if std == "/Applications" {
                    sawRawAppRoot = true
                }
            } else if std == userAppsPrefix || std.hasPrefix(userAppsPrefix + "/") {
                if let appURL = Self.extractRelevantAppBundle(path: std, root: userAppsPrefix) {
                    batch.changedAppURLs.insert(appURL)
                } else if std == userAppsPrefix {
                    sawRawAppRoot = true
                }
            } else if std == gamesPrefix || std.hasPrefix(gamesPrefix + "/") {
                if Self.isNotCooldownBlocked(lastTriggered: lastGamesTriggeredAt, now: now, cooldown: gamesCooldownSeconds) {
                    batch.gamesChanged = true
                }
            } else if std.hasPrefix(downloadsPrefix + "/") {
                let ext = URL(fileURLWithPath: std).pathExtension.lowercased()
                if Self.installerExtensions.contains(ext) {
                    batch.downloadsChanged = true
                }
            }
        }

        if sawRawAppRoot && batch.changedAppURLs.isEmpty {
            batch.appsDirectoryNeedsDiscovery = true
        }
        if batch.gamesChanged {
            lastGamesTriggeredAt = now
        }
        return batch
    }

    private static func isNotCooldownBlocked(lastTriggered: Date?, now: Date, cooldown: TimeInterval) -> Bool {
        guard let lastTriggered else { return true }
        return now.timeIntervalSince(lastTriggered) >= cooldown
    }

    /// Extracts a top-level (depth <= 2) `.app` bundle URL ONLY when the FSEvent touches the `.app` directory
    /// itself, `<app>/Contents`, or `<app>/Contents/Info.plist`. Ignores noisy internal writes (Resources,
    /// Frameworks, caches, `_CodeSignature`) and ignores AppCleaner Pro itself.
    public static func extractRelevantAppBundle(path: String, root: String) -> URL? {
        guard path.hasPrefix(root + "/") else { return nil }
        if path.contains("/AppCleaner Pro.app") { return nil }

        let relative = String(path.dropFirst(root.count + 1))
        let components = relative.split(separator: "/").map(String.init)
        guard !components.isEmpty else { return nil }

        // Look for `.app` at depth 0 (`<root>/Foo.app`) or depth 1 (`<root>/Vendor/Foo.app`).
        let maxSearchDepth = min(2, components.count)
        var appIndex: Int?
        for idx in 0..<maxSearchDepth {
            if components[idx].lowercased().hasSuffix(".app") {
                appIndex = idx
                break
            }
        }
        guard let appIdx = appIndex else { return nil }

        let remainder = Array(components.dropFirst(appIdx + 1))
        let isRelevant: Bool
        switch remainder.count {
        case 0:
            isRelevant = true
        case 1:
            isRelevant = remainder[0] == "Contents"
        case 2:
            isRelevant = remainder[0] == "Contents" && remainder[1] == "Info.plist"
        default:
            isRelevant = false
        }
        guard isRelevant else { return nil }

        let appRel = components[0...appIdx].joined(separator: "/")
        return URL(fileURLWithPath: "\(root)/\(appRel)").standardizedFileURL
    }
}

/// Separates lightweight RAM stats polling (`host_statistics64`) from heavier top-process enumeration
/// (`proc_listallpids` / `ps`), ensuring top processes are NEVER polled unless MemoryView is visible.
public struct MemoryPollingPolicy: Equatable, Sendable {
    public private(set) var statsViewers: Int = 0
    public private(set) var processViewers: Int = 0
    private var processTick: Int = 0

    public var hasAnyLiveViewer: Bool { statsViewers > 0 || processViewers > 0 }
    public var isPollingProcesses: Bool { processViewers > 0 }

    public init() {}

    public mutating func beginLiveStats() {
        statsViewers += 1
    }

    public mutating func endLiveStats() {
        statsViewers = max(0, statsViewers - 1)
    }

    public mutating func beginLiveProcesses() {
        processViewers += 1
        statsViewers += 1
    }

    public mutating func endLiveProcesses() {
        processViewers = max(0, processViewers - 1)
        statsViewers = max(0, statsViewers - 1)
        if processViewers == 0 {
            processTick = 0
        }
    }

    /// Called on each live poll tick. Returns `true` only when a process viewer is active (every 2nd tick).
    public mutating func shouldPollProcessesOnTick() -> Bool {
        guard processViewers > 0 else { return false }
        processTick += 1
        return processTick % 2 == 0
    }
}
