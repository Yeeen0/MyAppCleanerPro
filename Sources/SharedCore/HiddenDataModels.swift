import Foundation

public struct SteamAccountInfo: Identifiable, Equatable, Codable, Sendable {
    public var id: String { steamID64 }
    public let steamID64: String
    public let accountName: String
    public let personaName: String
    public let isMostRecent: Bool
    public let lastLoginDate: Date?

    public init(steamID64: String, accountName: String, personaName: String, isMostRecent: Bool, lastLoginDate: Date?) {
        self.steamID64 = steamID64
        self.accountName = accountName
        self.personaName = personaName
        self.isMostRecent = isMostRecent
        self.lastLoginDate = lastLoginDate
    }
}

public struct SteamGameItem: Identifiable, Equatable, Codable, Sendable {
    public var id: String { appID }
    public let appID: String
    public let name: String
    public let installDirName: String
    public let gameURL: URL
    public let manifestURL: URL
    public let sizeBytes: Int64
    public let lastPlayedDate: Date?
    public let daysSincePlayed: Int?
    public let lastOwnerID: String?
    public let ownerAccountName: String?
    public let ownerPersonaName: String?
    public let isFromOtherAccount: Bool

    public var removalURLs: [(url: URL, sizeBytes: Int64)] {
        if manifestURL.standardizedFileURL.path != gameURL.standardizedFileURL.path {
            return [(gameURL, sizeBytes), (manifestURL, 4096)]
        }
        return [(gameURL, sizeBytes)]
    }

    public init(
        appID: String,
        name: String,
        installDirName: String,
        gameURL: URL,
        manifestURL: URL,
        sizeBytes: Int64,
        lastPlayedDate: Date?,
        daysSincePlayed: Int?,
        lastOwnerID: String?,
        ownerAccountName: String?,
        ownerPersonaName: String?,
        isFromOtherAccount: Bool
    ) {
        self.appID = appID
        self.name = name
        self.installDirName = installDirName
        self.gameURL = gameURL
        self.manifestURL = manifestURL
        self.sizeBytes = sizeBytes
        self.lastPlayedDate = lastPlayedDate
        self.daysSincePlayed = daysSincePlayed
        self.lastOwnerID = lastOwnerID
        self.ownerAccountName = ownerAccountName
        self.ownerPersonaName = ownerPersonaName
        self.isFromOtherAccount = isFromOtherAccount
    }
}

public struct SteamAuditResult: Codable, Sendable {
    public let steamRootURL: URL?
    public let accounts: [SteamAccountInfo]
    public let games: [SteamGameItem]
    public let internalCleanableFolders: [HiddenDataItem]

    public static let empty = SteamAuditResult(steamRootURL: nil, accounts: [], games: [], internalCleanableFolders: [])

    public var totalGamesBytes: Int64 { games.reduce(0) { $0 + $1.sizeBytes } }
    public var otherAccountGamesBytes: Int64 { games.filter(\.isFromOtherAccount).reduce(0) { $0 + $1.sizeBytes } }

    public init(
        steamRootURL: URL?,
        accounts: [SteamAccountInfo],
        games: [SteamGameItem],
        internalCleanableFolders: [HiddenDataItem]
    ) {
        self.steamRootURL = steamRootURL
        self.accounts = accounts
        self.games = games
        self.internalCleanableFolders = internalCleanableFolders
    }
}

public struct FolderChildItem: Identifiable, Sendable {
    public var id: String { url.standardizedFileURL.path }
    public let url: URL
    public let name: String
    public let sizeBytes: Int64
    public let isDirectory: Bool
    public let isHidden: Bool
    public let ageDays: Int?
    public let isHardProtected: Bool
    public let percentOfParent: Double
    /// Apparent size when it is much larger than the space really occupied, otherwise nil.
    public let logicalBytes: Int64?

    public init(
        url: URL,
        name: String,
        sizeBytes: Int64,
        isDirectory: Bool,
        isHidden: Bool,
        ageDays: Int?,
        isHardProtected: Bool,
        percentOfParent: Double,
        logicalBytes: Int64? = nil
    ) {
        self.url = url
        self.name = name
        self.sizeBytes = sizeBytes
        self.isDirectory = isDirectory
        self.isHidden = isHidden
        self.ageDays = ageDays
        self.isHardProtected = isHardProtected
        self.percentOfParent = percentOfParent
        self.logicalBytes = logicalBytes
    }
}

public enum AppInternalSafety: String, Codable, CaseIterable, Sendable {
    case safeToDelete
    case reviewHeavy
    case essentialKeep

    public var title: String {
        switch self {
        case .safeToDelete: return "Безопасно удалить"
        case .reviewHeavy: return "Проверить"
        case .essentialKeep: return "Нужно приложению"
        }
    }

    public var shortTitle: String {
        switch self {
        case .safeToDelete: return "Безопасно"
        case .reviewHeavy: return "Проверить"
        case .essentialKeep: return "Нужно"
        }
    }

    public var sortRank: Int {
        switch self {
        case .safeToDelete: return 0
        case .reviewHeavy: return 1
        case .essentialKeep: return 2
        }
    }
}

public struct AppInternalDataItem: Identifiable, Codable, Hashable, Sendable {
    public var id: String { url.standardizedFileURL.path }
    public let appName: String
    public let appBundlePath: String?
    public let title: String
    public let relativePath: String
    public let url: URL
    public let sizeBytes: Int64
    public let ageDays: Int?
    public let safety: AppInternalSafety
    public let explanation: String
    public let kindLabel: String

    public init(
        appName: String,
        appBundlePath: String?,
        title: String,
        relativePath: String,
        url: URL,
        sizeBytes: Int64,
        ageDays: Int?,
        safety: AppInternalSafety,
        explanation: String,
        kindLabel: String
    ) {
        self.appName = appName
        self.appBundlePath = appBundlePath
        self.title = title
        self.relativePath = relativePath
        self.url = url
        self.sizeBytes = sizeBytes
        self.ageDays = ageDays
        self.safety = safety
        self.explanation = explanation
        self.kindLabel = kindLabel
    }
}

public struct AppInternalAuditGroup: Identifiable, Codable, Sendable {
    public var id: String { appName.lowercased() }
    public let appName: String
    public let appBundlePath: String?
    public let rootPaths: [String]
    public var items: [AppInternalDataItem]

    public var safeToDeleteBytes: Int64 {
        items.filter { $0.safety == .safeToDelete }.reduce(0) { $0 + $1.sizeBytes }
    }

    public var reviewBytes: Int64 {
        items.filter { $0.safety == .reviewHeavy }.reduce(0) { $0 + $1.sizeBytes }
    }

    public var essentialBytes: Int64 {
        items.filter { $0.safety == .essentialKeep }.reduce(0) { $0 + $1.sizeBytes }
    }

    public var totalAuditedBytes: Int64 {
        items.reduce(0) { $0 + $1.sizeBytes }
    }

    public var safeItemCount: Int {
        items.filter { $0.safety == .safeToDelete }.count
    }

    public var reviewItemCount: Int {
        items.filter { $0.safety == .reviewHeavy }.count
    }

    public var essentialItemCount: Int {
        items.filter { $0.safety == .essentialKeep }.count
    }

    public init(
        appName: String,
        appBundlePath: String?,
        rootPaths: [String],
        items: [AppInternalDataItem]
    ) {
        self.appName = appName
        self.appBundlePath = appBundlePath
        self.rootPaths = rootPaths
        self.items = items
    }
}

public struct LocalGameItem: Identifiable, Equatable, Codable, Sendable {
    public var id: String { url.standardizedFileURL.path }
    public let name: String
    public let source: String
    public let url: URL
    public let sizeBytes: Int64
    public let ageDays: Int?
    public let isAppBundle: Bool
    public let relatedAppName: String?

    public init(
        name: String,
        source: String,
        url: URL,
        sizeBytes: Int64,
        ageDays: Int?,
        isAppBundle: Bool = false,
        relatedAppName: String? = nil
    ) {
        self.name = name
        self.source = source
        self.url = url
        self.sizeBytes = sizeBytes
        self.ageDays = ageDays
        self.isAppBundle = isAppBundle
        self.relatedAppName = relatedAppName
    }
}

public struct HiddenDataItem: Identifiable, Codable, Sendable {
    public var id: String { url.standardizedFileURL.path }
    public let title: String
    public let subtitle: String
    public let url: URL
    public let sizeBytes: Int64
    public let ageDays: Int?
    public let isDirectory: Bool
    public let isHiddenDotfile: Bool
    public let category: SafetyCategory
    public let verdictReason: String
    public let tags: [SmartTag]

    public init(
        title: String,
        subtitle: String,
        url: URL,
        sizeBytes: Int64,
        ageDays: Int?,
        isDirectory: Bool,
        isHiddenDotfile: Bool,
        category: SafetyCategory,
        verdictReason: String,
        tags: [SmartTag]
    ) {
        self.title = title
        self.subtitle = subtitle
        self.url = url
        self.sizeBytes = sizeBytes
        self.ageDays = ageDays
        self.isDirectory = isDirectory
        self.isHiddenDotfile = isHiddenDotfile
        self.category = category
        self.verdictReason = verdictReason
        self.tags = tags
    }
}
