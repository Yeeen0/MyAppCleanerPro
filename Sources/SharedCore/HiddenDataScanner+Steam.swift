import Foundation

extension HiddenDataScanner {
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
        var knownDirs = Set<String>()
        for lib in libraryRoots {
            let appsDir = lib.appendingPathComponent("steamapps")
            guard let files = try? fm.contentsOfDirectory(at: appsDir, includingPropertiesForKeys: nil) else { continue }
            for file in files where file.lastPathComponent.hasPrefix("appmanifest_") && file.pathExtension == "acf" {
                guard let text = try? String(contentsOf: file, encoding: .utf8),
                      let game = parseSteamGameManifest(text, manifestURL: file, steamAppsDir: appsDir, accounts: accounts),
                      !seenIDs.contains(game.appID) else { continue }
                seenIDs.insert(game.appID)
                knownDirs.insert(game.installDirName.lowercased())
                games.append(game)
            }

            // Detect leftover/unregistered game folders inside steamapps/common without an .acf manifest.
            let commonDir = appsDir.appendingPathComponent("common")
            if let folders = try? fm.contentsOfDirectory(
                at: commonDir,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ) {
                for folder in folders {
                    guard !MetadataHelper.isSymbolicLink(at: folder),
                          (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
                    let folderName = folder.lastPathComponent
                    guard !knownDirs.contains(folderName.lowercased()) else { continue }
                    let sz = MetadataHelper.fastDirectorySizeIncludingHidden(at: folder)
                    guard sz >= 50_000_000 else { continue }
                    let meta = MetadataHelper.readMetadata(url: folder)
                    let orphanID = "orphan-\(folderName)"
                    guard seenIDs.insert(orphanID).inserted else { continue }
                    games.append(SteamGameItem(
                        appID: orphanID,
                        name: folderName,
                        installDirName: folderName,
                        gameURL: folder,
                        manifestURL: folder,
                        sizeBytes: sz,
                        lastPlayedDate: nil,
                        daysSincePlayed: meta.ageDays,
                        lastOwnerID: nil,
                        ownerAccountName: nil,
                        ownerPersonaName: nil,
                        isFromOtherAccount: false
                    ))
                }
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
}
