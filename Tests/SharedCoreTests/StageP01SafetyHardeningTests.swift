import Foundation
import Testing
@testable import SharedCore

@Suite("v4.0 P0.1: Safety hardening, descendant guards, admin policy, and URL opt-in")
struct StageP01SafetyHardeningTests {

    private func makeApp(url: URL, relatedFiles: [RelatedFileItem]) -> InstalledAppItem {
        InstalledAppItem(
            name: "Studio",
            bundleID: "com.example.studio",
            version: "4.0",
            url: url,
            architecture: .appleSilicon,
            isSystemApp: false,
            isRunning: false,
            isProtected: false,
            isInDownloads: false,
            appBundleBytes: 10_000_000,
            supportDataBytes: 0,
            cacheBytes: 0,
            totalBytes: 10_000_000,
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

    @Test("forAppCacheOnly rejects name-heuristic cache candidates and keeps proven caches")
    func cacheOnlyRejectsNameHeuristics() throws {
        let box = try Sandbox()
        let appURL = try box.folder("Applications/Studio.app")
        let provenCache = try box.write("Library/Caches/com.example.studio/a.bin", bytes: 4096).deletingLastPathComponent()
        let guessedCache = try box.write("Library/Caches/Studio/b.bin", bytes: 4096).deletingLastPathComponent()

        let app = makeApp(url: appURL, relatedFiles: [
            RelatedFileItem(url: appURL, kind: .appBundle, sizeBytes: 10_000, isSelected: true, isProtected: false, provenance: .proven("App"), riskCategory: .appBundle),
            RelatedFileItem(url: provenCache, kind: .cache, sizeBytes: 4096, isSelected: true, isProtected: false, provenance: .proven("Точный bundle ID"), riskCategory: .cacheOrLog),
            RelatedFileItem(url: guessedCache, kind: .cache, sizeBytes: 4096, isSelected: false, isProtected: false, provenance: .nameHeuristic("Совпадение по имени"), riskCategory: .cacheOrLog)
        ])

        let plan = DeletionPlan.forAppCacheOnly(app)
        let paths = Set(plan.items.map { $0.url.standardizedFileURL.path })
        #expect(paths.contains(provenCache.standardizedFileURL.path))
        #expect(!paths.contains(guessedCache.standardizedFileURL.path))
    }

    @Test("Selected parent folder is blocked when it contains a protected descendant or unselected user project")
    func parentBlockedWhenContainingGuardedDescendant() throws {
        let box = try Sandbox()
        let appURL = try box.folder("Applications/Studio.app")
        let parentDir = try box.folder("Library/Application Support/Studio")
        let nestedProject = try box.folder("Library/Application Support/Studio/Projects.studiolib")
        let safeCache = try box.folder("Library/Caches/com.example.studio")

        let app = makeApp(url: appURL, relatedFiles: [
            RelatedFileItem(url: appURL, kind: .appBundle, sizeBytes: 10_000, isSelected: true, isProtected: false, provenance: .proven("App"), riskCategory: .appBundle),
            RelatedFileItem(url: parentDir, kind: .appSupport, sizeBytes: 50_000, isSelected: true, isProtected: false, provenance: .proven("Bundle"), riskCategory: .appData),
            RelatedFileItem(url: nestedProject, kind: .appSupport, sizeBytes: 40_000, isSelected: false, isProtected: false, provenance: .proven("Project"), riskCategory: .userProjectOrLibrary),
            RelatedFileItem(url: safeCache, kind: .cache, sizeBytes: 2_000, isSelected: true, isProtected: false, provenance: .proven("Bundle"), riskCategory: .cacheOrLog)
        ])

        let plan = DeletionPlan.forAppSelectedFiles(app, mode: .trash)
        let includedPaths = Set(plan.items.map { $0.url.standardizedFileURL.path })
        #expect(!includedPaths.contains(parentDir.standardizedFileURL.path))
        #expect(includedPaths.contains(appURL.standardizedFileURL.path))
        #expect(includedPaths.contains(safeCache.standardizedFileURL.path))
        #expect(plan.hasBlockedConflicts)
        #expect(plan.blockedConflicts.first?.blockingDescendantPath == FileHierarchyResolver.resolve(nestedProject.path).canonicalPath)
    }

    @Test("AdminCommandPolicy validates snapshot timestamps strictly and builds safe direct system commands")
    func adminSnapshotAndDNSPolicy() {
        #expect(AdminCommandPolicy.isValidSnapshotStamp("2026-12-25-183045"))
        #expect(!AdminCommandPolicy.isValidSnapshotStamp("2026-12-25-183045; rm -rf /"))
        #expect(!AdminCommandPolicy.isValidSnapshotStamp("2026-12-25"))
        #expect(!AdminCommandPolicy.isValidSnapshotStamp("abcd-12-25-183045"))

        let cmd = AdminCommandPolicy.deleteSnapshotShellCommand(stamp: "2026-12-25-183045")
        #expect(cmd == "/usr/bin/tmutil deletelocalsnapshots '2026-12-25-183045'")
        #expect(AdminCommandPolicy.deleteSnapshotShellCommand(stamp: "bad;id") == nil)
        #expect(AdminCommandPolicy.flushDNSShellCommand().contains("/usr/bin/dscacheutil"))
    }

    @Test("AdminCommandPolicy builds atomic SHA-256 verified root daemon install script")
    func daemonInstallScriptChecksSHA256() throws {
        let box = try Sandbox()
        let fakeBin = try box.write("macguard-smc", Data("fake-macho-binary".utf8))
        let hash = try AdminCommandPolicy.sha256Hex(ofFileAtPath: fakeBin.path)
        #expect(AdminCommandPolicy.isValidSHA256Hex(hash))

        let script = try #require(AdminCommandPolicy.daemonInstallShellScript(
            sourcePath: fakeBin.path,
            expectedSHA256: hash
        ))
        #expect(script.contains("/usr/bin/install -d -o root -g wheel -m 755"))
        #expect(script.contains("/usr/bin/install -o root -g wheel -m 755"))
        #expect(script.contains("/usr/bin/shasum -a 256 -c -"))
        #expect(script.contains(hash))
        #expect(script.contains("install-daemon --source '/Library/Application Support/AppCleanerPro/macguard-smc'"))

        // Invalid hash or relative path is rejected
        #expect(AdminCommandPolicy.daemonInstallShellScript(sourcePath: "relative/bin", expectedSHA256: hash) == nil)
        #expect(AdminCommandPolicy.daemonInstallShellScript(sourcePath: fakeBin.path, expectedSHA256: "not-a-hash") == nil)
    }

    @Test("AppURLCommand confirmation policy honors opt-in Shortcuts battery setting while locking destructive and Finder paths")
    func urlConfirmationOptInPolicy() {
        #expect(!AppURLCommand.open.requiresConfirmation(allowUnconfirmedBatteryURLs: false))
        #expect(AppURLCommand.toggleHiddenFiles.requiresConfirmation(allowUnconfirmedBatteryURLs: false))
        #expect(AppURLCommand.battery(.init(limitPercent: 80)).requiresConfirmation(allowUnconfirmedBatteryURLs: false))
        #expect(!AppURLCommand.battery(.init(limitPercent: 80)).requiresConfirmation(allowUnconfirmedBatteryURLs: true))
        #expect(AppURLCommand.setHidden(true, paths: ["/tmp/x"]).requiresConfirmation(allowUnconfirmedBatteryURLs: true))
        #expect(AppURLCommand.queueForDeletion(paths: ["/tmp/x"]).requiresConfirmation(allowUnconfirmedBatteryURLs: true))
    }

    @Test("AppSettings decodes legacy JSON cleanly with safe v4 defaults")
    func settingsBackwardsCompatibility() throws {
        let legacyJSON = #"{"smartDeleteEnabled":true,"playSounds":false,"unusedAppDaysThreshold":60}"#
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(legacyJSON.utf8))
        #expect(decoded.playSounds == false)
        #expect(decoded.unusedAppDaysThreshold == 60)
        #expect(decoded.allowUnconfirmedBatteryURLs == false)
        #expect(decoded.soundDetail == .resultsOnly)
        #expect(decoded.storageTimelineEnabled == false)
        #expect(decoded.checkUpdatesAutomatically == false)
        #expect(decoded.appIconChoice == .liquidGlass)
    }
}
