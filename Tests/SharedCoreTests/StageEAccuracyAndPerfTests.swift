import Foundation
import Darwin
import Testing
@testable import SharedCore

@Suite("Stage E: APFS sizes, deduplication, performance guards & scanner accuracy")
struct StageEAccuracyAndPerfTests {

    // MARK: - 1. APFS 3-value size model & clone detection without F_LOG2PHYS

    @Test("APFSInspector reports privateSize < allocatedBytes for APFS clones and falls back honestly on error")
    func apfsCloneAndFallback() throws {
        let box = try Sandbox()
        let src = try box.write("orig.bin", bytes: 600_000, fill: 0x42)
        let cloneURL = box.url.appendingPathComponent("orig_cloned.bin")
        let rc = clonefile(src.path, cloneURL.path, 0)
        #expect(rc == 0)

        let regularCopy = try box.write("orig_real_copy.bin", bytes: 600_000, fill: 0x42)

        let cloneMeasure = DirectoryMeasurer.measure(path: cloneURL.path, cache: nil)
        let copyMeasure = DirectoryMeasurer.measure(path: regularCopy.path, cache: nil)

        #expect(cloneMeasure.logicalBytes == 600_000)
        #expect(cloneMeasure.allocatedBytes >= 600_000)
        #expect(cloneMeasure.estimatedReclaimableBytes < cloneMeasure.allocatedBytes)
        #expect(APFSInspector.hasSharedBlocks(at: cloneURL.path, allocatedBytes: cloneMeasure.allocatedBytes))

        #expect(copyMeasure.logicalBytes == 600_000)
        #expect(copyMeasure.allocatedBytes >= 600_000)
        #expect(copyMeasure.estimatedReclaimableBytes == copyMeasure.allocatedBytes)
        #expect(!APFSInspector.hasSharedBlocks(at: regularCopy.path, allocatedBytes: copyMeasure.allocatedBytes))

        // Honest fallback on error/unsupported filesystem: never returns 0 when allocatedBytes > 0.
        #expect(APFSInspector.estimatedReclaimableBytes(of: "/nonexistent/apfs-test-file", allocatedBytes: 123_456) == 123_456)

        // Directory walk with `measurePrivateSize: true` reflects shared clone blocks cleanly.
        let dirMeasure = DirectoryMeasurer.measure(path: box.url.path, cache: nil, measurePrivateSize: true)
        #expect(dirMeasure.allocatedBytes >= 1_800_000)
        #expect(dirMeasure.estimatedReclaimableBytes < dirMeasure.allocatedBytes)

        // DuplicateFinder detects the APFS clone without F_LOG2PHYS, while keeping the real copy reclaimable.
        let personal = PersonalFileIndex.scan(roots: [box.url.path])
        let groups = DuplicateFinder.find(in: personal, keepRule: .oldest)
        #expect(groups.count == 1)
        let group = try #require(groups.first)
        #expect(group.sharedWithOriginal.contains(cloneURL.standardizedFileURL.path))
        #expect(!group.sharedWithOriginal.contains(regularCopy.standardizedFileURL.path))
    }

    // MARK: - 2. Bounded LRU DirectorySizeCache

    @Test("Bounded LRU DirectorySizeCache evicts oldest entry and invalidates ancestors & descendants")
    func boundedLRUCache() {
        let cache = DirectorySizeCache(maxEntries: 3, alwaysActive: true)
        cache.store(DirectoryMeasure(allocatedBytes: 100, logicalBytes: 100, fileCount: 1), for: "/a")
        cache.store(DirectoryMeasure(allocatedBytes: 200, logicalBytes: 200, fileCount: 1), for: "/b")
        cache.store(DirectoryMeasure(allocatedBytes: 300, logicalBytes: 300, fileCount: 1), for: "/c")
        // Touch /a so /b becomes the least recently used entry.
        #expect(cache.measure(for: "/a")?.allocatedBytes == 100)
        cache.store(DirectoryMeasure(allocatedBytes: 400, logicalBytes: 400, fileCount: 1), for: "/d")

        #expect(cache.count == 3)
        #expect(cache.measure(for: "/b") == nil)
        #expect(cache.measure(for: "/a")?.allocatedBytes == 100)
        #expect(cache.measure(for: "/c")?.allocatedBytes == 300)
        #expect(cache.measure(for: "/d")?.allocatedBytes == 400)

        // Ancestor/descendant invalidation
        let treeCache = DirectorySizeCache(maxEntries: 10, alwaysActive: true)
        treeCache.store(DirectoryMeasure(allocatedBytes: 900, logicalBytes: 900, fileCount: 3), for: "/root")
        treeCache.store(DirectoryMeasure(allocatedBytes: 500, logicalBytes: 500, fileCount: 2), for: "/root/sub")
        treeCache.store(DirectoryMeasure(allocatedBytes: 200, logicalBytes: 200, fileCount: 1), for: "/root/sub/leaf")
        treeCache.store(DirectoryMeasure(allocatedBytes: 400, logicalBytes: 400, fileCount: 1), for: "/root/other")

        treeCache.invalidate(path: "/root/sub")
        #expect(treeCache.measure(for: "/root") == nil)
        #expect(treeCache.measure(for: "/root/sub") == nil)
        #expect(treeCache.measure(for: "/root/sub/leaf") == nil)
        #expect(treeCache.measure(for: "/root/other")?.allocatedBytes == 400)
    }

    // MARK: - 3. ScanSummary path deduplication

    @Test("ScanSummary deduplicates overlapping exact and parent/child paths across apps, clutter, and localGames")
    func scanSummaryDeduplication() {
        let appBundleURL = URL(fileURLWithPath: "/Applications/TestGame.app")
        let sharedCacheURL = URL(fileURLWithPath: "/Users/test/Library/Caches/com.example.game")
        let bundleLibURL = URL(fileURLWithPath: "/Users/test/Movies/Project.fcpbundle")
        let renderCacheURL = URL(fileURLWithPath: "/Users/test/Movies/Project.fcpbundle/Event/Render Files")

        let app = InstalledAppItem(
            name: "TestGame",
            bundleID: "com.example.game",
            version: "1.0",
            url: appBundleURL,
            architecture: .appleSilicon,
            isSystemApp: false,
            isRunning: false,
            isProtected: false,
            isInDownloads: false,
            appBundleBytes: 1_000_000_000,
            supportDataBytes: 0,
            cacheBytes: 200_000_000,
            totalBytes: 1_200_000_000,
            lastUsedDate: nil,
            dateAdded: nil,
            useCount: 0,
            unusedDays: 120,
            ageDays: 120,
            category: .recommended,
            verdictReason: "Unused",
            tags: [],
            relatedFiles: [
                RelatedFileItem(url: appBundleURL, kind: .appBundle, sizeBytes: 1_000_000_000, isSelected: true, isProtected: false),
                RelatedFileItem(url: sharedCacheURL, kind: .cache, sizeBytes: 200_000_000, isSelected: true, isProtected: false)
            ]
        )

        let clutter: [ClutterItem] = [
            // Exact overlap with app's cache folder!
            ClutterItem(
                title: "com.example.game", subtitle: "Cache", url: sharedCacheURL, section: .cachesAndDev,
                sizeBytes: 200_000_000, ageDays: 10, unusedDays: nil, category: .recommended,
                verdictReason: "Cache", tags: [], isProtected: false, isSelected: false
            ),
            // Parent (.review, 10 GB) and child (.recommended, 4 GB) overlap!
            ClutterItem(
                title: "Project.fcpbundle", subtitle: "Movies", url: bundleLibURL, section: .largeFiles,
                sizeBytes: 10_000_000_000, ageDays: 30, unusedDays: nil, category: .review,
                verdictReason: "Library", tags: [], isProtected: false, isSelected: false
            ),
            ClutterItem(
                title: "Render Files", subtitle: "FCP Render", url: renderCacheURL, section: .cachesAndDev,
                sizeBytes: 4_000_000_000, ageDays: 5, unusedDays: nil, category: .recommended,
                verdictReason: "Render", tags: [], isProtected: false, isSelected: false
            )
        ]

        // Exact overlap with app bundle!
        let localGames: [LocalGameItem] = [
            LocalGameItem(name: "TestGame", source: "Приложение (игра)", url: appBundleURL, sizeBytes: 1_000_000_000, ageDays: 120, isAppBundle: true),
            LocalGameItem(name: "StandaloneGame", source: "Папка ~/Games", url: URL(fileURLWithPath: "/Users/test/Games/Standalone"), sizeBytes: 500_000_000, ageDays: 30)
        ]

        let summary = ScanSummary(apps: [app], clutter: clutter, audits: [], localGames: localGames)

        // Recommended: 1 GB app + 200 MB shared cache (counted ONCE!) + 4 GB Render Files = 5.2 GB
        #expect(summary.reclaimable[.recommended] == 5_200_000_000)
        // Review: (10 GB fcpbundle - 4 GB Render Files) + 500 MB StandaloneGame = 6.5 GB (TestGame.app NOT double counted!)
        #expect(summary.reclaimable[.review] == 6_500_000_000)
    }

    // MARK: - 4. WorkspaceEventFilter (targeted .app extraction, cooldown, Low Power Mode)

    @Test("WorkspaceEventFilter ignores noisy inner app files, respects ~/Games cooldown and Low Power Mode")
    func workspaceEventFilter() {
        let home = "/Users/test"
        var now = Date(timeIntervalSince1970: 1_000)
        var lowPower = false
        var filter = WorkspaceEventFilter(homePath: home, gamesCooldownSeconds: 45)

        // Noisy internal file inside an .app bundle is ignored
        let noisy = filter.process(
            paths: [
                "/Applications/Slack.app/Contents/Resources/app.asar",
                "/Applications/AppCleaner Pro.app/Contents/Info.plist"
            ],
            now: now,
            isLowPowerMode: lowPower
        )
        #expect(noisy.isEmpty)

        // Info.plist or top-level .app extracts ONLY that specific app URL
        let appEvent = filter.process(
            paths: ["/Applications/Slack.app/Contents/Info.plist"],
            now: now,
            isLowPowerMode: lowPower
        )
        #expect(appEvent.changedAppURLs == [URL(fileURLWithPath: "/Applications/Slack.app")])
        #expect(!appEvent.appsDirectoryNeedsDiscovery)

        // ~/Games save write triggers once, then cools down for 45 seconds
        let game1 = filter.process(paths: ["\(home)/Games/Cyberpunk/save1.dat"], now: now, isLowPowerMode: lowPower)
        #expect(game1.gamesChanged)

        now = now.addingTimeInterval(15)
        let game2 = filter.process(paths: ["\(home)/Games/Cyberpunk/save2.dat"], now: now, isLowPowerMode: lowPower)
        #expect(!game2.gamesChanged)

        now = now.addingTimeInterval(35) // 50s total
        let game3 = filter.process(paths: ["\(home)/Games/Cyberpunk/save3.dat"], now: now, isLowPowerMode: lowPower)
        #expect(game3.gamesChanged)

        // Low Power Mode pauses all watcher events
        lowPower = true
        let lpm = filter.process(paths: ["/Applications/NewApp.app", "\(home)/Downloads/Installer.dmg"], now: now, isLowPowerMode: lowPower)
        #expect(lpm.isEmpty)
    }

    // MARK: - 5. MemoryPollingPolicy

    @Test("MemoryPollingPolicy polls top processes only when MemoryView process viewer is active")
    func memoryPollingPolicy() {
        var policy = MemoryPollingPolicy()
        policy.beginLiveStats()
        for _ in 0..<10 {
            let shouldPoll = policy.shouldPollProcessesOnTick()
            #expect(!shouldPoll)
        }

        policy.beginLiveProcesses()
        var polled = false
        for _ in 0..<4 {
            if policy.shouldPollProcessesOnTick() { polled = true }
        }
        #expect(polled)

        policy.endLiveProcesses()
        for _ in 0..<6 {
            let shouldPoll = policy.shouldPollProcessesOnTick()
            #expect(!shouldPoll)
        }
        policy.endLiveStats()
    }

    // MARK: - 6. Parent RelatedFileItem size recalculation on subfolder deletion

    @Test("InstalledAppItem recalculates parent RelatedFileItem size after deleting a subfolder")
    func parentRelatedFileRecalculation() throws {
        let box = try Sandbox()
        let parentDir = try box.folder("Support/MyApp")
        try box.write("Support/MyApp/keep.dat", bytes: 100_000)
        let subDir = try box.folder("Support/MyApp/BigCache")
        try box.write("Support/MyApp/BigCache/junk.bin", bytes: 500_000)

        let initialParentSize = MetadataHelper.fastDirectorySizeIncludingHidden(at: parentDir)
        let appURL = try box.folder("MyApp.app")
        let app = InstalledAppItem(
            name: "MyApp",
            bundleID: "com.example.myapp",
            version: "1.0",
            url: appURL,
            architecture: .appleSilicon,
            isSystemApp: false,
            isRunning: false,
            isProtected: false,
            isInDownloads: false,
            appBundleBytes: 1_000,
            supportDataBytes: initialParentSize,
            cacheBytes: 0,
            totalBytes: 1_000 + initialParentSize,
            lastUsedDate: nil, dateAdded: nil, useCount: nil, unusedDays: nil, ageDays: nil,
            category: .review, verdictReason: "", tags: [],
            relatedFiles: [
                RelatedFileItem(url: appURL, kind: .appBundle, sizeBytes: 1_000, isSelected: true, isProtected: false),
                RelatedFileItem(url: parentDir, kind: .appSupport, sizeBytes: initialParentSize, isSelected: true, isProtected: false)
            ]
        )

        // Delete the subfolder and recalculate
        try FileManager.default.removeItem(at: subDir)
        let removed = RemovedPathSet([subDir.standardizedFileURL.path])
        #expect(removed.containsDescendant(of: parentDir))
        #expect(!removed.contains(parentDir))

        let updated = try #require(app.updatingAfterDeletion(removed: removed))
        let updatedParent = try #require(updated.relatedFiles.first { $0.url.standardizedFileURL.path == parentDir.standardizedFileURL.path })
        #expect(updatedParent.sizeBytes < initialParentSize)
        #expect(updatedParent.sizeBytes >= 100_000)
        #expect(updated.supportDataBytes == updatedParent.sizeBytes)
        #expect(updated.totalBytes == 1_000 + updatedParent.sizeBytes)
    }

    // MARK: - 7. Scanner fixes (5.3)

    @Test("DeepDiskScanner.scanOrphans detects orphaned Motion Templates.localized & /Library/Application Support/Final Cut Pro")
    func orphanedFinalCutArtifacts() throws {
        let box = try Sandbox()
        try box.write("Home/Movies/Motion Templates.localized/Titles/big.dat", bytes: 2_000_000)
        try box.write("SysLib/Application Support/Final Cut Pro/Templates/data.bin", bytes: 2_000_000)

        let scanner = DeepDiskScanner(
            homeDirectory: box.path("Home"),
            systemLibraryPath: box.path("SysLib"),
            includeSystemLocations: true,
            checkLaunchServices: false
        )

        let orphansWithoutFCP = scanner.scanOrphans(installedApps: [])
        let titles = Set(orphansWithoutFCP.map(\.title))
        #expect(titles.contains("Motion Templates.localized"))
        #expect(titles.contains("Final Cut Pro"))
        for item in orphansWithoutFCP where item.title == "Motion Templates.localized" || item.title == "Final Cut Pro" {
            #expect(item.category == .review)
            #expect(!item.isSelected)
        }

        // When Final Cut Pro IS installed, neither folder is flagged as orphaned
        let fcpApp = InstalledAppItem(
            name: "Final Cut Pro", bundleID: "com.apple.FinalCut", version: "11.0",
            url: URL(fileURLWithPath: "/Applications/Final Cut Pro.app"),
            architecture: .appleSilicon, isSystemApp: false, isRunning: false,
            isProtected: false, isInDownloads: false, appBundleBytes: 100, supportDataBytes: 0, cacheBytes: 0, totalBytes: 100,
            lastUsedDate: nil, dateAdded: nil, useCount: nil, unusedDays: nil, ageDays: nil,
            category: .keep, verdictReason: "", tags: [], relatedFiles: []
        )
        let orphansWithFCP = scanner.scanOrphans(installedApps: [fcpApp])
        #expect(!orphansWithFCP.contains { $0.title == "Motion Templates.localized" || $0.title == "Final Cut Pro" })
    }

    @Test("HiddenDataScanner.scanLocalGames detects ~/Documents/Generals Zero Hour without flagging Docker/Zotero/Work")
    func documentsGameFolderDetection() throws {
        let box = try Sandbox()
        try box.write("Documents/Generals Zero Hour/Maps/arena.big", bytes: 25_000_000)
        try box.write("Documents/Docker/project.tar", bytes: 25_000_000)
        try box.write("Documents/Zotero/library.sqlite", bytes: 25_000_000)
        try box.write("Documents/Work/slides.pdf", bytes: 25_000_000)

        let found = HiddenDataScanner.scanLocalGames(installedApps: [], homeDirectory: box.url.path)
        let names = Set(found.map(\.name))
        #expect(names.contains("Generals Zero Hour"))
        #expect(!names.contains("Docker"))
        #expect(!names.contains("Zotero"))
        #expect(!names.contains("Work"))
    }

    @Test("HiddenDataScanner drills through Telegram stable & telegram-data wrappers to find postbox/media")
    func telegramWrapperDirAudit() throws {
        let box = try Sandbox()
        let rootStable = try box.folder("6N38VWS5BX.ru.keepcoder.Telegram")
        try box.write("6N38VWS5BX.ru.keepcoder.Telegram/stable/account-12345/postbox/media/video.mp4", bytes: 25_000_000)

        let rootLegacy = try box.folder("TelegramAlt")
        try box.write("TelegramAlt/telegram-data/account-99999/postbox/media/clip.mp4", bytes: 25_000_000)

        let stableItems = HiddenDataScanner.auditAppDirectory(rootURL: rootStable, appName: "Telegram", appBundlePath: nil)
        #expect(stableItems.contains { $0.safety == .safeToDelete && $0.title.contains("Telegram") })

        let legacyItems = HiddenDataScanner.auditAppDirectory(rootURL: rootLegacy, appName: "Telegram", appBundlePath: nil)
        #expect(legacyItems.contains { $0.safety == .safeToDelete && $0.title.contains("Telegram") })
    }

    @Test("DeepDiskScanner.scanInstallers finds Install macOS *.app and .ipsw firmware safely unselected")
    func macOSInstallerAndIPSWDetection() throws {
        let box = try Sandbox()
        try box.write("Apps/Install macOS Sequoia.app/Contents/SharedSupport/SharedSupport.dmg", bytes: 2_000_000)
        try box.write("Home/Library/iTunes/iPhone Software Updates/iPhone16,1_18.2_Restore.ipsw", bytes: 2_000_000)

        let scanner = DeepDiskScanner(
            homeDirectory: box.path("Home"),
            applicationsRoots: [box.path("Apps")],
            includeSystemLocations: false,
            checkLaunchServices: false
        )

        let installers = scanner.scanInstallers(installedApps: [])
        let titles = Set(installers.map(\.title))
        #expect(titles.contains("Install macOS Sequoia.app"))
        #expect(titles.contains("iPhone16,1_18.2_Restore.ipsw"))
        for item in installers where item.title == "Install macOS Sequoia.app" || item.title.hasSuffix(".ipsw") {
            #expect(!item.isSelected)
        }
    }

    @Test("Multi-browser audit detects extensions & app identities across Chrome, Arc, Brave, Edge, Yandex, Opera, Vivaldi, Firefox")
    func multiBrowserAudit() throws {
        let box = try Sandbox()
        let appSupport = "Home/Library/Application Support"

        let chromiumRoots: [(rel: String, profile: String, extName: String)] = [
            ("Google/Chrome", "Default", "ChromeExt"),
            ("Arc/User Data", "Default", "ArcExt"),
            ("BraveSoftware/Brave-Browser", "Default", "BraveExt"),
            ("Microsoft Edge", "Default", "EdgeExt"),
            ("Yandex/YandexBrowser", "Default", "YandexExt"),
            ("com.operasoftware.Opera", "", "OperaExt"),
            ("Vivaldi", "Default", "VivaldiExt")
        ]

        for entry in chromiumRoots {
            let base = entry.profile.isEmpty ? "\(appSupport)/\(entry.rel)" : "\(appSupport)/\(entry.rel)/\(entry.profile)"
            let manifest = "{\"name\": \"\(entry.extName)\", \"version\": \"1.0\"}"
            try box.write("\(base)/Extensions/ext123/1.0/manifest.json", Data(manifest.utf8))
            // Also seed cache for internal app audit
            try box.write("\(base)/GPUCache/data.bin", bytes: 16_000_000)
        }

        // Firefox profile with .xpi extension and cache2
        try box.write("\(appSupport)/Firefox/Profiles/abc.default-release/extensions/ublock@raymondhill.net.xpi", bytes: 200_000)
        try box.write("\(appSupport)/Firefox/Profiles/abc.default-release/cache2/entries/big.bin", bytes: 16_000_000)

        let scanner = DeepDiskScanner(
            homeDirectory: box.path("Home"),
            includeSystemLocations: false,
            checkLaunchServices: false
        )
        let plugins = scanner.scanPluginsAndWidgets()
        let pluginTitles = Set(plugins.map(\.title))

        for entry in chromiumRoots {
            #expect(pluginTitles.contains(entry.extName))
        }
        #expect(pluginTitles.contains { $0.contains("ublock@raymondhill.net") })

        let audits = HiddenDataScanner.scanAllAppsInternalData(installedApps: [], homeDirectory: box.path("Home"))
        let auditedNames = Set(audits.map(\.appName))
        for expected in ["Google Chrome", "Arc", "Brave Browser", "Microsoft Edge", "Yandex Browser", "Opera", "Vivaldi", "Firefox"] {
            #expect(auditedNames.contains(expected), "Missing browser audit for \(expected)")
        }
    }
}
