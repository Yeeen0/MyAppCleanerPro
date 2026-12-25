import Foundation

public enum DuplicateKeepRule: String, CaseIterable, Identifiable, Codable, Sendable {
    case oldest
    case newest
    case shortestPath

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .oldest: return "Оставлять самый старый (оригинал)"
        case .newest: return "Оставлять самый новый"
        case .shortestPath: return "Оставлять с самым коротким путём"
        }
    }
}

public enum SoundDetailLevel: String, CaseIterable, Identifiable, Codable, Sendable {
    case resultsOnly
    case all

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .resultsOnly: return "Только итоги (Корзина и возврат)"
        case .all: return "Все 8 тактильных сигналов v4"
        }
    }
}

public enum AppIconChoice: String, CaseIterable, Identifiable, Codable, Sendable {
    case liquidGlass
    case obsidianPro
    case classicCobalt

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .liquidGlass: return "Liquid Glass (macOS 26)"
        case .obsidianPro: return "Тёмный титан Pro"
        case .classicCobalt: return "Классика Кобальт"
        }
    }
}

public struct AppSettings: Codable, Equatable, Sendable {
    public var smartDeleteEnabled: Bool
    public var protectRunningApps: Bool
    /// Kept only so that older settings files stay readable. It never had any effect: system apps are always
    /// protected, and Apple's own downloads such as GarageBand can always be removed.
    public var protectAppleApps: Bool
    public var showProtectedApps: Bool
    public var playSounds: Bool
    public var soundDetail: SoundDetailLevel
    public var unusedAppDaysThreshold: Int
    public var duplicateKeepRule: DuplicateKeepRule
    public var userProtectedPaths: [String]
    public var smartWatchEnabled: Bool
    public var autoRescanWhenStale: Bool
    /// Opt-in for Apple Shortcuts `appcleanerpro://battery?...` without modal confirmation (off by default).
    public var allowUnconfirmedBatteryURLs: Bool
    /// Opt-in local 30-day Storage Replay & regrowth timeline (off by default, stored 0600 locally).
    public var storageTimelineEnabled: Bool
    /// Opt-in daily check against GitHub Releases (off by default).
    public var checkUpdatesAutomatically: Bool
    /// User-selected app icon variant (applied cleanly to dock/app presentation).
    public var appIconChoice: AppIconChoice

    public init(
        smartDeleteEnabled: Bool = true,
        protectRunningApps: Bool = true,
        protectAppleApps: Bool = true,
        showProtectedApps: Bool = true,
        playSounds: Bool = true,
        soundDetail: SoundDetailLevel = .resultsOnly,
        unusedAppDaysThreshold: Int = 90,
        duplicateKeepRule: DuplicateKeepRule = .oldest,
        userProtectedPaths: [String] = [],
        smartWatchEnabled: Bool = true,
        autoRescanWhenStale: Bool = true,
        allowUnconfirmedBatteryURLs: Bool = false,
        storageTimelineEnabled: Bool = false,
        checkUpdatesAutomatically: Bool = false,
        appIconChoice: AppIconChoice = .liquidGlass
    ) {
        self.smartDeleteEnabled = smartDeleteEnabled
        self.protectRunningApps = protectRunningApps
        self.protectAppleApps = protectAppleApps
        self.showProtectedApps = showProtectedApps
        self.playSounds = playSounds
        self.soundDetail = soundDetail
        self.unusedAppDaysThreshold = unusedAppDaysThreshold
        self.duplicateKeepRule = duplicateKeepRule
        self.userProtectedPaths = userProtectedPaths
        self.smartWatchEnabled = smartWatchEnabled
        self.autoRescanWhenStale = autoRescanWhenStale
        self.allowUnconfirmedBatteryURLs = allowUnconfirmedBatteryURLs
        self.storageTimelineEnabled = storageTimelineEnabled
        self.checkUpdatesAutomatically = checkUpdatesAutomatically
        self.appIconChoice = appIconChoice
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.smartDeleteEnabled = try c.decodeIfPresent(Bool.self, forKey: .smartDeleteEnabled) ?? true
        self.protectRunningApps = try c.decodeIfPresent(Bool.self, forKey: .protectRunningApps) ?? true
        self.protectAppleApps = try c.decodeIfPresent(Bool.self, forKey: .protectAppleApps) ?? true
        self.showProtectedApps = try c.decodeIfPresent(Bool.self, forKey: .showProtectedApps) ?? true
        self.playSounds = try c.decodeIfPresent(Bool.self, forKey: .playSounds) ?? true
        self.soundDetail = (try? c.decodeIfPresent(SoundDetailLevel.self, forKey: .soundDetail)) ?? .resultsOnly
        self.unusedAppDaysThreshold = try c.decodeIfPresent(Int.self, forKey: .unusedAppDaysThreshold) ?? 90
        self.duplicateKeepRule = (try? c.decodeIfPresent(DuplicateKeepRule.self, forKey: .duplicateKeepRule)) ?? .oldest
        self.userProtectedPaths = try c.decodeIfPresent([String].self, forKey: .userProtectedPaths) ?? []
        self.smartWatchEnabled = try c.decodeIfPresent(Bool.self, forKey: .smartWatchEnabled) ?? true
        self.autoRescanWhenStale = try c.decodeIfPresent(Bool.self, forKey: .autoRescanWhenStale) ?? true
        self.allowUnconfirmedBatteryURLs = try c.decodeIfPresent(Bool.self, forKey: .allowUnconfirmedBatteryURLs) ?? false
        self.storageTimelineEnabled = try c.decodeIfPresent(Bool.self, forKey: .storageTimelineEnabled) ?? false
        self.checkUpdatesAutomatically = try c.decodeIfPresent(Bool.self, forKey: .checkUpdatesAutomatically) ?? false
        self.appIconChoice = (try? c.decodeIfPresent(AppIconChoice.self, forKey: .appIconChoice)) ?? .liquidGlass
    }

    public static let `default` = AppSettings()

    public func isUserProtected(path: String) -> Bool {
        let std = URL(fileURLWithPath: path).standardizedFileURL.path
        return userProtectedPaths.contains { URL(fileURLWithPath: $0).standardizedFileURL.path == std }
    }
}

public enum AppSettingsStore {
    public static func load(from url: URL = AppPaths.settingsURL) -> AppSettings {
        guard let data = try? Data(contentsOf: url),
              let settings = try? JSONDecoder().decode(AppSettings.self, from: data) else {
            return .default
        }
        return settings
    }

    public static func save(_ settings: AppSettings, to url: URL = AppPaths.settingsURL) {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(settings) {
            try? data.write(to: url, options: .atomic)
        }
    }
}
