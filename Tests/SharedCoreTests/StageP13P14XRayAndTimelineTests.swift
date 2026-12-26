import Foundation
import Testing
@testable import SharedCore

@Suite("v4.0 P1.3 & P1.4: App X-Ray reverse dependency index & HMAC Storage Replay timeline")
struct StageP13P14XRayAndTimelineTests {

    private func makeApp(
        name: String,
        bundleID: String,
        path: String,
        related: [RelatedFileItem]
    ) -> InstalledAppItem {
        InstalledAppItem(
            name: name,
            bundleID: bundleID,
            version: "1.0",
            url: URL(fileURLWithPath: path),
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
            relatedFiles: related
        )
    }

    @Test("App X-Ray detects shared App Group between two apps and clears it only when both are removed")
    func appXRaySharedAppGroupAndLaunchd() {
        let sharedGroupURL = URL(fileURLWithPath: "/Users/test/Library/Group Containers/group.com.forma.shared")
        let app1CacheURL = URL(fileURLWithPath: "/Users/test/Library/Caches/com.forma.editor")
        let app1AgentURL = URL(fileURLWithPath: "/Users/test/Library/LaunchAgents/com.forma.helper.plist")

        let editor = makeApp(
            name: "Forma Editor",
            bundleID: "com.forma.editor",
            path: "/Applications/Forma Editor.app",
            related: [
                RelatedFileItem(url: URL(fileURLWithPath: "/Applications/Forma Editor.app"), kind: .appBundle, sizeBytes: 50_000, isSelected: true, isProtected: false),
                RelatedFileItem(url: app1CacheURL, kind: .cache, sizeBytes: 20_000, isSelected: true, isProtected: false),
                RelatedFileItem(url: app1AgentURL, kind: .launchAgent, sizeBytes: 1_000, isSelected: false, isProtected: false),
                RelatedFileItem(url: sharedGroupURL, kind: .groupContainer, sizeBytes: 80_000, isSelected: false, isProtected: false)
            ]
        )
        let exporter = makeApp(
            name: "Forma Exporter",
            bundleID: "com.forma.exporter",
            path: "/Applications/Forma Exporter.app",
            related: [
                RelatedFileItem(url: URL(fileURLWithPath: "/Applications/Forma Exporter.app"), kind: .appBundle, sizeBytes: 30_000, isSelected: true, isProtected: false),
                RelatedFileItem(url: sharedGroupURL, kind: .groupContainer, sizeBytes: 80_000, isSelected: false, isProtected: false)
            ]
        )

        let index = AppDependencyIndex(apps: [editor, exporter]) { path in
            if path.contains("Forma") { return ["group.com.forma.shared"] }
            return []
        }

        // Removing only Editor leaves Exporter needing the shared container.
        let sim1 = index.simulateRemoval(of: editor, hasFullDiskAccess: true)
        #expect(sim1.neededByOtherApps.count == 1)
        #expect(sim1.neededByOtherApps.first?.otherOwners == ["Forma Exporter"])
        #expect(sim1.mayStayInLaunchd.count == 1)
        #expect(sim1.leavingWithApp.contains { $0.url == app1CacheURL })
        #expect(!sim1.leavingWithApp.contains { $0.url == sharedGroupURL })

        // Simulating removal of BOTH Editor and Exporter removes the shared blocker.
        let simBoth = index.simulateRemoval(
            of: editor,
            alsoRemovingBundlePaths: ["/Applications/Forma Exporter.app"],
            hasFullDiskAccess: true
        )
        #expect(simBoth.neededByOtherApps.isEmpty)
    }

    @Test("App X-Ray detects a second installed copy of the same bundleID")
    func appXRaySiblingBundleCopy() {
        let cache = URL(fileURLWithPath: "/Users/test/Library/Caches/com.example.tool")
        let copy1 = makeApp(
            name: "Tool",
            bundleID: "com.example.tool",
            path: "/Applications/Tool.app",
            related: [
                RelatedFileItem(url: URL(fileURLWithPath: "/Applications/Tool.app"), kind: .appBundle, sizeBytes: 10_000, isSelected: true, isProtected: false),
                RelatedFileItem(url: cache, kind: .cache, sizeBytes: 5_000, isSelected: false, isProtected: false)
            ]
        )
        let copy2 = makeApp(
            name: "Tool",
            bundleID: "com.example.tool",
            path: "/Users/test/Applications/Tool.app",
            related: [
                RelatedFileItem(url: URL(fileURLWithPath: "/Users/test/Applications/Tool.app"), kind: .appBundle, sizeBytes: 10_000, isSelected: true, isProtected: false)
            ]
        )
        let index = AppDependencyIndex(apps: [copy1, copy2]) { _ in [] }
        let sim = index.simulateRemoval(of: copy1)
        #expect(sim.siblingAppCopies == ["/Users/test/Applications/Tool.app"])
        #expect(sim.neededByOtherApps.count == 1)
    }

    @Test("StorageTimeline stores HMAC opaque keys (zero raw personal paths), enforces 30-day cap, and guards FDA changes")
    func storageTimelinePrivacyRetentionAndFDAGuard() throws {
        let box = try Sandbox()
        let keyURL = box.url.appendingPathComponent("timeline.key")
        let archiveURL = box.url.appendingPathComponent("timeline.json")
        let key = try #require(StorageTimelineStore.loadOrCreateKey(at: keyURL))

        let secretPath = "/Users/alice_secret_project/Library/Developer/Xcode/DerivedData"
        var archive = StorageTimelineArchive()
        let baseDate = Date(timeIntervalSince1970: 1_790_000_000)

        // Add 35 daily snapshots -> capped strictly at 30
        for day in 0..<35 {
            let d = baseDate.addingTimeInterval(Double(day) * 86_400)
            let idx = ScanSizeIndex(date: d, sizes: [secretPath: Int64(1_000_000_000 + day * 50_000_000)])
            let snap = StorageTimeline.buildSnapshot(from: idx, scopeFDA: true, freeBytes: 80_000_000_000, keyData: key)
            archive = StorageTimeline.appending(snap, to: archive)
        }
        #expect(archive.snapshots.count == 30)

        StorageTimelineStore.saveArchive(archive, to: archiveURL)
        let rawOnDisk = try String(contentsOf: archiveURL, encoding: .utf8)
        #expect(!rawOnDisk.contains("alice_secret_project"), "Raw personal paths must NEVER appear in timeline JSON on disk")
        #expect(!rawOnDisk.contains("DerivedData"))

        let loaded = StorageTimelineStore.loadArchive(from: archiveURL)
        #expect(loaded.snapshots.count == 30)

        // Matching FDA scope detects exact growth
        let firstSnap = try #require(loaded.snapshots.first)
        let cmpSameFDA = StorageTimeline.compare(
            baseline: firstSnap,
            currentSizesByPath: [secretPath: 5_000_000_000],
            currentFDA: true,
            keyData: key
        )
        #expect(cmpSameFDA.scopeMismatchNote == nil)
        #expect(cmpSameFDA.comparisons[secretPath]?.isGrowth == true)

        // Changed FDA scope refuses to fabricate growth
        let cmpChangedFDA = StorageTimeline.compare(
            baseline: firstSnap,
            currentSizesByPath: [secretPath: 5_000_000_000],
            currentFDA: false,
            keyData: key
        )
        #expect(cmpChangedFDA.comparisons.isEmpty)
        #expect(cmpChangedFDA.scopeMismatchNote != nil)

        // Clear removes both archive and HMAC key cleanly
        StorageTimelineStore.clearAll(archiveURL: archiveURL, keyURL: keyURL)
        #expect(!FileManager.default.fileExists(atPath: archiveURL.path))
        #expect(!FileManager.default.fileExists(atPath: keyURL.path))
    }
}
