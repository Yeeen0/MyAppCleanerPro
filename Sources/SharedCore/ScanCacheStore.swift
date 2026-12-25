import Foundation

public struct SavedScanSnapshot: Codable, Sendable {
    public let savedAt: Date
    public let durationSeconds: Double
    public let apps: [InstalledAppItem]
    public let clutter: [ClutterItem]
    public let steamAudit: SteamAuditResult
    public let localGames: [LocalGameItem]
    public let hiddenHeavyItems: [HiddenDataItem]
    public let appInternalAudits: [AppInternalAuditGroup]
    public let trashBytes: Int64

    public init(
        savedAt: Date = Date(),
        durationSeconds: Double,
        apps: [InstalledAppItem],
        clutter: [ClutterItem],
        steamAudit: SteamAuditResult,
        localGames: [LocalGameItem] = [],
        hiddenHeavyItems: [HiddenDataItem],
        appInternalAudits: [AppInternalAuditGroup] = [],
        trashBytes: Int64
    ) {
        self.savedAt = savedAt
        self.durationSeconds = durationSeconds
        self.apps = apps
        self.clutter = clutter
        self.steamAudit = steamAudit
        self.localGames = localGames
        self.hiddenHeavyItems = hiddenHeavyItems
        self.appInternalAudits = appInternalAudits
        self.trashBytes = trashBytes
    }

    private enum CodingKeys: String, CodingKey {
        case savedAt, durationSeconds, apps, clutter, steamAudit, localGames, hiddenHeavyItems, appInternalAudits, trashBytes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        savedAt = try c.decode(Date.self, forKey: .savedAt)
        durationSeconds = try c.decode(Double.self, forKey: .durationSeconds)
        apps = try c.decode([InstalledAppItem].self, forKey: .apps)
        clutter = try c.decode([ClutterItem].self, forKey: .clutter)
        steamAudit = try c.decode(SteamAuditResult.self, forKey: .steamAudit)
        localGames = try c.decodeIfPresent([LocalGameItem].self, forKey: .localGames) ?? []
        hiddenHeavyItems = try c.decode([HiddenDataItem].self, forKey: .hiddenHeavyItems)
        appInternalAudits = try c.decodeIfPresent([AppInternalAuditGroup].self, forKey: .appInternalAudits) ?? []
        trashBytes = try c.decode(Int64.self, forKey: .trashBytes)
    }
}

public struct ScanHistoryRecord: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public let date: Date
    public let durationSeconds: Double
    public let appsCount: Int
    public let clutterCount: Int
    public let reclaimableBytes: Int64
    public let freeDiskBytes: Int64

    public init(
        id: UUID = UUID(),
        date: Date = Date(),
        durationSeconds: Double,
        appsCount: Int,
        clutterCount: Int,
        reclaimableBytes: Int64,
        freeDiskBytes: Int64
    ) {
        self.id = id
        self.date = date
        self.durationSeconds = durationSeconds
        self.appsCount = appsCount
        self.clutterCount = clutterCount
        self.reclaimableBytes = reclaimableBytes
        self.freeDiskBytes = freeDiskBytes
    }
}

public enum ScanCacheStore {
    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    public static func save(_ snapshot: SavedScanSnapshot, to url: URL = AppPaths.lastScanURL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? encoder.encode(snapshot) {
            try? data.write(to: url, options: .atomic)
        }
    }

    public static func load(from url: URL = AppPaths.lastScanURL) -> SavedScanSnapshot? {
        guard let data = try? Data(contentsOf: url),
              let snap = try? decoder.decode(SavedScanSnapshot.self, from: data) else {
            return nil
        }
        return snap
    }

    public static func clear(url: URL = AppPaths.lastScanURL) {
        try? FileManager.default.removeItem(at: url)
    }

    public static func loadScanHistory(from url: URL = AppPaths.scanHistoryURL) -> [ScanHistoryRecord] {
        guard let data = try? Data(contentsOf: url),
              let list = try? decoder.decode([ScanHistoryRecord].self, from: data) else {
            return []
        }
        return list.sorted { $0.date > $1.date }
    }

    public static func appendScanHistory(_ record: ScanHistoryRecord, to url: URL = AppPaths.scanHistoryURL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var list = loadScanHistory(from: url)
        list.insert(record, at: 0)
        if list.count > 30 {
            list = Array(list.prefix(30))
        }
        if let data = try? encoder.encode(list) {
            try? data.write(to: url, options: .atomic)
        }
    }
}
