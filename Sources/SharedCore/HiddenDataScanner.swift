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
        [
            (gameURL, sizeBytes),
            (manifestURL, 4096)
        ]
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

    public init(
        url: URL,
        name: String,
        sizeBytes: Int64,
        isDirectory: Bool,
        isHidden: Bool,
        ageDays: Int?,
        isHardProtected: Bool,
        percentOfParent: Double
    ) {
        self.url = url
        self.name = name
        self.sizeBytes = sizeBytes
        self.isDirectory = isDirectory
        self.isHidden = isHidden
        self.ageDays = ageDays
        self.isHardProtected = isHardProtected
        self.percentOfParent = percentOfParent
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

public enum FinderHiddenFilesHelper {
    public static func isShowingHiddenFiles() -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        p.arguments = ["read", "com.apple.finder", "AppleShowAllFiles"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        let outData = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let out = (String(data: outData, encoding: .utf8) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return out == "1" || out == "true" || out == "yes"
    }

    public static func setShowingHiddenFiles(_ show: Bool) {
        let write = Process()
        write.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        write.arguments = ["write", "com.apple.finder", "AppleShowAllFiles", "-bool", show ? "true" : "false"]
        try? write.run()
        write.waitUntilExit()

        let restart = Process()
        restart.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        restart.arguments = ["Finder"]
        try? restart.run()
        restart.waitUntilExit()
    }
}

public enum HiddenDataScanner {
    private static let fm = FileManager.default
    private static let home = FileManager.default.homeDirectoryForCurrentUser.path

    // MARK: - Valve VDF / ACF KeyValues Parser
    /// Minimal fault-tolerant parser for Valve VDF/ACF text files.
    public static func parseVDF(_ content: String) -> [String: Any] {
        var tokens: [String] = []
        var i = content.startIndex
        while i < content.endIndex {
            let ch = content[i]
            if ch == "\"" {
                var j = content.index(after: i)
                var str = ""
                while j < content.endIndex {
                    let c = content[j]
                    if c == "\\" {
                        let next = content.index(after: j)
                        if next < content.endIndex {
                            str.append(content[next])
                            j = content.index(after: next)
                            continue
                        }
                    } else if c == "\"" {
                        j = content.index(after: j)
                        break
                    }
                    str.append(c)
                    j = content.index(after: j)
                }
                tokens.append(str)
                i = j
            } else if ch == "{" || ch == "}" {
                tokens.append(String(ch))
                i = content.index(after: i)
            } else if ch == "/" {
                let next = content.index(after: i)
                if next < content.endIndex && content[next] == "/" {
                    while i < content.endIndex && content[i] != "\n" {
                        i = content.index(after: i)
                    }
                } else {
                    i = next
                }
            } else {
                i = content.index(after: i)
            }
        }

        var idx = 0
        func parseObject() -> [String: Any] {
            var dict: [String: Any] = [:]
            while idx < tokens.count {
                let key = tokens[idx]
                if key == "}" {
                    idx += 1
                    return dict
                }
                idx += 1
                guard idx < tokens.count else { break }
                let next = tokens[idx]
                if next == "{" {
                    idx += 1
                    dict[key] = parseObject()
                } else if next != "}" {
                    dict[key] = next
                    idx += 1
                }
            }
            return dict
        }
        return parseObject()
    }

    public static func parseSteamAccounts(fromLoginUsersVDF content: String) -> [SteamAccountInfo] {
        let root = parseVDF(content)
        guard let users = (root["users"] as? [String: Any]) else { return [] }
        var accounts: [SteamAccountInfo] = []
        for (steamID, raw) in users {
            guard let d = raw as? [String: Any] else { continue }
            let account = (d["AccountName"] as? String) ?? steamID
            let persona = (d["PersonaName"] as? String) ?? account
            let mostRecent = (d["MostRecent"] as? String) == "1"
            let ts = (d["Timestamp"] as? String).flatMap(TimeInterval.init)
            let date = (ts != nil && ts! > 0) ? Date(timeIntervalSince1970: ts!) : nil
            accounts.append(SteamAccountInfo(
                steamID64: steamID,
                accountName: account,
                personaName: persona,
                isMostRecent: mostRecent,
                lastLoginDate: date
            ))
        }
        return accounts.sorted { lhs, rhs in
            if lhs.isMostRecent != rhs.isMostRecent { return lhs.isMostRecent }
            return (lhs.lastLoginDate ?? .distantPast) > (rhs.lastLoginDate ?? .distantPast)
        }
    }

    public static func parseSteamGameManifest(
        _ content: String,
        manifestURL: URL,
        steamAppsDir: URL,
        accounts: [SteamAccountInfo]
    ) -> SteamGameItem? {
        let root = parseVDF(content)
        guard let state = (root["AppState"] as? [String: Any]) else { return nil }
        guard let appID = state["appid"] as? String,
              let name = state["name"] as? String,
              let installDir = state["installdir"] as? String else {
            return nil
        }

        let gameURL = steamAppsDir.appendingPathComponent("common").appendingPathComponent(installDir)
        let declaredSize = (state["SizeOnDisk"] as? String).flatMap(Int64.init) ?? 0
        let actualSize: Int64
        if fm.fileExists(atPath: gameURL.path) {
            actualSize = declaredSize > 0 ? declaredSize : MetadataHelper.fastDirectorySizeIncludingHidden(at: gameURL)
        } else {
            actualSize = 0
        }

        let lastPlayedTs = (state["LastPlayed"] as? String).flatMap(TimeInterval.init)
        let lastPlayedDate: Date? = (lastPlayedTs != nil && lastPlayedTs! > 0)
            ? Date(timeIntervalSince1970: lastPlayedTs!)
            : nil
        let daysSincePlayed: Int? = lastPlayedDate.map {
            max(0, Calendar.current.dateComponents([.day], from: $0, to: Date()).day ?? 0)
        }

        let lastOwner = state["LastOwner"] as? String
        let activeAccount = accounts.first(where: \.isMostRecent)
        let ownerAccount = accounts.first(where: { $0.steamID64 == lastOwner })
        let fromOther = (activeAccount != nil && lastOwner != nil && !lastOwner!.isEmpty && lastOwner != activeAccount!.steamID64)

        return SteamGameItem(
            appID: appID,
            name: name,
            installDirName: installDir,
            gameURL: gameURL,
            manifestURL: manifestURL,
            sizeBytes: actualSize,
            lastPlayedDate: lastPlayedDate,
            daysSincePlayed: daysSincePlayed,
            lastOwnerID: lastOwner,
            ownerAccountName: ownerAccount?.accountName,
            ownerPersonaName: ownerAccount?.personaName,
            isFromOtherAccount: fromOther
        )
    }

    public static func scanSteam(customRoot: URL? = nil) -> SteamAuditResult {
        let rootURL = customRoot ?? URL(fileURLWithPath: "\(home)/Library/Application Support/Steam")
        guard fm.fileExists(atPath: rootURL.path) else {
            return SteamAuditResult(steamRootURL: nil, accounts: [], games: [], internalCleanableFolders: [])
        }

        var accounts: [SteamAccountInfo] = []
        let loginUsersURL = rootURL.appendingPathComponent("config/loginusers.vdf")
        if let content = try? String(contentsOf: loginUsersURL, encoding: .utf8) {
            accounts = parseSteamAccounts(fromLoginUsersVDF: content)
        }

        // Collect main steamapps + any additional libraries from libraryfolders.vdf
        var libraryRoots: [URL] = [rootURL]
        let libFile = rootURL.appendingPathComponent("steamapps/libraryfolders.vdf")
        if let libText = try? String(contentsOf: libFile, encoding: .utf8) {
            let parsed = parseVDF(libText)
            if let folders = parsed["libraryfolders"] as? [String: Any] {
                for (_, val) in folders {
                    if let d = val as? [String: Any], let p = d["path"] as? String {
                        let u = URL(fileURLWithPath: p)
                        if !libraryRoots.contains(where: { $0.standardizedFileURL.path == u.standardizedFileURL.path }) {
                            libraryRoots.append(u)
                        }
                    }
                }
            }
        }

        var games: [SteamGameItem] = []
        var seenIDs = Set<String>()
        for lib in libraryRoots {
            let appsDir = lib.appendingPathComponent("steamapps")
            guard let files = try? fm.contentsOfDirectory(at: appsDir, includingPropertiesForKeys: nil) else { continue }
            for file in files where file.lastPathComponent.hasPrefix("appmanifest_") && file.pathExtension == "acf" {
                guard let text = try? String(contentsOf: file, encoding: .utf8),
                      let game = parseSteamGameManifest(text, manifestURL: file, steamAppsDir: appsDir, accounts: accounts),
                      !seenIDs.contains(game.appID) else { continue }
                seenIDs.insert(game.appID)
                games.append(game)
            }
        }
        games.sort { $0.sizeBytes > $1.sizeBytes }

        // Internal cleanable folders inside Steam
        var internalItems: [HiddenDataItem] = []
        let candidates: [(String, String, String, SafetyCategory)] = [
            ("appcache", "Кэш витрины и иконок Steam", "Steam автоматически пересоздаст при запуске.", .recommended),
            ("logs", "Логи Steam", "Журналы работы клиента — безопасно очистить.", .mustDelete),
            ("depotcache", "Кэш загруженных манифестов (depotcache)", "Временные файлы обновлений игр.", .mustDelete),
            ("steamapps/downloading", "Недокачанные обновления игр", "Остатки незавершённых загрузок.", .mustDelete),
            ("steamapps/temp", "Временная папка загрузок Steam", "Временный мусор.", .mustDelete),
            ("steamapps/shadercache", "Кэш шейдеров игр", "Пересоздаётся автоматически.", .recommended)
        ]
        for (rel, title, reason, cat) in candidates {
            let u = rootURL.appendingPathComponent(rel)
            guard fm.fileExists(atPath: u.path) else { continue }
            let sz = MetadataHelper.fastDirectorySizeIncludingHidden(at: u)
            guard sz >= 500_000 else { continue }
            let meta = MetadataHelper.readMetadata(url: u)
            internalItems.append(HiddenDataItem(
                title: title,
                subtitle: "~/Library/Application Support/Steam/\(rel)",
                url: u,
                sizeBytes: sz,
                ageDays: meta.ageDays,
                isDirectory: true,
                isHiddenDotfile: false,
                category: cat,
                verdictReason: reason,
                tags: [
                    SmartTag(text: "Внутренний кэш Steam", icon: "gamecontroller.fill", tone: cat == .mustDelete ? .danger : .warning)
                ]
            ))
        }
        internalItems.sort { $0.sizeBytes > $1.sizeBytes }

        return SteamAuditResult(
            steamRootURL: rootURL,
            accounts: accounts,
            games: games,
            internalCleanableFolders: internalItems
        )
    }

    // MARK: - Universal Directory Drill-Down (sorted largest-first, includes hidden dotfiles!)
    public static func scanDirectoryChildren(
        at dirURL: URL,
        includeHidden: Bool = true,
        maxChildren: Int = 80
    ) -> [FolderChildItem] {
        var opts: FileManager.DirectoryEnumerationOptions = []
        if !includeHidden {
            opts.insert(.skipsHiddenFiles)
        }
        guard let children = try? fm.contentsOfDirectory(
            at: dirURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isHiddenKey],
            options: opts
        ) else {
            return []
        }

        var raw: [(URL, String, Int64, Bool, Bool, Int?, Bool)] = []
        var totalSize: Int64 = 0

        for child in children {
            let name = child.lastPathComponent
            if name == ".DS_Store" || name == ".localized" { continue }
            if MetadataHelper.isSymbolicLink(at: child) { continue }
            let rv = try? child.resourceValues(forKeys: [.isDirectoryKey, .isHiddenKey])
            let isDir = rv?.isDirectory == true
            let isHidden = name.hasPrefix(".") || (rv?.isHidden == true)
            let size = MetadataHelper.fastDirectorySizeIncludingHidden(at: child)
            let meta = MetadataHelper.readMetadata(url: child)
            let hard = VerdictEngine.isHardCriticalPath(child.path)
            raw.append((child, name, size, isDir, isHidden, meta.ageDays, hard))
            totalSize += size
        }

        let sorted = raw.sorted { $0.2 > $1.2 }.prefix(maxChildren)
        let denom = max(1.0, Double(totalSize))
        return sorted.map { entry in
            FolderChildItem(
                url: entry.0,
                name: entry.1,
                sizeBytes: entry.2,
                isDirectory: entry.3,
                isHidden: entry.4,
                ageDays: entry.5,
                isHardProtected: entry.6,
                percentOfParent: (Double(entry.2) / denom) * 100.0
            )
        }
    }

    // MARK: - Hidden Heavyweights Across Home (~/.cache, ~/.npm, etc.) & Application Support
    public static func scanHiddenHeavyItems() -> [HiddenDataItem] {
        var items: [HiddenDataItem] = []
        var seen = Set<String>()
        let skippedDotEntries: Set<String> = [".trash", ".ssh", ".gnupg", ".ds_store", ".cfusertextencoding", ".cups", ".zsh_history", ".bash_history", ".gitconfig"]

        func addItem(url: URL, title: String, subtitle: String, minBytes: Int64, isDot: Bool, category: SafetyCategory, reason: String, extraTags: [SmartTag]) {
            let std = url.standardizedFileURL.path
            guard !seen.contains(std), !MetadataHelper.isSymbolicLink(at: url), !VerdictEngine.isHardCriticalPath(std) else { return }
            let sz = MetadataHelper.fastDirectorySizeIncludingHidden(at: url)
            guard sz >= minBytes else { return }
            seen.insert(std)
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            let meta = MetadataHelper.readMetadata(url: url)
            var tags = extraTags
            if let age = meta.ageDays {
                tags.append(SmartTag(text: RUFormat.ageTag(age), icon: "clock", tone: age >= 90 ? .warning : .info))
            }
            items.append(HiddenDataItem(
                title: title,
                subtitle: subtitle,
                url: url,
                sizeBytes: sz,
                ageDays: meta.ageDays,
                isDirectory: isDir,
                isHiddenDotfile: isDot,
                category: category,
                verdictReason: reason,
                tags: tags
            ))
        }

        // 1. Hidden dotfiles & dotfolders in Home (~)
        let homeURL = URL(fileURLWithPath: home)
        if let children = try? fm.contentsOfDirectory(at: homeURL, includingPropertiesForKeys: nil, options: []) {
            for u in children where u.lastPathComponent.hasPrefix(".") {
                let name = u.lastPathComponent
                let low = name.lowercased()
                if skippedDotEntries.contains(low) { continue }
                let isCacheLike = low == ".cache" || low == ".npm" || low == ".gradle" || low == ".cargo" || low == ".yarn"
                addItem(
                    url: u,
                    title: name,
                    subtitle: "Скрытая папка в домашней директории (~)",
                    minBytes: 10_000_000,
                    isDot: true,
                    category: isCacheLike ? .recommended : .review,
                    reason: isCacheLike
                        ? "Скрытый кэш разработчика / ML-моделей — раскройте, чтобы удалить ненужные подпапки."
                        : "Скрытая системная или пользовательская папка — проверьте содержимое перед удалением.",
                    extraTags: [SmartTag(text: "Скрытая папка", icon: "eye.slash.fill", tone: isCacheLike ? .warning : .info)]
                )
            }
        }

        // 2. Heavy folders in ~/Library/Application Support (>= 80 MB)
        let appSupportURL = URL(fileURLWithPath: "\(home)/Library/Application Support")
        if let children = try? fm.contentsOfDirectory(at: appSupportURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for u in children {
                let name = u.lastPathComponent
                let low = name.lowercased()
                if low == "com.apple." || low.hasPrefix("com.apple.") || low == "cloudkit" || low == "addressbook" { continue }
                addItem(
                    url: u,
                    title: name,
                    subtitle: "Скрытые данные · ~/Library/Application Support",
                    minBytes: 80_000_000,
                    isDot: false,
                    category: .review,
                    reason: "Крупная папка данных приложения — раскройте ▾, чтобы увидеть и удалить отдельные подпапки.",
                    extraTags: [SmartTag(text: "Данные приложений", icon: "externaldrive.fill", tone: .info)]
                )
            }
        }

        // 3. iOS Backups (~/Library/Application Support/MobileSync/Backup)
        let backupURL = URL(fileURLWithPath: "\(home)/Library/Application Support/MobileSync/Backup")
        if fm.fileExists(atPath: backupURL.path) {
            addItem(
                url: backupURL,
                title: "Резервные копии iPhone / iPad",
                subtitle: "~/Library/Application Support/MobileSync/Backup",
                minBytes: 10_000_000,
                isDot: false,
                category: .review,
                reason: "Локальные бэкапы iOS-устройств — часто занимают десятки гигабайт.",
                extraTags: [SmartTag(text: "iOS Backup", icon: "iphone", tone: .warning)]
            )
        }

        return items.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    // MARK: - Universal Internal Data Audit for ALL Apps
    private static let wrapperDirNames: Set<String> = [
        "data", "library", "application support", "default", "partitions",
        "ebwebview", "service worker", "indexeddb", "google", "microsoft",
        "msteams", "mozilla", "profiles", "chrome", "brave-browser", "arc",
        "microsoft edge", "yandex", "vivaldi", "opera", "containers",
        "documents", "steamapps"
    ]

    public static func parseIndexedDBDomain(folderName: String) -> String {
        var s = folderName
        var isExtension = false
        if s.hasPrefix("chrome-extension_") {
            s = String(s.dropFirst("chrome-extension_".count))
            isExtension = true
        } else if s.hasPrefix("https_") {
            s = String(s.dropFirst("https_".count))
        } else if s.hasPrefix("http_") {
            s = String(s.dropFirst("http_".count))
        }
        if let range = s.range(of: ".indexeddb", options: .caseInsensitive) {
            s = String(s[..<range.lowerBound])
        }
        if s.hasSuffix("_0") {
            s = String(s.dropLast(2))
        }
        if isExtension {
            let short = s.count > 12 ? String(s.prefix(12)) + "…" : s
            return "Расширение (\(short))"
        }
        return s.isEmpty ? folderName : s
    }

    public static func classifyInternalEntry(
        name: String,
        parentName: String,
        appName: String,
        sizeBytes: Int64
    ) -> (safety: AppInternalSafety, title: String, kindLabel: String, explanation: String)? {
        let low = name.lowercased()
        let parentLow = parentName.lowercased()

        // Children of IndexedDB (per-site offline blobs / databases)
        if parentLow == "indexeddb" {
            guard sizeBytes >= 20_000_000 else { return nil }
            let domain = parseIndexedDBDomain(folderName: name)
            return (
                .reviewHeavy,
                "Данные сайта \(domain)",
                "IndexedDB",
                "Локальная база и медиа-файлы сайта \(domain) внутри \(appName). Удаление сбросит только офлайн-данные этого сайта."
            )
        }

        // Known safe-to-delete caches, shaders, AI models, crash dumps, logs, temp
        switch low {
        case "optguideondevicemodel":
            return (.safeToDelete, "Локальная ИИ-модель Chrome (Gemini Nano)", "ИИ-модель", "Офлайн-модель браузера — Chrome скачает её снова только если понадобится.")
        case "optguideondeviceclassifiermodel":
            return (.safeToDelete, "Классификатор ИИ-моделей (OptGuide)", "ИИ-модель", "Вспомогательная модель браузера — безопасно удалить.")
        case "optimization_guide_model_store":
            return (.safeToDelete, "Хранилище моделей оптимизации", "ИИ-модель", "Скачанные модели оптимизации Chrome — пересоздаются автоматически.")
        case "screen_ai":
            return (.safeToDelete, "Модуль Screen AI (OCR)", "ИИ-компонент", "Локальная модель распознавания текста на экране — перекачивается при необходимости.")
        case "wasmttsengine":
            return (.safeToDelete, "Озвучка текста (WasmTtsEngine)", "Компонент", "Голосовые модели браузера — скачаются заново при использовании.")
        case "ondeviceheadsuggestmodel":
            return (.safeToDelete, "Модель подсказок поиска", "ИИ-модель", "Временная модель автодополнения адресной строки.")
        case "cachestorage":
            return (.safeToDelete, "Кэш Service Worker (CacheStorage)", "Web-кэш", "Кэшированные ресурсы сайтов и веб-приложений — пересоздаются автоматически.")
        case "scriptcache":
            return (.safeToDelete, "Кэш скриптов Service Worker", "Web-кэш", "Скомпилированные JS-скрипты веб-приложений — безопасно очистить.")
        case "cache", "cache_data":
            return (.safeToDelete, "Кэш приложения (\(name))", "Кэш", "Временные файлы для ускорения загрузки — пересоздаются при запуске.")
        case "caches":
            if parentLow == "library" {
                return (.safeToDelete, "Кэш контейнера (Library/Caches)", "Кэш контейнера", "Временный кэш приложения внутри песочницы — полностью безопасен к удалению.")
            }
            return (.safeToDelete, "Временный кэш (\(name))", "Кэш", "Временные файлы — пересоздаются автоматически.")
        case "code cache":
            return (.safeToDelete, "Кэш байткода (Code Cache)", "Кэш", "Кэш скомпилированного кода Electron/Chromium — пересоздаётся автоматически.")
        case "gpucache", "grshadercache", "graphitedawncache", "dawngraphitecache", "dawnwebgpucache", "gpupersistentcache", "shadercache", "media cache", "videodecodestats", "persistentcache":
            return (.safeToDelete, "GPU / шейдерный кэш (\(name))", "Шейдеры / GPU", "Временный графический кэш — пересоздаётся при следующем запуске.")
        case "cacheddata", "cachedprofilesdata", "cachedconfigurations":
            return (.safeToDelete, "Кэшированные данные интерфейса (\(name))", "Кэш", "Временные компиляции и снимки профиля — пересоздаются автоматически.")
        case "cachedextensionvsixs":
            return (.safeToDelete, "Архивы установленных расширений (VSIX)", "Архивы расширений", "Уже распакованные установочные пакеты расширений VS Code — сами расширения останутся.")
        case "component_crx_cache", "extensions_crx_cache", "webstore downloads":
            return (.safeToDelete, "Кэш пакетов обновлений (\(name))", "Архивы обновлений", "Скачанные установочные архивы компонентов и расширений.")
        case "crashpad", "crash reports", "crash-reports", "diagnosticreports":
            return (.safeToDelete, "Отчёты о сбоях (\(name))", "Отчёты о сбоях", "Старые дампы и журналы падений — безопасно удалить.")
        case "logs":
            return (.safeToDelete, "Журналы работы (Logs)", "Логи", "Текстовые логи — не влияют на работу приложения.")
        case "temp", "tmp", "temporaryitems":
            return (.safeToDelete, "Временные файлы (\(name))", "Временные файлы", "Рабочие временные файлы — безопасно очистить.")
        case "fontcache":
            return (.safeToDelete, "Кэш шрифтов (FontCache)", "Кэш шрифтов", "Временный кэш отображения шрифтов Office — пересоздаётся автоматически.")
        case "depotcache", "downloading", "appcache":
            return (.safeToDelete, "Кэш и недокачанные файлы (\(name))", "Кэш Steam", "Временные файлы обновлений и витрины — пересоздаются автоматически.")
        case "updates", "shipit":
            return (.safeToDelete, "Старые файлы обновлений (\(name))", "Обновления", "Загруженные установщики автообновления приложения.")
        default:
            break
        }

        // Review-heavy optional data
        let isMinecraft = appName.lowercased().contains("minecraft") || appName.lowercased().contains("tlauncher")
        switch low {
        case "webstorage", "file system":
            guard sizeBytes >= 50_000_000 else { return nil }
            return (.reviewHeavy, "Хранилище веб-данных (\(name))", "WebStorage", "Крупные офлайн-файлы сайтов/веб-клиента. Удаление может сбросить офлайн-кэш.")
        case "assets":
            guard isMinecraft && sizeBytes >= 25_000_000 else { return nil }
            return (.reviewHeavy, "Ресурсы и звуки (assets)", "Игровые файлы", "Ассеты игры (Minecraft) — скачаются снова при запуске выбранной версии.")
        case "libraries":
            guard isMinecraft && sizeBytes >= 25_000_000 else { return nil }
            return (.reviewHeavy, "Библиотеки версий (libraries)", "Игровые файлы", "Java-библиотеки игры — при необходимости докачаются лаунчером.")
        case "runtime":
            guard isMinecraft && sizeBytes >= 25_000_000 else { return nil }
            return (.reviewHeavy, "Встроенная среда запуска (runtime)", "Игровые файлы", "Встроенная Java для старых/новых версий Minecraft.")
        case "versions":
            guard isMinecraft && sizeBytes >= 25_000_000 else { return nil }
            return (.reviewHeavy, "Установленные версии (versions)", "Игровые файлы", "Файлы разных версий Minecraft — старые можно убрать.")
        case "starter", "repo":
            guard isMinecraft && sizeBytes >= 25_000_000 else { return nil }
            return (.reviewHeavy, "Файлы лаунчера (\(name))", "Лаунчер", "Скачанные пакеты и обновления лаунчера TLauncher.")
        case "mods", "resourcepacks", "shaderpacks":
            guard isMinecraft && sizeBytes >= 25_000_000 else { return nil }
            return (.reviewHeavy, "Моды / пакеты ресурсов (\(name))", "Модификации", "Пользовательские моды или текстуры — удаляйте только ненужные.")
        case "engines", "wrapper", "bottles":
            guard sizeBytes >= 50_000_000 else { return nil }
            return (.reviewHeavy, "Среда Windows / Wine (\(name))", "Контейнер Wine", "Движки или оболочки Wineskin/CrossOver — могут быть нужны запущенным Windows-программам.")
        case "ttlibrary":
            guard sizeBytes >= 50_000_000 else { return nil }
            return (.reviewHeavy, "Загруженные выпуски подкастов", "Медиа-файлы", "Локально сохранённые эпизоды Apple Podcasts.")
        default:
            break
        }

        // Essential app data (PROTECTED — never delete!)
        if low == "saves" {
            guard sizeBytes >= 1_000_000 else { return nil }
            return (.essentialKeep, "Сохранения миров (saves)", "Сохранения", "Ваши игровые миры и сохранения — НЕ удалять!")
        }
        if low.hasPrefix("worlds") || low == "servers.dat" {
            guard sizeBytes >= 1_000_000 else { return nil }
            return (.essentialKeep, "Данные серверов / миров (\(name))", "Сохранения", "Ваши настройки серверов и список миров — защищено.")
        }

        switch low {
        case "user":
            guard sizeBytes >= 5_000_000 else { return nil }
            return (.essentialKeep, "Настройки и профиль (User)", "Настройки", "Ваши настройки, сниппеты и расширенные параметры редактора — НЕ удалять.")
        case "extensions":
            guard sizeBytes >= 5_000_000 else { return nil }
            return (.essentialKeep, "Установленные расширения", "Расширения", "Ваши активные расширения и плагины — НЕ удалять.")
        case "local storage", "session storage":
            guard sizeBytes >= 5_000_000 else { return nil }
            return (.essentialKeep, "Сессии и авторизации (\(name))", "Сессии", "Данные активных входов и локальное состояние сайтов — защищено.")
        case "bookmarks", "login data", "cookies", "history", "preferences", "keychains", "databases":
            guard sizeBytes >= 5_000_000 else { return nil }
            return (.essentialKeep, "Важные данные (\(name))", "Ключевые данные", "Закладки, история, входы или базы данных приложения — НЕ удалять.")
        case "outlook":
            guard sizeBytes >= 5_000_000 else { return nil }
            return (.essentialKeep, "Почта и профили Outlook", "Почта", "Локальные письма и профили Microsoft Outlook — НЕ удалять.")
        case "solutionpackages":
            guard sizeBytes >= 5_000_000 else { return nil }
            return (.essentialKeep, "Компоненты Office (SolutionPackages)", "Компоненты", "Служебные пакеты интерфейса Microsoft Office — НЕ удалять.")
        case "microsoftregistrationdb":
            guard sizeBytes >= 5_000_000 else { return nil }
            return (.essentialKeep, "Реестр настроек Office", "База настроек", "Внутренняя база регистрации компонентов Office — НЕ удалять.")
        case "user content.localized":
            guard sizeBytes >= 5_000_000 else { return nil }
            return (.essentialKeep, "Пользовательские шаблоны Office", "Шаблоны", "Ваши шаблоны и пользовательские файлы Office — защищено.")
        default:
            return nil
        }
    }

    private static func isWrapperDirectory(name: String, parentName: String) -> Bool {
        let low = name.lowercased()
        let parentLow = parentName.lowercased()
        if wrapperDirNames.contains(low) { return true }
        if parentLow == "partitions" || parentLow == "profiles" { return true }
        if low.hasPrefix("profile ") || low.hasPrefix("wv2profile_") || low == "guest profile" { return true }
        return false
    }

    private static func relativeDisplayPath(of url: URL, from rootURL: URL) -> String {
        let rootPath = rootURL.standardizedFileURL.path
        let fullPath = url.standardizedFileURL.path
        if fullPath.hasPrefix(rootPath + "/") {
            return String(fullPath.dropFirst(rootPath.count + 1))
        }
        return url.lastPathComponent
    }

    public static func auditAppDirectory(
        rootURL: URL,
        appName: String,
        appBundlePath: String?,
        maxDepth: Int = 6
    ) -> [AppInternalDataItem] {
        guard fm.fileExists(atPath: rootURL.path) else { return [] }
        var findings: [AppInternalDataItem] = []
        let skipNames: Set<String> = [".ds_store", ".localized", ".git", "node_modules"]

        func walk(dir: URL, depth: Int) {
            guard depth <= maxDepth else { return }
            let parentName = dir.lastPathComponent
            let parentLow = parentName.lowercased()
            guard let children = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: []
            ) else { return }

            for child in children {
                let name = child.lastPathComponent
                let low = name.lowercased()
                if skipNames.contains(low) { continue }
                if low.hasSuffix(".app") || low.hasSuffix(".appbundle") || low.hasSuffix(".framework") { continue }
                // Skip Steam game install folder — handled by account-aware SteamAuditResult.
                if appName.lowercased() == "steam" && parentLow == "steamapps" && low == "common" { continue }
                if MetadataHelper.isSymbolicLink(at: child) { continue }
                let std = child.standardizedFileURL.path
                if VerdictEngine.isHardCriticalPath(std) { continue }

                let isDir = (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                let size = MetadataHelper.fastDirectorySizeIncludingHidden(at: child)
                let minThreshold: Int64 = (low == "saves" || low.hasPrefix("worlds") || low == "servers.dat") ? 1_000_000 : 5_000_000
                guard size >= minThreshold else { continue }

                // Check wrapper directories first so we drill down cleanly instead of flagging them as leaves.
                if isDir && isWrapperDirectory(name: name, parentName: parentName) {
                    walk(dir: child, depth: depth + 1)
                    continue
                }

                if let info = classifyInternalEntry(name: name, parentName: parentName, appName: appName, sizeBytes: size) {
                    let meta = MetadataHelper.readMetadata(url: child)
                    findings.append(AppInternalDataItem(
                        appName: appName,
                        appBundlePath: appBundlePath,
                        title: info.title,
                        relativePath: relativeDisplayPath(of: child, from: rootURL),
                        url: child,
                        sizeBytes: size,
                        ageDays: meta.ageDays,
                        safety: info.safety,
                        explanation: info.explanation,
                        kindLabel: info.kindLabel
                    ))
                    // Stop descending once emitted as a leaf finding to avoid double counting.
                    continue
                }

                // For unclassified directories, descend if there's still room; or flag as heavy review item at depth 1-2.
                if isDir && depth < maxDepth {
                    let countBefore = findings.count
                    walk(dir: child, depth: depth + 1)
                    if findings.count == countBefore && depth <= 2 && size >= 100_000_000 {
                        let meta = MetadataHelper.readMetadata(url: child)
                        findings.append(AppInternalDataItem(
                            appName: appName,
                            appBundlePath: appBundlePath,
                            title: name,
                            relativePath: relativeDisplayPath(of: child, from: rootURL),
                            url: child,
                            sizeBytes: size,
                            ageDays: meta.ageDays,
                            safety: .reviewHeavy,
                            explanation: "Крупная внутренняя папка приложения — проверьте содержимое перед удалением.",
                            kindLabel: "Внутренняя папка"
                        ))
                    }
                } else if isDir && depth <= 2 && size >= 100_000_000 {
                    let meta = MetadataHelper.readMetadata(url: child)
                    findings.append(AppInternalDataItem(
                        appName: appName,
                        appBundlePath: appBundlePath,
                        title: name,
                        relativePath: relativeDisplayPath(of: child, from: rootURL),
                        url: child,
                        sizeBytes: size,
                        ageDays: meta.ageDays,
                        safety: .reviewHeavy,
                        explanation: "Крупная внутренняя папка приложения — проверьте содержимое перед удалением.",
                        kindLabel: "Внутренняя папка"
                    ))
                }
            }
        }

        walk(dir: rootURL, depth: 0)
        return findings
    }

    private static func resolveAppIdentity(
        rawName: String,
        vendor: String? = nil,
        installedApps: [InstalledAppItem]
    ) -> (appName: String, bundlePath: String?) {
        let low = rawName.lowercased()
        let fullKey = vendor.map { "\($0.lowercased())/\(low)" } ?? low

        let explicitMap: [String: (name: String, bundleMatch: String)] = [
            "google/chrome": ("Google Chrome", "chrome"),
            "chrome": ("Google Chrome", "chrome"),
            "com.microsoft.teams2": ("Microsoft Teams", "teams"),
            "ubf8t346g9.com.microsoft.teams": ("Microsoft Teams", "teams"),
            "ubf8t346g9.office": ("Microsoft Office", "microsoft word"),
            "com.microsoft.word": ("Microsoft Office", "microsoft word"),
            "com.microsoft.excel": ("Microsoft Office", "microsoft excel"),
            "com.microsoft.powerpoint": ("Microsoft Office", "microsoft powerpoint"),
            "com.microsoft.outlook": ("Microsoft Office", "microsoft outlook"),
            "com.microsoft.onedrive-mac": ("Microsoft OneDrive", "onedrive"),
            "ubf8t346g9.onedrivesyncclientsuite": ("Microsoft OneDrive", "onedrive"),
            "code": ("Visual Studio Code", "visual studio code"),
            "minecraft": ("Minecraft / TLauncher", "tlauncher"),
            "tlauncher": ("Minecraft / TLauncher", "tlauncher"),
            "antigravity": ("Antigravity", "antigravity"),
            "antigravity ide": ("Antigravity", "antigravity"),
            "yandexmusic": ("Yandex Music", "yandex"),
            "steam": ("Steam", "steam"),
            "wineskin": ("Wineskin", "wineskin"),
            "com.apple.podcasts": ("Подкасты Apple", "podcasts"),
            "243lu875e5.groups.com.apple.podcasts": ("Подкасты Apple", "podcasts"),
            "com.apple.ibooksx": ("Книги Apple", "books")
        ]

        if let mapped = explicitMap[fullKey] ?? explicitMap[low] {
            let bundle = installedApps.first {
                $0.name.lowercased().contains(mapped.bundleMatch) || $0.bundleID.lowercased().contains(mapped.bundleMatch)
            }?.url.path
            return (mapped.name, bundle)
        }

        // Exact or fuzzy match against installed apps by bundleID or normalized name.
        if let match = installedApps.first(where: {
            let bID = $0.bundleID.lowercased()
            let n = $0.name.lowercased()
            return (!bID.isEmpty && (low == bID || low.hasSuffix("." + bID)))
                || n == low
                || (low.count >= 4 && n.replacingOccurrences(of: " ", with: "") == low.replacingOccurrences(of: " ", with: ""))
        }) {
            return (match.name, match.url.path)
        }

        return (rawName, nil)
    }

    public static func scanAllAppsInternalData(installedApps: [InstalledAppItem] = []) -> [AppInternalAuditGroup] {
        var groupsByKey: [String: (name: String, bundlePath: String?, roots: [String], items: [AppInternalDataItem])] = [:]
        var seenItemPaths = Set<String>()

        func merge(appName: String, bundlePath: String?, rootPath: String, items: [AppInternalDataItem]) {
            guard !items.isEmpty else { return }
            let key = appName.lowercased()
            var entry = groupsByKey[key] ?? (name: appName, bundlePath: bundlePath, roots: [], items: [])
            if entry.bundlePath == nil, let bp = bundlePath { entry.bundlePath = bp }
            if !entry.roots.contains(rootPath) { entry.roots.append(rootPath) }
            for item in items {
                let p = item.url.standardizedFileURL.path
                if seenItemPaths.insert(p).inserted {
                    entry.items.append(item)
                }
            }
            groupsByKey[key] = entry
        }

        // 1. ~/Library/Application Support
        let appSupportRoot = URL(fileURLWithPath: "\(home)/Library/Application Support")
        let skippedAppSupport: Set<String> = [
            "cloudkit", "addressbook", "knowledge", "syncservices", "dock",
            "mobilesync", "appcleanerpro", "icloud", "icdd", "animoji"
        ]
        let vendorWrappers: Set<String> = ["google", "microsoft", "adobe"]

        if let children = try? fm.contentsOfDirectory(at: appSupportRoot, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            for child in children {
                let name = child.lastPathComponent
                let low = name.lowercased()
                if low.hasPrefix("com.apple.") || skippedAppSupport.contains(low) || low.hasPrefix("callhistory") { continue }
                if MetadataHelper.isSymbolicLink(at: child) { continue }
                guard (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }

                if vendorWrappers.contains(low) {
                    if let subKids = try? fm.contentsOfDirectory(at: child, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
                        for sub in subKids {
                            guard (try? sub.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
                            let sz = MetadataHelper.fastDirectorySizeIncludingHidden(at: sub)
                            guard sz >= 15_000_000 else { continue }
                            let identity = resolveAppIdentity(rawName: sub.lastPathComponent, vendor: name, installedApps: installedApps)
                            let items = auditAppDirectory(rootURL: sub, appName: identity.appName, appBundlePath: identity.bundlePath)
                            merge(appName: identity.appName, bundlePath: identity.bundlePath, rootPath: sub.path, items: items)
                        }
                    }
                    continue
                }

                let sz = MetadataHelper.fastDirectorySizeIncludingHidden(at: child)
                guard sz >= 15_000_000 else { continue }
                let identity = resolveAppIdentity(rawName: name, installedApps: installedApps)
                let items = auditAppDirectory(rootURL: child, appName: identity.appName, appBundlePath: identity.bundlePath)
                merge(appName: identity.appName, bundlePath: identity.bundlePath, rootPath: child.path, items: items)
            }
        }

        // 2. ~/Library/Containers
        let containersRoot = URL(fileURLWithPath: "\(home)/Library/Containers")
        let allowedAppleContainers: Set<String> = ["com.apple.podcasts", "com.apple.ibooksx"]
        if let containers = try? fm.contentsOfDirectory(at: containersRoot, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for container in containers {
                let name = container.lastPathComponent
                let low = name.lowercased()
                if low.hasPrefix("com.apple.") && !allowedAppleContainers.contains(low) { continue }
                let sz = MetadataHelper.fastDirectorySizeIncludingHidden(at: container)
                guard sz >= 20_000_000 else { continue }

                let identity = resolveAppIdentity(rawName: name, installedApps: installedApps)
                var items: [AppInternalDataItem] = []

                // Directly report sandbox Data/Library/Caches if >= 5 MB (avoids noisy sub-entries).
                let sandboxCaches = container.appendingPathComponent("Data/Library/Caches")
                if fm.fileExists(atPath: sandboxCaches.path) {
                    let cSize = MetadataHelper.fastDirectorySizeIncludingHidden(at: sandboxCaches)
                    if cSize >= 5_000_000 {
                        let meta = MetadataHelper.readMetadata(url: sandboxCaches)
                        items.append(AppInternalDataItem(
                            appName: identity.appName,
                            appBundlePath: identity.bundlePath,
                            title: "Кэш контейнера (Library/Caches)",
                            relativePath: "Data/Library/Caches",
                            url: sandboxCaches,
                            sizeBytes: cSize,
                            ageDays: meta.ageDays,
                            safety: .safeToDelete,
                            explanation: "Временный кэш приложения внутри песочницы macOS — безопасно очистить.",
                            kindLabel: "Кэш контейнера"
                        ))
                    }
                }

                let sandboxAppSupport = container.appendingPathComponent("Data/Library/Application Support")
                if fm.fileExists(atPath: sandboxAppSupport.path) {
                    items.append(contentsOf: auditAppDirectory(
                        rootURL: sandboxAppSupport,
                        appName: identity.appName,
                        appBundlePath: identity.bundlePath
                    ))
                }

                let sandboxDocs = container.appendingPathComponent("Data/Documents")
                if fm.fileExists(atPath: sandboxDocs.path) && allowedAppleContainers.contains(low) {
                    items.append(contentsOf: auditAppDirectory(
                        rootURL: sandboxDocs,
                        appName: identity.appName,
                        appBundlePath: identity.bundlePath
                    ))
                }

                merge(appName: identity.appName, bundlePath: identity.bundlePath, rootPath: container.path, items: items)
            }
        }

        // 3. ~/Library/Group Containers
        let groupRoot = URL(fileURLWithPath: "\(home)/Library/Group Containers")
        let allowedAppleGroups: Set<String> = ["243lu875e5.groups.com.apple.podcasts"]
        if let groups = try? fm.contentsOfDirectory(at: groupRoot, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for grp in groups {
                let name = grp.lastPathComponent
                let low = name.lowercased()
                if (low.hasPrefix("group.com.apple.") || low.hasPrefix("com.apple.")) && !allowedAppleGroups.contains(low) { continue }
                let sz = MetadataHelper.fastDirectorySizeIncludingHidden(at: grp)
                guard sz >= 20_000_000 else { continue }

                let identity = resolveAppIdentity(rawName: name, installedApps: installedApps)
                let items = auditAppDirectory(rootURL: grp, appName: identity.appName, appBundlePath: identity.bundlePath)
                merge(appName: identity.appName, bundlePath: identity.bundlePath, rootPath: grp.path, items: items)
            }
        }

        // Sort items inside each group and sort groups by reclaimable/review bytes descending.
        return groupsByKey.values.compactMap { entry in
            guard !entry.items.isEmpty else { return nil }
            let sortedItems = entry.items.sorted { lhs, rhs in
                if lhs.safety.sortRank != rhs.safety.sortRank {
                    return lhs.safety.sortRank < rhs.safety.sortRank
                }
                return lhs.sizeBytes > rhs.sizeBytes
            }
            return AppInternalAuditGroup(
                appName: entry.name,
                appBundlePath: entry.bundlePath,
                rootPaths: entry.roots,
                items: sortedItems
            )
        }
        .sorted { lhs, rhs in
            let lScore = lhs.safeToDeleteBytes + lhs.reviewBytes
            let rScore = rhs.safeToDeleteBytes + rhs.reviewBytes
            if lScore != rScore { return lScore > rScore }
            return lhs.totalAuditedBytes > rhs.totalAuditedBytes
        }
    }
}
