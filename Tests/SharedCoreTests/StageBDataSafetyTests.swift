import Foundation
import Testing
@testable import SharedCore

@Suite("Stage B: Data safety & honest deletion regressions")
struct StageBDataSafetyTests {

    private func createAppBundle(
        in box: Sandbox,
        relativePath: String,
        name: String,
        bundleID: String
    ) throws -> URL {
        let plist: [String: Any] = [
            "CFBundleName": name,
            "CFBundleDisplayName": name,
            "CFBundleIdentifier": bundleID,
            "CFBundleShortVersionString": "1.0",
            "CFBundleExecutable": name
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try box.write("\(relativePath)/Contents/Info.plist", plistData)
        try box.write("\(relativePath)/Contents/MacOS/\(name)", bytes: 4096)
        return box.url.appendingPathComponent(relativePath)
    }

    private func makeFakeApp(name: String, bundleID: String, url: URL, relatedFiles: [RelatedFileItem] = []) -> InstalledAppItem {
        InstalledAppItem(
            name: name,
            bundleID: bundleID,
            version: "1.0",
            url: url,
            architecture: .appleSilicon,
            isSystemApp: false,
            isRunning: false,
            isProtected: false,
            isInDownloads: false,
            appBundleBytes: 50_000_000,
            supportDataBytes: 0,
            cacheBytes: 0,
            totalBytes: 50_000_000,
            lastUsedDate: nil,
            dateAdded: nil,
            useCount: nil,
            unusedDays: nil,
            ageDays: nil,
            category: .keep,
            verdictReason: "",
            tags: [],
            relatedFiles: relatedFiles
        )
    }

    // MARK: - 1. Name-only heuristic vs Proven evidence

    @Test("Zotero.app + ~/Zotero is a name heuristic and NEVER auto-selected")
    func zoteroHomeFolderIsNeverAutoSelected() throws {
        let box = try Sandbox()
        let appURL = try createAppBundle(in: box, relativePath: "Applications/Zotero.app", name: "Zotero", bundleID: "org.zotero.zotero")
        try box.write("Zotero/zotero.sqlite", bytes: 100_000)
        try box.write("Library/Caches/org.zotero.zotero/cache.bin", bytes: 50_000)
        try box.write("Library/Application Support/Zotero/profile.dat", bytes: 50_000)

        // Container with real containermanagerd metadata plist
        let metaPlist: [String: Any] = ["MCMMetadataIdentifier": "org.zotero.zotero"]
        let metaData = try PropertyListSerialization.data(fromPropertyList: metaPlist, format: .xml, options: 0)
        try box.write("Library/Containers/UUID-1234/.com.apple.containermanagerd.metadata.plist", metaData)
        try box.write("Library/Containers/UUID-1234/Data/file.dat", bytes: 10_000)

        let scanner = AppScanner(
            homeDirectory: box.url.path,
            appSearchRoots: [box.path("Applications")],
            includeSystemLocations: false
        )
        let inspected = scanner.inspectSingleApp(at: appURL)

        let homeZotero = try #require(inspected.relatedFiles.first { $0.url.standardizedFileURL.path == box.path("Zotero") })
        #expect(!homeZotero.isSelected, "~/Zotero must NEVER be auto-selected")
        #expect(homeZotero.provenance.isHeuristic)
        #expect(homeZotero.riskCategory == .userProjectOrLibrary)

        // Name-only Library folder without exact bundleID is also unselected heuristic
        let nameOnlyLib = try #require(inspected.relatedFiles.first { $0.url.standardizedFileURL.path == box.path("Library/Application Support/Zotero") })
        #expect(!nameOnlyLib.isSelected)
        #expect(nameOnlyLib.provenance.isHeuristic)

        // Exact bundleID cache IS proven and auto-selected
        let provenCache = try #require(inspected.relatedFiles.first { $0.url.standardizedFileURL.path == box.path("Library/Caches/org.zotero.zotero") })
        #expect(provenCache.isSelected)
        #expect(provenCache.provenance.isProven)

        // Container matched via .com.apple.containermanagerd.metadata.plist IS proven and auto-selected
        let provenContainer = try #require(inspected.relatedFiles.first { $0.url.standardizedFileURL.path == box.path("Library/Containers/UUID-1234") })
        #expect(provenContainer.isSelected)
        #expect(provenContainer.provenance.isProven)
    }

    @Test("Non-game home folders like ~/Docker, ~/Telegram, ~/Zotero are never flagged as games")
    func nonGameHomeFoldersNotFlaggedAsGames() throws {
        let box = try Sandbox()
        try box.write("Docker/vms/data.bin", bytes: 52_000_000)
        try box.write("Telegram/exports/chat.json", bytes: 52_000_000)
        try box.write("Zotero/storage/paper.pdf", bytes: 52_000_000)

        let apps = [
            makeFakeApp(name: "Docker Desktop", bundleID: "com.docker.docker", url: box.url.appendingPathComponent("Applications/Docker Desktop.app")),
            makeFakeApp(name: "Telegram Desktop", bundleID: "org.telegram.desktop", url: box.url.appendingPathComponent("Applications/Telegram Desktop.app")),
            makeFakeApp(name: "Zotero", bundleID: "org.zotero.zotero", url: box.url.appendingPathComponent("Applications/Zotero.app"))
        ]

        let found = HiddenDataScanner.scanLocalGames(installedApps: apps, homeDirectory: box.url.path)
        let names = Set(found.map(\.name))
        #expect(!names.contains("Docker"))
        #expect(!names.contains("Telegram"))
        #expect(!names.contains("Zotero"))
    }

    // MARK: - 2. resetApp & Absolute Deleter honor isSelected & protect creative libraries

    @Test("resetApp and absoluteQueueFiles honor isSelected and never include unselected creative libraries")
    func resetAppAndAbsoluteQueueProtectCreativeLibraries() throws {
        let box = try Sandbox()
        let fcpURL = try createAppBundle(in: box, relativePath: "Applications/Final Cut Pro.app", name: "Final Cut Pro", bundleID: "com.apple.FinalCut")
        try box.write("Movies/Project.fcpbundle/CurrentVersion.flexolibrary", bytes: 100_000)
        try box.write("Movies/Motion Templates.localized/Titles/title.moti", bytes: 50_000)
        try box.write("Library/Caches/com.apple.FinalCut/cache.bin", bytes: 40_000)

        let scanner = AppScanner(
            homeDirectory: box.url.path,
            appSearchRoots: [box.path("Applications")],
            includeSystemLocations: false
        )
        let fcp = scanner.inspectSingleApp(at: fcpURL)

        let bundleFile = try #require(fcp.relatedFiles.first { $0.url.lastPathComponent == "Project.fcpbundle" })
        let motionTemplates = try #require(fcp.relatedFiles.first { $0.url.lastPathComponent == "Motion Templates.localized" })
        #expect(!bundleFile.isSelected && bundleFile.riskCategory == .userProjectOrLibrary)
        #expect(!motionTemplates.isSelected && motionTemplates.riskCategory == .userProjectOrLibrary)

        // Reset plan must include proven cache, EXCLUDE app bundle, and EXCLUDE unselected creative libraries.
        let resetPlan = DeletionPlan.forAppReset(fcp)
        let resetPaths = Set(resetPlan.items.map { $0.url.standardizedFileURL.path })
        #expect(resetPaths.contains(box.path("Library/Caches/com.apple.FinalCut")))
        #expect(!resetPaths.contains(fcpURL.standardizedFileURL.path))
        #expect(!resetPaths.contains(box.path("Movies/Project.fcpbundle")))
        #expect(!resetPaths.contains(box.path("Movies/Motion Templates.localized")))
        #expect(!resetPlan.hasUserProjects)

        // Absolute Deleter queue must include app bundle + proven cache, EXCLUDE unselected creative libraries.
        let absQueue = DeletionPlan.absoluteQueueFiles(for: fcp)
        let absPaths = Set(absQueue.included.map { $0.url.standardizedFileURL.path })
        #expect(absPaths.contains(fcpURL.standardizedFileURL.path))
        #expect(absPaths.contains(box.path("Library/Caches/com.apple.FinalCut")))
        #expect(!absPaths.contains(box.path("Movies/Project.fcpbundle")))
        #expect(!absPaths.contains(box.path("Movies/Motion Templates.localized")))
    }

    // MARK: - 3. Duplicate .app copy with same bundleID

    @Test("Duplicate .app copy in Downloads keeps shared tails unselected and SmartDelete ignores it")
    func duplicateAppCopyPreservesSharedTails() throws {
        let box = try Sandbox()
        let liveURL = try createAppBundle(in: box, relativePath: "Applications/NotesPro.app", name: "NotesPro", bundleID: "com.example.notespro")
        let dlURL = try createAppBundle(in: box, relativePath: "Downloads/NotesPro.app", name: "NotesPro", bundleID: "com.example.notespro")
        let trashURL = try createAppBundle(in: box, relativePath: ".Trash/NotesPro.app", name: "NotesPro", bundleID: "com.example.notespro")
        try box.write("Library/Caches/com.example.notespro/cache.bin", bytes: 40_000)
        try box.write("Library/Preferences/com.example.notespro.plist", bytes: 2_000)

        let scanner = AppScanner(
            homeDirectory: box.url.path,
            appSearchRoots: [box.path("Applications")],
            includeSystemLocations: false
        )

        // Inspecting the copy in Downloads detects the live copy in Applications:
        let dlApp = scanner.inspectSingleApp(at: dlURL)
        #expect(dlApp.hasLiveSiblingCopy)
        let selectedInDL = dlApp.relatedFiles.filter(\.isSelected)
        #expect(selectedInDL.count == 1)
        #expect(selectedInDL.first?.url.standardizedFileURL.path == dlURL.standardizedFileURL.path)

        // SmartDelete on the trashed copy returns nil because liveURL is still installed!
        #expect(scanner.inspectTrashedApp(at: trashURL) == nil)

        // Remove live copy -> SmartDelete now finds the leftovers!
        try FileManager.default.removeItem(at: liveURL)
        let smart = try #require(scanner.inspectTrashedApp(at: trashURL))
        #expect(smart.relatedFiles.contains { $0.url.standardizedFileURL.path == box.path("Library/Caches/com.example.notespro") && $0.isSelected })
    }

    // MARK: - 4. Trash mode semantics & mixed basket split

    @Test("moveToTrash never permanently deletes cache or tmp inside a protected sandbox container")
    func moveToTrashNeverCallsRemoveItemOnProtectedContainer() throws {
        let box = try Sandbox()
        let lockedParent = try box.folder("locked_parent")
        let container = lockedParent.appendingPathComponent("com.example.sandboxed")
        let fm = FileManager.default
        try fm.createDirectory(at: container.appendingPathComponent("Data/Library/Caches"), withIntermediateDirectories: true)
        try fm.createDirectory(at: container.appendingPathComponent("Data/tmp"), withIntermediateDirectories: true)

        let metaFile = container.appendingPathComponent(".com.apple.containermanagerd.metadata.plist")
        let cacheFile = container.appendingPathComponent("Data/Library/Caches/cached.bin")
        let tmpFile = container.appendingPathComponent("Data/tmp/temp.bin")
        try Data("meta".utf8).write(to: metaFile)
        try Data(repeating: 0xAA, count: 4096).write(to: cacheFile)
        try Data(repeating: 0xBB, count: 4096).write(to: tmpFile)

        // Lock parent directory so trashItem fails with EACCES while inner Caches/tmp remain writable.
        chmod(lockedParent.path, 0o555)
        defer { chmod(lockedParent.path, 0o755) }

        let outcome = CleanupService.moveToTrash(
            items: [(url: container, sizeBytes: 8192, isProtected: false)],
            summaryTitle: "test trash protected container",
            recordHistory: false
        )

        #expect(outcome.movedURLs.isEmpty)
        #expect(!outcome.failed.isEmpty)
        #expect(fm.fileExists(atPath: cacheFile.path), "Trash mode must NEVER permanently delete Data/Library/Caches")
        #expect(fm.fileExists(atPath: tmpFile.path), "Trash mode must NEVER permanently delete Data/tmp")
    }

    @Test("Collector basket strictly separates normal files (Trash) from ~/.Trash items (permanent)")
    func collectorBasketSplitsNormalAndTrashItems() throws {
        let box = try Sandbox()
        let trashDir = try box.folder(".Trash")
        let normalFile = try box.write("Documents/draft.pdf", bytes: 20_000)
        let trashedFile = try box.write(".Trash/old.dmg", bytes: 50_000)

        let split = DeletionPlan.splitBasketByTrash(
            [
                (url: normalFile, title: "draft.pdf", kindLabel: "Файл", sizeBytes: 20_000),
                (url: trashedFile, title: "old.dmg", kindLabel: "Файл", sizeBytes: 50_000)
            ],
            trashDirectory: trashDir
        )

        let trashPlan = try #require(split.trashPlan)
        let permPlan = try #require(split.permanentTrashItemsPlan)

        #expect(trashPlan.mode == .trash)
        #expect(trashPlan.isReversible)
        #expect(trashPlan.items.map(\.url) == [normalFile])

        #expect(permPlan.mode == .permanentDelete)
        #expect(!permPlan.isReversible)
        #expect(permPlan.items.map(\.url) == [trashedFile])
    }

    // MARK: - 5. Untrusted appcleanerpro:// URL validation & confirmation

    @Test("AppURLCommand rejects traversal, control characters, excessive paths, and oversized URLs")
    func urlCommandStrictValidation() throws {
        let traversal = try #require(URL(string: "appcleanerpro://absolute-delete?path=/Users/test/../etc/passwd"))
        #expect(AppURLCommand.parse(traversal) == nil)

        let encodedNewline = try #require(URL(string: "appcleanerpro://hide-item?path=/tmp/foo%0Abar"))
        #expect(AppURLCommand.parse(encodedNewline) == nil)

        let tooManyQuery = (0..<60).map { "path=/tmp/file\($0)" }.joined(separator: "&")
        let tooManyURL = try #require(URL(string: "appcleanerpro://absolute-delete?\(tooManyQuery)"))
        #expect(AppURLCommand.parse(tooManyURL) == nil)

        let hugePath = "/" + String(repeating: "a", count: 9000)
        let hugeURL = try #require(URL(string: "appcleanerpro://absolute-delete?path=\(hugePath)"))
        #expect(AppURLCommand.parse(hugeURL) == nil)

        // Confirmation policy: .open and reversible Finder .toggleHiddenFiles run directly;
        // .setHidden, .queueForDeletion, and default .battery require confirmation.
        #expect(!AppURLCommand.open.requiresConfirmation)
        #expect(!AppURLCommand.toggleHiddenFiles.requiresConfirmation)
        #expect(AppURLCommand.setHidden(true, paths: ["/tmp/a"]).requiresConfirmation)
        #expect(AppURLCommand.queueForDeletion(paths: ["/tmp/a"]).requiresConfirmation)
        #expect(AppURLCommand.battery(.init(limitPercent: 80)).requiresConfirmation)
    }

    // MARK: - 6. Honest history accounting & JSON backwards compatibility

    @Test("Moving to Trash and then emptying Trash never double-counts freed bytes")
    func historyDoesNotDoubleCountTrashAndEmpty() throws {
        let entries = [
            CleanupHistoryEntry(itemCount: 3, freedBytes: 5_000_000_000, summary: "В Корзину", actionKind: .movedToTrash, volumeDeltaBytes: nil),
            CleanupHistoryEntry(itemCount: 3, freedBytes: 5_000_000_000, summary: "Очистка Корзины", actionKind: .permanentlyDeleted, volumeDeltaBytes: 4_800_000_000)
        ]
        let totals = CleanupHistoryTotals.summarize(entries)
        #expect(totals.movedToTrashBytes == 5_000_000_000)
        #expect(totals.permanentlyFreedBytes == 5_000_000_000)
        #expect(totals.measuredVolumeDeltaBytes == 4_800_000_000)
        #expect(totals.permanentlyFreedBytes != 10_000_000_000)

        // Legacy CleanupHistoryEntry JSON without actionKind/volumeDeltaBytes decodes cleanly.
        let legacyJSON = #"{"id":"11111111-1111-1111-1111-111111111111","date":"2026-12-20T10:00:00Z","itemCount":2,"freedBytes":1024,"summary":"old"}"#
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let decoded = try dec.decode(CleanupHistoryEntry.self, from: Data(legacyJSON.utf8))
        #expect(decoded.actionKind == .legacy)
        #expect(decoded.volumeDeltaBytes == nil)

        // Legacy RelatedFileItem JSON without provenance/riskCategory MUST decode conservatively as unknownLegacy & unselected (#10).
        let legacyFileJSON = #"{"url":"file:///tmp/cache","kind":"Кэши","sizeBytes":2048,"isSelected":true,"isProtected":false}"#
        let decodedFile = try JSONDecoder().decode(RelatedFileItem.self, from: Data(legacyFileJSON.utf8))
        #expect(decodedFile.provenance.isUnknownLegacy)
        #expect(!decodedFile.provenance.isProven)
        #expect(decodedFile.isSelected == false)
        #expect(decodedFile.riskCategory == .cacheOrLog)
    }
}
