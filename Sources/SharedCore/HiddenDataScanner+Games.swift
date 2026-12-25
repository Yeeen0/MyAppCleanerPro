import Foundation

extension HiddenDataScanner {
    static let standardHomeFolders: Set<String> = [
        "applications", "desktop", "documents", "downloads", "library", "movies", "music", "pictures",
        "public", "sites", "templates", "games", "developer", "projects", "dev", "var", "go", "opt"
    ]

    private static let gameArchiveExtensions: Set<String> = ["big", "pak", "wad", "vpk", "bsa", "ba2"]
    private static let gameRuntimeMarkers: Set<String> = [
        "libsteam_api.dylib", "unityplayer.dylib", "moltenvk_icd.json", "libmoltenvk.dylib", "libsage_patch.dylib"
    ]
    private static let gameBundleKeywords: [String] = [
        ".game", "generals", "tlauncher", "minecraft", "epicgames", "heroic", "whisky", "crossover", "wineskin"
    ]
    private static let knownDocumentsGameFolders: Set<String> = [
        "generals zero hour", "command and conquer generals zero hour data", "command and conquer generals data",
        "electronic arts", "paradox interactive", "rockstar games", "my games", "saved games",
        "larian studios", "cd projekt red", "ubisoft", "blizzard", "square enix"
    ]

    /// Finds games stored outside Steam manifests: `~/Games`, `~/Documents/Games`, non-standard home
    /// folders matched to installed apps or game archives, popular launchers/bottles, and standalone game `.app`s.
    public static func scanLocalGames(
        installedApps: [InstalledAppItem] = [],
        homeDirectory: String? = nil,
        isCancelled: (() -> Bool)? = nil
    ) -> [LocalGameItem] {
        let homePath = homeDirectory ?? home
        let isRealHome = (homeDirectory == nil)
        var results: [LocalGameItem] = []
        var seenPaths = Set<String>()

        func add(url: URL, name: String? = nil, source: String, minBytes: Int64, knownSize: Int64? = nil, isAppBundle: Bool = false, relatedAppName: String? = nil) {
            let std = url.standardizedFileURL.path
            guard !seenPaths.contains(std), !MetadataHelper.isSymbolicLink(at: url), !VerdictEngine.isHardCriticalPath(std) else { return }
            let sz = knownSize ?? MetadataHelper.fastDirectorySizeIncludingHidden(at: url)
            guard sz >= minBytes else { return }
            seenPaths.insert(std)
            let meta = MetadataHelper.readMetadata(url: url)
            results.append(LocalGameItem(
                name: name ?? url.lastPathComponent,
                source: source,
                url: url,
                sizeBytes: sz,
                ageDays: meta.ageDays,
                isAppBundle: isAppBundle,
                relatedAppName: relatedAppName
            ))
        }

        func scanChildren(of dir: URL, source: String, minBytes: Int64) {
            guard let children = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ) else { return }
            for child in children {
                if isCancelled?() == true { return }
                add(url: child, source: source, minBytes: minBytes)
            }
        }

        // 1. Dedicated game folders (~/Games, ~/Documents/Games)
        scanChildren(of: URL(fileURLWithPath: "\(homePath)/Games"), source: "Папка ~/Games", minBytes: 20_000_000)
        scanChildren(of: URL(fileURLWithPath: "\(homePath)/Documents/Games"), source: "~/Documents/Games", minBytes: 50_000_000)
        if isCancelled?() == true { return [] }

        // 1b. Game folders stored directly under ~/Documents/<GameName> (strictly review; never flags non-games)
        let userApps = installedApps.filter { !$0.isSystemApp }
        let docsURL = URL(fileURLWithPath: "\(homePath)/Documents")
        if let docEntries = try? fm.contentsOfDirectory(
            at: docsURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) {
            for entry in docEntries {
                if isCancelled?() == true { return [] }
                let name = entry.lastPathComponent
                let low = name.lowercased()
                guard low != "games",
                      !MetadataHelper.isSymbolicLink(at: entry),
                      (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                      !VerdictEngine.isHardCriticalPath(entry.standardizedFileURL.path) else { continue }

                let matchedGameApp = userApps.first { app in
                    guard isLikelyGameApp(app) else { return false }
                    let appName = app.name.lowercased()
                    let bundleBase = app.url.deletingPathExtension().lastPathComponent.lowercased()
                    return appName == low || bundleBase == low
                        || (low.count >= 6 && (appName.contains(low) || low.contains(appName)))
                }
                if let matchedGameApp {
                    add(url: entry, source: "Данные игры (~/Documents)", minBytes: 20_000_000, relatedAppName: matchedGameApp.name)
                } else if Self.knownDocumentsGameFolders.contains(low) || containsGameArchive(in: entry) {
                    add(url: entry, source: "Данные игры (~/Documents)", minBytes: 20_000_000)
                }
            }
        }
        if isCancelled?() == true { return [] }

        // 2. Non-standard top-level directories in Home (~/<AppName>) matched to installed apps or game archives
        let homeURL = URL(fileURLWithPath: homePath)
        if let topLevel = try? fm.contentsOfDirectory(
            at: homeURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) {
            for entry in topLevel {
                if isCancelled?() == true { return [] }
                let name = entry.lastPathComponent
                let low = name.lowercased()
                guard !standardHomeFolders.contains(low),
                      !MetadataHelper.isSymbolicLink(at: entry),
                      (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                      !VerdictEngine.isHardCriticalPath(entry.standardizedFileURL.path) else { continue }

                let matchedGameApp = userApps.first { app in
                    guard isLikelyGameApp(app) else { return false }
                    let appName = app.name.lowercased()
                    let bundleBase = app.url.deletingPathExtension().lastPathComponent.lowercased()
                    return appName == low || bundleBase == low
                }
                if let matchedGameApp {
                    add(url: entry, source: "Данные игры (~)", minBytes: 50_000_000, relatedAppName: matchedGameApp.name)
                } else {
                    let sz = MetadataHelper.fastDirectorySizeIncludingHidden(at: entry)
                    if sz >= 100_000_000 && containsGameArchive(in: entry) {
                        add(url: entry, source: "Данные игры (~)", minBytes: 100_000_000, knownSize: sz)
                    }
                }
            }
        }
        if isCancelled?() == true { return [] }

        // 3. Known launcher / Windows-compatibility bottle directories
        let bottleRoots: [(path: String, source: String)] = [
            ("\(homePath)/Library/Application Support/CrossOver/Bottles", "CrossOver"),
            ("\(homePath)/Library/Containers/com.isaacmarovitz.Whisky/Bottles", "Whisky"),
            ("\(homePath)/Library/Application Support/Whisky/Bottles", "Whisky"),
            ("\(homePath)/Library/Application Support/PrismLauncher/instances", "PrismLauncher")
        ]
        for root in bottleRoots {
            scanChildren(of: URL(fileURLWithPath: root.path), source: root.source, minBytes: 50_000_000)
        }
        add(url: URL(fileURLWithPath: "\(homePath)/Library/Application Support/Wineskin"), source: "Wineskin", minBytes: 50_000_000)
        add(url: URL(fileURLWithPath: "\(homePath)/Library/Application Support/minecraft"), name: "Minecraft", source: "Minecraft / TLauncher", minBytes: 50_000_000)
        if isRealHome {
            scanChildren(of: URL(fileURLWithPath: "/Users/Shared/Epic Games"), source: "Epic Games", minBytes: 50_000_000)
            add(url: URL(fileURLWithPath: "/Users/Shared/Battle.net"), source: "Battle.net", minBytes: 50_000_000)
            add(url: URL(fileURLWithPath: "/Users/Shared/Blizzard"), source: "Battle.net", minBytes: 50_000_000)
        }
        if isCancelled?() == true { return [] }

        // 4. Standalone game .app bundles
        for app in userApps {
            if isCancelled?() == true { return [] }
            guard !app.isHardProtected,
                  app.bundleID.lowercased() != "com.valvesoftware.steam",
                  isLikelyGameApp(app) else { continue }
            add(
                url: app.url,
                name: app.name,
                source: "Приложение (игра)",
                minBytes: 1,
                knownSize: app.appBundleBytes,
                isAppBundle: true,
                relatedAppName: app.name
            )
        }

        return results.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    private static func containsGameArchive(in dir: URL) -> Bool {
        func check(_ url: URL, depth: Int) -> Bool {
            guard let items = try? fm.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ) else { return false }
            for item in items {
                if MetadataHelper.isSymbolicLink(at: item) { continue }
                if gameArchiveExtensions.contains(item.pathExtension.lowercased()) {
                    return true
                }
                if depth < 1, (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    if check(item, depth: depth + 1) { return true }
                }
            }
            return false
        }
        return check(dir, depth: 0)
    }

    private static func isLikelyGameApp(_ app: InstalledAppItem) -> Bool {
        let infoURL = app.url.appendingPathComponent("Contents/Info.plist")
        if let data = try? Data(contentsOf: infoURL),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
           let category = plist["LSApplicationCategoryType"] as? String,
           category.lowercased().contains("game") {
            return true
        }

        let lowBundle = app.bundleID.lowercased()
        if gameBundleKeywords.contains(where: { lowBundle.contains($0) }) {
            return true
        }

        for rel in ["Contents/MacOS", "Contents/Resources", "Contents/Frameworks"] {
            let subURL = app.url.appendingPathComponent(rel)
            guard let names = try? fm.contentsOfDirectory(atPath: subURL.path) else { continue }
            for name in names {
                let low = name.lowercased()
                if gameRuntimeMarkers.contains(low) || low.hasPrefix("libsdl3") || low.hasPrefix("libsdl2") {
                    return true
                }
            }
        }
        return false
    }
}
