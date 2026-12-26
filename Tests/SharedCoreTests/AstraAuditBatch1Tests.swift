import Foundation
import Darwin
import Testing
@testable import SharedCore

@Suite("Astra Audit Batch 1: APFS clone cache (#18A), legacy JSON (#10), X-Ray==Plan (#09), hierarchy guard (#07), hard-link dedup (#23) & exact cutRatio (#24)")
struct AstraAuditBatch1Tests {

    @Test("#18A: APFS clonefile folder returns exact 0 privateSize whether cache is cold or pre-warmed by fast walk")
    func apfsCloneWarmAndColdMatch() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("astra-clone-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        let srcDir = dir.appendingPathComponent("original")
        try fm.createDirectory(at: srcDir, withIntermediateDirectories: true)
        let src = srcDir.appendingPathComponent("source.bin")
        let dst = dir.appendingPathComponent("clone.bin")
        try Data(repeating: 74, count: 1_048_576).write(to: src)

        guard clonefile(src.path, dst.path, 0) == 0 else {
            // Non-APFS volume (not expected on macOS arm64, skip gracefully).
            return
        }
        let directPrivate = APFSInspector.privateSize(of: src.path)
        #expect(directPrivate == 0)

        let cache = DirectorySizeCache(alwaysActive: true)
        let quick = DirectoryMeasurer.measure(path: srcDir.path, cache: cache, measurePrivateSize: false)
        let warmPrivate = DirectoryMeasurer.measure(path: srcDir.path, cache: cache, measurePrivateSize: true)
        let coldPrivate = DirectoryMeasurer.measure(path: srcDir.path, cache: nil, measurePrivateSize: true)

        #expect(quick.allocatedBytes == 1_048_576)
        #expect(warmPrivate.estimatedReclaimableBytes == 0)
        #expect(coldPrivate.estimatedReclaimableBytes == 0)
        #expect(warmPrivate.estimatedReclaimableBytes == coldPrivate.estimatedReclaimableBytes)
    }

    @Test("#07: filterGuardedAncestors blocks parent deletion across normal, trailing slash, case-variant on APFS, and parent symlink alias")
    func hierarchyGuardBlocksCaseVariantAndSymlinkParent() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("astra-guard-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        let sub = dir.appendingPathComponent("GuardTest")
        try fm.createDirectory(at: sub.appendingPathComponent("Child"), withIntermediateDirectories: true)
        let alias = dir.appendingPathComponent("alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: sub)

        let item = DeletionPlanItem(
            url: sub,
            kindLabel: "Test",
            provenance: .proven("Test"),
            riskCategory: .appData,
            mode: .trash,
            sizeBytes: 1000
        )

        func remainingCount(guarding path: String) -> Int {
            DeletionPlan(summary: "Test", mode: .trash, items: [item], guardedDescendantPaths: [path]).items.count
        }

        #expect(remainingCount(guarding: sub.path + "/Child") == 0)
        #expect(remainingCount(guarding: sub.path + "/Child/") == 0)
        #expect(remainingCount(guarding: alias.path + "/Child") == 0)

        // On case-insensitive APFS, different case MUST ALSO be blocked!
        if fm.fileExists(atPath: dir.appendingPathComponent("guardtest").path) {
            #expect(remainingCount(guarding: dir.path + "/guardtest/Child") == 0)
        }

        // Candidate passing THROUGH a symlinked parent must be rejected as ambiguous.
        let symlinkedCandidate = DeletionPlanItem(
            url: alias.appendingPathComponent("Child"),
            kindLabel: "Test",
            provenance: .proven("Test"),
            riskCategory: .appData,
            mode: .trash,
            sizeBytes: 500
        )
        let planThroughSymlink = DeletionPlan(summary: "Test", mode: .trash, items: [symlinkedCandidate])
        #expect(planThroughSymlink.items.isEmpty)
        #expect(!planThroughSymlink.blockedConflicts.isEmpty)
    }

    @Test("#09: App X-Ray and DeletionPlan share one ownership truth — shared App Group container is blocked from deletion")
    func xrayAndDeletionPlanAgreeOnSharedGroupContainer() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("astra-shared-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        let groupURL = dir.appendingPathComponent("SharedGroup")
        try fm.createDirectory(at: groupURL, withIntermediateDirectories: true)

        let sharedFile = RelatedFileItem(
            url: groupURL,
            kind: .groupContainer,
            sizeBytes: 4096,
            isSelected: true,
            isProtected: false,
            provenance: .proven("App Group из подписи приложения")
        )
        let appA = InstalledAppItem(
            name: "SuiteEditor", bundleID: "org.example.editor", version: "1.0",
            url: URL(fileURLWithPath: "/Applications/SuiteEditor.app"),
            architecture: .universal, isSystemApp: false, isRunning: false,
            isProtected: false, isInDownloads: false,
            appBundleBytes: 1000, supportDataBytes: 4096, cacheBytes: 0, totalBytes: 5096,
            lastUsedDate: nil, dateAdded: nil, useCount: nil, unusedDays: nil, ageDays: nil,
            category: .review, verdictReason: "test", tags: [],
            relatedFiles: [sharedFile]
        )
        let appB = InstalledAppItem(
            name: "SuiteSibling", bundleID: "org.example.sibling", version: "1.0",
            url: URL(fileURLWithPath: "/Applications/SuiteSibling.app"),
            architecture: .universal, isSystemApp: false, isRunning: false,
            isProtected: false, isInDownloads: false,
            appBundleBytes: 1000, supportDataBytes: 0, cacheBytes: 0, totalBytes: 1000,
            lastUsedDate: nil, dateAdded: nil, useCount: nil, unusedDays: nil, ageDays: nil,
            category: .review, verdictReason: "test", tags: [],
            relatedFiles: []
        )

        let index = AppDependencyIndex(apps: [appA, appB], appGroupsProvider: { _ in ["SharedGroup"] })
        let sim = index.simulateRemoval(of: appA)
        let plan = DeletionPlan.forAppSelectedFiles(appA, mode: .trash, dependencyIndex: index)

        #expect(sim.neededByOtherApps.count == 1)
        #expect(sim.leavingWithApp.isEmpty)
        #expect(plan.items.isEmpty)
        #expect(plan.blockedConflicts.count == 1)

        // Annotated apps (as produced by AppScanner) also enforce 0 targets even without explicit index argument!
        let annotated = AppDependencyIndex.annotateSharedOwners(on: [appA, appB], appGroupsProvider: { _ in ["SharedGroup"] })
        let annotatedA = try #require(annotated.first { $0.bundleID == "org.example.editor" })
        #expect(annotatedA.relatedFiles[0].isSelected == false)
        #expect(annotatedA.relatedFiles[0].sharedOtherOwners == ["SuiteSibling"])
        #expect(DeletionPlan.forAppSelectedFiles(annotatedA, mode: .trash).items.isEmpty)
    }

    @Test("#10: Legacy v3.1.2 SavedScanSnapshot missing provenance decodes as unknownLegacy, deselected, and blocked from cache-only & deletion plans")
    func legacySnapshotNeverPromotesToProven() throws {
        let legacyJSON = Data("""
        {"durationSeconds":1,"steamAudit":{"games":[],"internalCleanableFolders":[],"accounts":[]},"hiddenHeavyItems":[],"clutter":[],"trashBytes":0,"localGames":[],"apps":[{"name":"AnExample","supportDataBytes":0,"isInDownloads":false,"version":"1","url":"file:///Applications/AnExample.app","category":"review","appBundleBytes":1024,"isProtected":false,"totalBytes":13369,"isRunning":false,"isUserLocked":false,"bundleID":"org.example.test","cacheBytes":12345,"tags":[],"relatedFiles":[{"url":"file:///Users/Test/Library/Caches/AnExample","kind":"Кэши","sizeBytes":12345,"isSelected":true,"isProtected":false}],"isSystemApp":false,"verdictReason":"example","architecture":"Universal","isHardProtected":false,"isAlreadyInTrash":false}],"appInternalAudits":[],"savedAt":"2026-12-26T01:55:24Z"}
        """.utf8)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let snapshot = try decoder.decode(SavedScanSnapshot.self, from: legacyJSON)
        let app = try #require(snapshot.apps.first)
        let legacyFile = try #require(app.relatedFiles.first)

        #expect(legacyFile.provenance.isUnknownLegacy)
        #expect(!legacyFile.provenance.isProven)
        #expect(legacyFile.isSelected == false)
        #expect(app.cleanableCacheBytes == 0)
        #expect(DeletionPlan.forAppCacheOnly(app).items.isEmpty)
        #expect(DeletionPlan.forAppSelectedFiles(app, mode: .trash).items.isEmpty)
    }

    @Test("#23 & #24: DiskTreeScanner deduplicates hard links across siblings and DiskSliceComparison keeps exact cutRatio")
    func hardLinkDeduplicationAndExactCutRatio() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("astra-hl-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        let fileA = dir.appendingPathComponent("file")
        try Data(repeating: 27, count: 32_768).write(to: fileA)
        let oneAlloc = DirectoryMeasurer.measure(path: fileA.path, cache: nil).allocatedBytes
        try fm.linkItem(at: fileA, to: dir.appendingPathComponent("other"))

        let res = DiskTreeScanner.scanDetailed(at: dir, maxChildren: 1, populateSubchildren: false)
        #expect(res.totalFolderBytes == oneAlloc)
        #expect(res.tailCount == 1)
        #expect(res.tailBytes == 0)

        let ratio1 = DiskSliceComparison(path: "/mock", beforeBytes: 1, afterBytes: 100, baselineLabel: "").cutRatio
        let ratio99 = DiskSliceComparison(path: "/mock", beforeBytes: 99, afterBytes: 100, baselineLabel: "").cutRatio
        #expect(ratio1 == 0.01)
        #expect(ratio99 == 0.99)
    }
}
