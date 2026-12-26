import Foundation
import AppKit

public final class AppScanner: @unchecked Sendable {
    private struct SearchLocation {
        let path: String
        let kind: RelatedFileKind
        let recurseVendor: Bool
    }

    private let home: String
    private let appSearchRoots: [String]
    private let includeSystemLocations: Bool
    private let relatedLocations: [SearchLocation]
    private let fm = FileManager.default

    /// Folder listings taken once per scan. Passed around as a value, so scanning, SmartDelete and a dropped
    /// .app can run at the same time; they used to rebuild one shared dictionary under each other's feet.
    private typealias LocationIndex = [String: [String]]
    private typealias LiveBundleIndex = [String: Set<String>]

    public init(
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        appSearchRoots: [String]? = nil,
        includeSystemLocations: Bool = true
    ) {
        let stdHome = URL(fileURLWithPath: homeDirectory).standardizedFileURL.path
        self.home = stdHome
        self.appSearchRoots = appSearchRoots ?? ["/Applications", "\(stdHome)/Applications"]
        self.includeSystemLocations = includeSystemLocations
        self.relatedLocations = Self.buildRelatedLocations(home: stdHome, includeSystem: includeSystemLocations)
    }

    private static func buildRelatedLocations(home: String, includeSystem: Bool) -> [SearchLocation] {
        var list: [SearchLocation] = [
            SearchLocation(path: "\(home)/Library/Application Support", kind: .appSupport, recurseVendor: true),
            SearchLocation(path: "\(home)/Library/Caches", kind: .cache, recurseVendor: true),
            SearchLocation(path: "\(home)/Library/Caches/Metadata", kind: .cache, recurseVendor: false),
            SearchLocation(path: "\(home)/Library/Containers", kind: .container, recurseVendor: false),
            SearchLocation(path: "\(home)/Library/Group Containers", kind: .groupContainer, recurseVendor: false),
            SearchLocation(path: "\(home)/Library/Preferences", kind: .preferences, recurseVendor: false),
            SearchLocation(path: "\(home)/Library/Preferences/ByHost", kind: .preferences, recurseVendor: false),
            SearchLocation(path: "\(home)/Library/SyncedPreferences", kind: .syncedPreferences, recurseVendor: false),
            SearchLocation(path: "\(home)/Library/Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.ApplicationRecentDocuments", kind: .recentDocuments, recurseVendor: false),
            SearchLocation(path: "\(home)/Library/Saved Application State", kind: .savedState, recurseVendor: false),
            SearchLocation(path: "\(home)/Library/Logs", kind: .logs, recurseVendor: false),
            SearchLocation(path: "\(home)/Library/HTTPStorages", kind: .httpStorage, recurseVendor: false),
            SearchLocation(path: "\(home)/Library/WebKit", kind: .webKit, recurseVendor: false),
            SearchLocation(path: "\(home)/Library/Cookies", kind: .cookies, recurseVendor: false),
            SearchLocation(path: "\(home)/Library/Application Scripts", kind: .applicationScripts, recurseVendor: false),
            SearchLocation(path: "\(home)/Library/LaunchAgents", kind: .launchAgent, recurseVendor: false),
            SearchLocation(path: "\(home)/Library/PreferencePanes", kind: .plugin, recurseVendor: false),
            SearchLocation(path: "\(home)/Library/QuickLook", kind: .plugin, recurseVendor: false),
            SearchLocation(path: "\(home)/Library/Spotlight", kind: .plugin, recurseVendor: false),
            SearchLocation(path: "\(home)/Library/Services", kind: .plugin, recurseVendor: false),
            SearchLocation(path: "\(home)/Library/Contextual Menu Items", kind: .plugin, recurseVendor: false),
            SearchLocation(path: "\(home)/Library/Internet Plug-Ins", kind: .plugin, recurseVendor: false),
            SearchLocation(path: "\(home)/Library/Screen Savers", kind: .plugin, recurseVendor: false),
            SearchLocation(path: "\(home)/Library/Audio/Plug-Ins/Components", kind: .plugin, recurseVendor: false),
            SearchLocation(path: "\(home)/Library/Widgets", kind: .widget, recurseVendor: false)
        ]
        if includeSystem {
            list.append(contentsOf: [
                SearchLocation(path: "/Library/Application Support", kind: .appSupport, recurseVendor: true),
                SearchLocation(path: "/Library/Caches", kind: .cache, recurseVendor: false),
                SearchLocation(path: "/Library/Preferences", kind: .preferences, recurseVendor: false),
                SearchLocation(path: "/Library/Logs", kind: .logs, recurseVendor: false),
                SearchLocation(path: "/Library/LaunchAgents", kind: .launchAgent, recurseVendor: false),
                SearchLocation(path: "/Library/LaunchDaemons", kind: .launchDaemon, recurseVendor: false),
                SearchLocation(path: "/Library/PrivilegedHelperTools", kind: .privilegedHelper, recurseVendor: false),
                SearchLocation(path: "/private/var/db/receipts", kind: .receipt, recurseVendor: false),
                SearchLocation(path: "/Library/PreferencePanes", kind: .plugin, recurseVendor: false),
                SearchLocation(path: "/Library/QuickLook", kind: .plugin, recurseVendor: false),
                SearchLocation(path: "/Library/Spotlight", kind: .plugin, recurseVendor: false),
                SearchLocation(path: "/Library/Services", kind: .plugin, recurseVendor: false),
                SearchLocation(path: "/Library/Contextual Menu Items", kind: .plugin, recurseVendor: false),
                SearchLocation(path: "/Library/Internet Plug-Ins", kind: .plugin, recurseVendor: false),
                SearchLocation(path: "/Library/Screen Savers", kind: .plugin, recurseVendor: false),
                SearchLocation(path: "/Library/Audio/Plug-Ins/Components", kind: .plugin, recurseVendor: false),
                SearchLocation(path: "/Library/Widgets", kind: .widget, recurseVendor: false)
            ])
        }
        return list
    }

    public func discoverAppURLs() -> [(url: URL, isSystem: Bool, isInDownloads: Bool)] {
        var seen = Set<String>()
        var results: [(URL, Bool, Bool)] = []

        func addApp(_ url: URL, isSystem: Bool, isInDownloads: Bool) {
            let std = url.standardizedFileURL.path
            guard !seen.contains(std), url.pathExtension.lowercased() == "app" else { return }
            seen.insert(std)
            results.append((url, isSystem, isInDownloads))
        }

        func scanDir(_ dirPath: String, maxDepth: Int, isSystem: Bool, isInDownloads: Bool) {
            let dirURL = URL(fileURLWithPath: dirPath)
            guard let items = try? fm.contentsOfDirectory(
                at: dirURL,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ) else { return }

            for item in items {
                if MetadataHelper.isSymbolicLink(at: item) { continue }
                let ext = item.pathExtension.lowercased()
                if ext == "app" {
                    addApp(item, isSystem: isSystem, isInDownloads: isInDownloads)
                } else if maxDepth > 1 {
                    let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                    if isDir && ext != "app" && ext != "framework" && ext != "bundle" {
                        scanDir(item.path, maxDepth: maxDepth - 1, isSystem: isSystem, isInDownloads: isInDownloads)
                    }
                }
            }
        }

        for root in appSearchRoots {
            scanDir(root, maxDepth: 2, isSystem: false, isInDownloads: false)
        }
        scanDir("\(home)/Downloads", maxDepth: 1, isSystem: false, isInDownloads: true)
        if includeSystemLocations {
            scanDir("/System/Applications", maxDepth: 2, isSystem: true, isInDownloads: false)
        }

        return results
    }

    public func scanAllApps(
        settings: AppSettings = AppSettingsStore.load(),
        onProgress: (@Sendable (ScanProgress) -> Void)? = nil,
        isCancelled: (@Sendable () -> Bool)? = nil
    ) -> [InstalledAppItem] {
        let locations = makeLocationIndex()
        let discovered = discoverAppURLs()
        let liveBundles = buildLiveBundleIndex(from: discovered)
        let runningBundleIDs = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier })
        let runningURLs = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.standardizedFileURL.path })

        let total = max(1, discovered.count)
        let results = ResultBuffer(count: discovered.count)

        DispatchQueue.concurrentPerform(iterations: discovered.count) { index in
            if isCancelled?() == true { return }
            let entry = discovered[index]
            let app = self.inspectApp(
                at: entry.url,
                isSystemHint: entry.isSystem,
                isInDownloads: entry.isInDownloads,
                settings: settings,
                runningBundleIDs: runningBundleIDs,
                runningURLs: runningURLs,
                locations: locations,
                liveBundles: liveBundles
            )
            let doneNow = results.store(app, at: index)

            onProgress?(ScanProgress(
                phase: "Анализ приложений: \(app.name)",
                scannedCount: doneNow,
                fraction: Double(doneNow) / Double(total)
            ))
        }

        let annotated = AppDependencyIndex.annotateSharedOwners(on: results.apps)
        return annotated.sorted { lhs, rhs in
            if lhs.category.sortRank != rhs.category.sortRank {
                return lhs.category.sortRank < rhs.category.sortRank
            }
            return lhs.totalBytes > rhs.totalBytes
        }
    }

    public func inspectSingleApp(at url: URL, settings: AppSettings = AppSettingsStore.load()) -> InstalledAppItem {
        let runningBundleIDs = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier })
        let runningURLs = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.standardizedFileURL.path })
        let stdPath = url.standardizedFileURL.path
        let isSys = stdPath.hasPrefix("/System/")
        let isInDL = stdPath.hasPrefix("\(home)/Downloads/")
        let liveBundles = buildLiveBundleIndex(from: discoverAppURLs())
        return inspectApp(
            at: url,
            isSystemHint: isSys,
            isInDownloads: isInDL,
            settings: settings,
            runningBundleIDs: runningBundleIDs,
            runningURLs: runningURLs,
            locations: makeLocationIndex(),
            liveBundles: liveBundles
        )
    }

    public func inspectTrashedApp(at trashAppURL: URL) -> InstalledAppItem? {
        guard fm.fileExists(atPath: trashAppURL.path), trashAppURL.pathExtension.lowercased() == "app" else {
            return nil
        }
        let info = readBundleInfo(at: trashAppURL)

        // Do not suggest deleting leftovers for true SIP/hard-protected OS bundles.
        if VerdictEngine.isHardProtectedApp(bundleID: info.bundleID, url: trashAppURL) {
            return nil
        }

        // If another live copy with the same bundleID is still installed, NEVER prompt to delete shared tails.
        let liveBundles = buildLiveBundleIndex(from: discoverAppURLs())
        if hasLiveSibling(bundleID: info.bundleID, excluding: trashAppURL, in: liveBundles) {
            return nil
        }

        let leftovers = findRelatedFiles(
            appURL: trashAppURL,
            appName: info.name,
            bundleID: info.bundleID,
            isProtected: false,
            hasLiveSiblingCopy: false,
            locations: makeLocationIndex()
        )
        guard !leftovers.isEmpty else { return nil }

        let appBytes = MetadataHelper.fastDirectorySizeIncludingHidden(at: trashAppURL)
        let supportBytes = leftovers.filter { !$0.kind.isCacheLike }.reduce(0) { $0 + $1.sizeBytes }
        let cacheBytes = leftovers.filter { $0.kind.isCacheLike }.reduce(0) { $0 + $1.sizeBytes }
        let totalLeftovers = supportBytes + cacheBytes

        return InstalledAppItem(
            name: info.name,
            bundleID: info.bundleID,
            version: info.version,
            url: trashAppURL,
            architecture: MetadataHelper.detectArchitecture(appURL: trashAppURL),
            isSystemApp: false,
            isRunning: false,
            isProtected: false,
            isInDownloads: false,
            isUserLocked: false,
            isAlreadyInTrash: true,
            hasLiveSiblingCopy: false,
            appBundleBytes: appBytes,
            supportDataBytes: supportBytes,
            cacheBytes: cacheBytes,
            totalBytes: totalLeftovers,
            lastUsedDate: nil,
            dateAdded: nil,
            useCount: nil,
            unusedDays: nil,
            ageDays: nil,
            category: .mustDelete,
            verdictReason: "Приложение уже перемещено в Корзину — найдены оставшиеся файлы (\(RUFormat.bytes(totalLeftovers))).",
            tags: [
                SmartTag(text: "SmartDelete · В Корзине", icon: "trash.fill", tone: .danger),
                SmartTag(text: "Хвостов: \(leftovers.count)", icon: "puzzlepiece.extension.fill", tone: .warning)
            ],
            relatedFiles: leftovers
        )
    }

    public func scanTrashForAppsWithLeftovers() -> [InstalledAppItem] {
        let trashURL = URL(fileURLWithPath: "\(home)/.Trash")
        guard let items = try? fm.contentsOfDirectory(
            at: trashURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return [] }
        var results: [InstalledAppItem] = []
        for url in items where url.pathExtension.lowercased() == "app" {
            if let inspected = inspectTrashedApp(at: url) {
                results.append(inspected)
            }
        }
        return results.sorted { $0.totalBytes > $1.totalBytes }
    }

    private func readBundleInfo(at appURL: URL) -> (name: String, bundleID: String, version: String) {
        let infoPlistURL = appURL.appendingPathComponent("Contents/Info.plist")
        let plist = (try? Data(contentsOf: infoPlistURL))
            .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }

        let fallbackName = appURL.deletingPathExtension().lastPathComponent
        let name = (plist?["CFBundleDisplayName"] as? String)
            ?? (plist?["CFBundleName"] as? String)
            ?? fallbackName
        let bundleID = (plist?["CFBundleIdentifier"] as? String) ?? ""
        let version = (plist?["CFBundleShortVersionString"] as? String)
            ?? (plist?["CFBundleVersion"] as? String)
            ?? "—"
        return (name, bundleID, version)
    }

    private func buildLiveBundleIndex(from discovered: [(url: URL, isSystem: Bool, isInDownloads: Bool)]) -> LiveBundleIndex {
        var index: LiveBundleIndex = [:]
        for entry in discovered where !entry.isInDownloads {
            let std = entry.url.standardizedFileURL.path
            guard !std.contains("/.Trash/") else { continue }
            let bundleID = readBundleInfo(at: entry.url).bundleID.lowercased()
            guard !bundleID.isEmpty else { continue }
            index[bundleID, default: []].insert(std)
        }
        return index
    }

    private func hasLiveSibling(bundleID: String, excluding appURL: URL, in index: LiveBundleIndex) -> Bool {
        let low = bundleID.lowercased()
        guard !low.isEmpty, let paths = index[low] else { return false }
        let std = appURL.standardizedFileURL.path
        return paths.contains { $0 != std }
    }

    private func makeLocationIndex() -> LocationIndex {
        var index: LocationIndex = [:]
        for loc in relatedLocations {
            guard let entries = try? fm.contentsOfDirectory(atPath: loc.path) else { continue }
            index[loc.path] = entries
        }
        return index
    }

    /// Collects results of parallel inspections.
    private final class ResultBuffer: @unchecked Sendable {
        private let lock = NSLock()
        private var slots: [InstalledAppItem?]
        private var completed = 0

        init(count: Int) { slots = Array(repeating: nil, count: count) }

        func store(_ app: InstalledAppItem, at index: Int) -> Int {
            lock.lock()
            defer { lock.unlock() }
            slots[index] = app
            completed += 1
            return completed
        }

        var apps: [InstalledAppItem] {
            lock.lock()
            defer { lock.unlock() }
            return slots.compactMap { $0 }
        }
    }

    private func inspectApp(
        at url: URL,
        isSystemHint: Bool,
        isInDownloads: Bool,
        settings: AppSettings,
        runningBundleIDs: Set<String>,
        runningURLs: Set<String>,
        locations: LocationIndex,
        liveBundles: LiveBundleIndex
    ) -> InstalledAppItem {
        let info = readBundleInfo(at: url)
        let name = info.name
        let bundleID = info.bundleID
        let version = info.version

        let isSIP = MetadataHelper.isSIPProtected(url: url)
        let isSystem = isSystemHint || isSIP
        let userLocked = settings.isUserProtected(path: url.path)
        let hardProtected = isSystem || VerdictEngine.isHardProtectedApp(bundleID: bundleID, url: url)
        let advisoryProtected = !hardProtected && VerdictEngine.isAdvisoryProtectedApp(bundleID: bundleID, name: name)
        let isProtected = hardProtected || userLocked || advisoryProtected
        let isRunning = (!bundleID.isEmpty && runningBundleIDs.contains(bundleID))
            || runningURLs.contains(url.standardizedFileURL.path)
        let hasSibling = hasLiveSibling(bundleID: bundleID, excluding: url, in: liveBundles)

        let arch = MetadataHelper.detectArchitecture(appURL: url)
        let meta = MetadataHelper.readMetadata(url: url)

        let appBytes = MetadataHelper.fastDirectorySizeIncludingHidden(at: url)

        var related: [RelatedFileItem] = [
            RelatedFileItem(
                url: url,
                kind: .appBundle,
                sizeBytes: appBytes,
                isSelected: !isProtected,
                isProtected: hardProtected,
                provenance: .proven("Основной бандл .app"),
                riskCategory: .appBundle
            )
        ]

        // Only skip hunting tails for TRUE SIP/OS system apps; user-installed Apple apps
        // (Final Cut Pro, GarageBand, Pages, Keynote, Numbers, etc.) DO have removable Library tails!
        if !isSystem {
            let found = findRelatedFiles(
                appURL: url,
                appName: name,
                bundleID: bundleID,
                isProtected: hardProtected,
                hasLiveSiblingCopy: hasSibling,
                locations: locations
            )
            related.append(contentsOf: found)

            // Detect single-app wrapper folders like /Applications/Adobe Photoshop 2025/Adobe Photoshop 2025.app
            let siblings = findWrapperFolderSiblings(appURL: url, appName: name, hasLiveSiblingCopy: hasSibling)
            related.append(contentsOf: siblings)

            // Link creative media libraries (ALWAYS unselected by default so users opt in explicitly).
            let existingPaths = Set(related.map { $0.url.standardizedFileURL.path })
            let libraries = findCreativeLibraryFiles(appName: name, bundleID: bundleID)
                .filter { !existingPaths.contains($0.url.standardizedFileURL.path) }
            related.append(contentsOf: libraries)
        }

        let supportBytes = related
            .filter { $0.kind != .appBundle && !$0.kind.isCacheLike }
            .reduce(0) { $0 + $1.sizeBytes }
        let cacheBytes = related
            .filter { $0.kind.isCacheLike }
            .reduce(0) { $0 + $1.sizeBytes }
        let totalBytes = related.reduce(0) { $0 + $1.sizeBytes }
        let hasLaunch = related.contains { $0.kind == .launchAgent || $0.kind == .launchDaemon || $0.kind == .privilegedHelper }

        let verdict = VerdictEngine.evaluateApp(
            name: name,
            bundleID: bundleID,
            url: url,
            architecture: arch,
            isSystemApp: isSystem,
            isRunning: isRunning,
            isInDownloads: isInDownloads,
            appBundleBytes: appBytes,
            supportDataBytes: supportBytes,
            cacheBytes: cacheBytes,
            totalBytes: totalBytes,
            unusedDays: meta.unusedDays,
            ageDays: meta.ageDays,
            useCount: meta.useCount,
            hasLaunchItems: hasLaunch,
            userLocked: userLocked,
            protectRunningApps: settings.protectRunningApps,
            unusedThresholdDays: settings.unusedAppDaysThreshold
        )

        var tags = verdict.tags
        if hasSibling {
            tags.append(SmartTag(text: "Есть другая копия — общие данные сохранены", icon: "doc.on.doc.fill", tone: .warning))
        }

        return InstalledAppItem(
            name: name,
            bundleID: bundleID,
            version: version,
            url: url,
            architecture: arch,
            isSystemApp: isSystem,
            isRunning: isRunning,
            isProtected: verdict.isProtected,
            isHardProtected: verdict.isHardProtected,
            isInDownloads: isInDownloads,
            isUserLocked: userLocked,
            isAlreadyInTrash: false,
            hasLiveSiblingCopy: hasSibling,
            appBundleBytes: appBytes,
            supportDataBytes: supportBytes,
            cacheBytes: cacheBytes,
            totalBytes: totalBytes,
            lastUsedDate: meta.lastUsedDate,
            dateAdded: meta.dateAdded,
            useCount: meta.useCount,
            unusedDays: meta.unusedDays,
            ageDays: meta.ageDays,
            category: verdict.category,
            verdictReason: verdict.reason,
            tags: tags,
            relatedFiles: related
        )
    }

    private func findCreativeLibraryFiles(appName: String, bundleID: String) -> [RelatedFileItem] {
        let lowBundle = bundleID.lowercased()
        let lowName = appName.lowercased()
        var candidates: [URL] = []

        if lowBundle.contains("com.apple.finalcut") || lowName.contains("final cut pro") {
            let moviesURL = URL(fileURLWithPath: "\(home)/Movies")
            if let items = try? fm.contentsOfDirectory(at: moviesURL, includingPropertiesForKeys: [.isSymbolicLinkKey], options: [.skipsHiddenFiles]) {
                candidates.append(contentsOf: items.filter { $0.pathExtension.lowercased() == "fcpbundle" })
            }
            candidates.append(moviesURL.appendingPathComponent("Final Cut Backups.localized"))
            candidates.append(moviesURL.appendingPathComponent("Motion Templates.localized"))
            if includeSystemLocations {
                candidates.append(URL(fileURLWithPath: "/Library/Application Support/Final Cut Pro"))
            }
        } else if lowBundle.contains("com.apple.imovieapp") || lowName == "imovie" {
            let moviesURL = URL(fileURLWithPath: "\(home)/Movies")
            if let items = try? fm.contentsOfDirectory(at: moviesURL, includingPropertiesForKeys: [.isSymbolicLinkKey], options: [.skipsHiddenFiles]) {
                candidates.append(contentsOf: items.filter { $0.pathExtension.lowercased() == "imovielibrary" })
            }
        } else if lowBundle.contains("com.apple.logic10") || lowName.contains("logic pro") {
            candidates.append(URL(fileURLWithPath: "\(home)/Music/Logic"))
        } else if lowBundle.contains("com.apple.garageband10") || lowName.contains("garageband") {
            candidates.append(URL(fileURLWithPath: "\(home)/Music/GarageBand"))
        } else if lowBundle.contains("com.apple.photos") || lowName == "photos" {
            let picturesURL = URL(fileURLWithPath: "\(home)/Pictures")
            if let items = try? fm.contentsOfDirectory(at: picturesURL, includingPropertiesForKeys: [.isSymbolicLinkKey], options: [.skipsHiddenFiles]) {
                candidates.append(contentsOf: items.filter { $0.pathExtension.lowercased() == "photoslibrary" })
            }
        }

        return candidates.compactMap { url in
            guard fm.fileExists(atPath: url.path),
                  !MetadataHelper.isSymbolicLink(at: url),
                  !VerdictEngine.isHardCriticalPath(url.path) else { return nil }
            let size = MetadataHelper.fastDirectorySizeIncludingHidden(at: url)
            guard size > 0 else { return nil }
            return RelatedFileItem(
                url: url,
                kind: .other,
                sizeBytes: size,
                isSelected: false,
                isProtected: false,
                provenance: .proven("Медиатека / проекты приложения"),
                riskCategory: .userProjectOrLibrary
            )
        }
    }

    private func findWrapperFolderSiblings(appURL: URL, appName: String, hasLiveSiblingCopy: Bool) -> [RelatedFileItem] {
        let parent = appURL.deletingLastPathComponent()
        let grandParent = parent.deletingLastPathComponent().standardizedFileURL.path
        let allowedRoots = Set(appSearchRoots.map { URL(fileURLWithPath: $0).standardizedFileURL.path })
        guard allowedRoots.contains(grandParent) else {
            return []
        }
        let parentName = parent.lastPathComponent
        let lowParent = parentName.lowercased()
        let ignored: Set<String> = ["utilities", "extra", "chrome apps.localized", "setapp"]
        guard !ignored.contains(lowParent) else { return [] }

        let lowApp = appName.lowercased()
        let matchesName = lowParent.contains(lowApp) || lowApp.contains(lowParent)
            || lowParent.contains(appURL.deletingPathExtension().lastPathComponent.lowercased())
        guard matchesName else { return [] }

        guard let children = try? fm.contentsOfDirectory(
            at: parent,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return [] }

        let appBundles = children.filter { $0.pathExtension.lowercased() == "app" }
        guard appBundles.count == 1 else { return [] }

        var siblings: [RelatedFileItem] = []
        for child in children where child.standardizedFileURL.path != appURL.standardizedFileURL.path {
            let size = MetadataHelper.fastDirectorySizeIncludingHidden(at: child)
            siblings.append(RelatedFileItem(
                url: child,
                kind: .other,
                sizeBytes: size,
                isSelected: !hasLiveSiblingCopy,
                isProtected: false,
                provenance: .proven("Папка установки приложения"),
                riskCategory: .appData
            ))
        }
        return siblings
    }

    private func containerMetadataIdentifier(at containerURL: URL) -> String? {
        let metaURL = containerURL.appendingPathComponent(".com.apple.containermanagerd.metadata.plist")
        guard let data = try? Data(contentsOf: metaURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let id = plist["MCMMetadataIdentifier"] as? String else {
            return nil
        }
        return id.lowercased()
    }

    private func launchdPlistMatches(at plistURL: URL, appPath: String, lowBundle: String) -> Bool {
        guard plistURL.pathExtension.lowercased() == "plist",
              let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return false
        }
        let prog = (plist["Program"] as? String) ?? (plist["ProgramArguments"] as? [String])?.first
        if let prog {
            let stdProg = URL(fileURLWithPath: prog).standardizedFileURL.path
            if stdProg == appPath || stdProg.hasPrefix(appPath + "/") {
                return true
            }
        }
        if lowBundle.count >= 6, let label = (plist["Label"] as? String)?.lowercased() {
            if label == lowBundle || label.hasPrefix(lowBundle + ".") || label.hasPrefix(lowBundle + "-") {
                return true
            }
        }
        return false
    }

    private func findRelatedFiles(
        appURL: URL,
        appName: String,
        bundleID: String,
        isProtected: Bool,
        hasLiveSiblingCopy: Bool,
        locations: LocationIndex
    ) -> [RelatedFileItem] {
        let stdAppPath = appURL.standardizedFileURL.path
        let lowBundle = bundleID.lowercased()
        let isAppleUserApp = lowBundle.hasPrefix("com.apple.")
        let lowName = appName.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let compactName = lowName.replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "_", with: "")

        let signedAppGroups = Set(CodeSignatureInspector.appGroups(ofAppAt: stdAppPath).map { $0.lowercased() })

        // Vendor/product tokens to avoid sweeping unrelated apps from the same vendor (e.g. Google Chrome vs Google Drive).
        let parts = lowBundle.split(separator: ".").map(String.init)
        let vendorToken = (parts.count >= 2 && !isAppleUserApp) ? parts[1] : ""
        let productToken = parts.count >= 3 ? parts.dropFirst(2).joined(separator: ".") : ""

        let safeExactNames: Set<String> = Set([
            lowName,
            compactName
        ].filter { $0.count >= 4 })

        var foundPaths = Set<String>()
        var results: [RelatedFileItem] = []

        func matchesExactBundleID(_ entryName: String) -> Bool {
            guard lowBundle.count >= 6 else { return false }
            let low = entryName.lowercased()
            if low.hasPrefix("com.apple.") && !isAppleUserApp { return false }
            if low == lowBundle { return true }
            if low.hasPrefix(lowBundle + ".") || low.hasPrefix(lowBundle + "-") || low.hasPrefix(lowBundle + " ") {
                return true
            }
            if low.hasSuffix("." + lowBundle) || low.contains("." + lowBundle + ".") {
                return true
            }
            return false
        }

        func matchesByNameHeuristic(_ entryName: String) -> Bool {
            let low = entryName.lowercased()
            if low.hasPrefix("com.apple.") && !isAppleUserApp { return false }
            let stripped = stripKnownSuffix(low)
            let compactEntry = stripped.replacingOccurrences(of: " ", with: "")
                .replacingOccurrences(of: "-", with: "")
                .replacingOccurrences(of: "_", with: "")
            if safeExactNames.contains(stripped) || safeExactNames.contains(compactEntry) {
                return true
            }
            if isAppleUserApp { return false }
            if lowName.count >= 5 {
                if stripped == lowName { return true }
                if stripped.hasPrefix(lowName + " ") || stripped.hasPrefix(lowName + "-") || stripped.hasPrefix(lowName + ".") {
                    return true
                }
            }
            if productToken.count >= 5 && vendorToken.count >= 3 && stripped.contains(vendorToken) && stripped.contains(productToken) {
                return true
            }
            return false
        }

        /// Determines whether an entry is cryptographically/metadata-proven or only a name heuristic.
        func provenanceFor(entry: String, fullURL: URL, kind: RelatedFileKind) -> DeletionProvenance? {
            let low = entry.lowercased()
            if kind == .container, !lowBundle.isEmpty, containerMetadataIdentifier(at: fullURL) == lowBundle {
                return .proven("Метаданные контейнера (.com.apple.containermanagerd)")
            }
            if kind == .groupContainer, signedAppGroups.contains(low) {
                return .proven("App Group из подписи приложения")
            }
            if (kind == .launchAgent || kind == .launchDaemon),
               launchdPlistMatches(at: fullURL, appPath: stdAppPath, lowBundle: lowBundle) {
                return .proven("Запись launchd (.plist)")
            }
            if matchesExactBundleID(entry) {
                if kind == .receipt {
                    return .proven("Квитанция установщика (.bom / .plist)")
                }
                return .proven("Точный bundle ID (\(bundleID))")
            }
            if matchesByNameHeuristic(entry) {
                return .nameHeuristic("Совпадение по имени (без точного bundle ID)")
            }
            return nil
        }

        for loc in relatedLocations {
            guard let entries = locations[loc.path] else { continue }
            for entry in entries {
                if entry.hasPrefix(".") { continue }
                let fullURL = URL(fileURLWithPath: loc.path).appendingPathComponent(entry)
                if let provenance = provenanceFor(entry: entry, fullURL: fullURL, kind: loc.kind) {
                    let std = fullURL.standardizedFileURL.path
                    guard !foundPaths.contains(std) else { continue }
                    foundPaths.insert(std)
                    let size = MetadataHelper.fastDirectorySizeIncludingHidden(at: fullURL)
                    let itemProtected = isProtected || VerdictEngine.isProtectedPath(std)
                    let autoSelect = !itemProtected && !hasLiveSiblingCopy && provenance.isProven
                    results.append(RelatedFileItem(
                        url: fullURL,
                        kind: loc.kind,
                        sizeBytes: size,
                        isSelected: autoSelect,
                        isProtected: itemProtected,
                        provenance: provenance
                    ))
                } else if loc.recurseVendor && vendorToken.count >= 4 {
                    let lowEntry = entry.lowercased()
                    // Only inspect vendor subfolders like ~/Library/Application Support/Google/Chrome
                    if lowEntry == vendorToken || lowEntry == vendorToken.capitalized.lowercased() {
                        if let subEntries = try? fm.contentsOfDirectory(atPath: fullURL.path) {
                            for sub in subEntries where !sub.hasPrefix(".") {
                                let lowSub = sub.lowercased()
                                let productShort = productToken.split(separator: ".").first.map(String.init) ?? ""
                                let subURL = fullURL.appendingPathComponent(sub)
                                let provenSub: DeletionProvenance?
                                if matchesExactBundleID(sub) {
                                    provenSub = .proven("Точный bundle ID (\(bundleID))")
                                } else if matchesByNameHeuristic(sub)
                                    || (productShort.count >= 4 && (lowSub == productShort || lowSub.hasPrefix(productShort + " ") || lowSub.hasPrefix(productShort + ".")))
                                {
                                    provenSub = .nameHeuristic("Совпадение по имени внутри папки вендора")
                                } else {
                                    provenSub = nil
                                }
                                guard let provenance = provenSub else { continue }
                                let std = subURL.standardizedFileURL.path
                                guard !foundPaths.contains(std) else { continue }
                                foundPaths.insert(std)
                                let size = MetadataHelper.fastDirectorySizeIncludingHidden(at: subURL)
                                let itemProtected = isProtected || VerdictEngine.isProtectedPath(std)
                                let autoSelect = !itemProtected && !hasLiveSiblingCopy && provenance.isProven
                                results.append(RelatedFileItem(
                                    url: subURL,
                                    kind: loc.kind,
                                    sizeBytes: size,
                                    isSelected: autoSelect,
                                    isProtected: itemProtected,
                                    provenance: provenance
                                ))
                            }
                        }
                    }
                }
            }
        }

        // Name-only top-level folders in Home (~), ~/Documents, ~/Movies (e.g. ~/Zotero) are strictly
        // review-only heuristics: NEVER auto-selected (`isSelected = false`).
        if !isAppleUserApp && lowName.count >= 5 {
            let userRoots: [(path: String, label: String)] = [
                (home, "Догадка по имени в домашней папке (~)"),
                ("\(home)/Documents", "Догадка по имени в ~/Documents"),
                ("\(home)/Movies", "Догадка по имени в ~/Movies")
            ]
            for root in userRoots {
                let rootURL = URL(fileURLWithPath: root.path)
                guard let entries = try? fm.contentsOfDirectory(
                    at: rootURL,
                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                    options: [.skipsHiddenFiles]
                ) else { continue }
                for entry in entries {
                    let lowEntry = entry.lastPathComponent.lowercased()
                    if root.path == home && HiddenDataScanner.standardHomeFolders.contains(lowEntry) { continue }
                    guard !MetadataHelper.isSymbolicLink(at: entry),
                          (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
                    let compactEntry = lowEntry.replacingOccurrences(of: " ", with: "")
                        .replacingOccurrences(of: "-", with: "")
                        .replacingOccurrences(of: "_", with: "")
                    guard lowEntry == lowName || compactEntry == compactName else { continue }
                    let std = entry.standardizedFileURL.path
                    guard !foundPaths.contains(std), !VerdictEngine.isProtectedPath(std) else { continue }
                    foundPaths.insert(std)
                    let size = MetadataHelper.fastDirectorySizeIncludingHidden(at: entry)
                    let itemProtected = isProtected || VerdictEngine.isProtectedPath(std)
                    results.append(RelatedFileItem(
                        url: entry,
                        kind: .other,
                        sizeBytes: size,
                        isSelected: false,
                        isProtected: itemProtected,
                        provenance: .nameHeuristic(root.label),
                        riskCategory: .userProjectOrLibrary
                    ))
                }
            }
        }

        return results.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    private func stripKnownSuffix(_ lower: String) -> String {
        let suffixes = [".plist", ".savedstate", ".binarycookies", ".sfl2", ".sfl3", ".lockfile", ".log", ".app"]
        for s in suffixes where lower.hasSuffix(s) {
            return String(lower.dropLast(s.count))
        }
        return lower
    }
}
