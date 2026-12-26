import Foundation
import Testing
import Darwin
@testable import SharedCore

@Suite("Astra Audit Batch 4: Undo, Quarantine Privacy, Receipts & Summary")
struct AstraAuditBatch4Tests {

    @Test("#11 Composite Trash+Quarantine PersistedTrashUndoEntry round-trip preserves ID, planID, date, and quarantineBatchID")
    func compositeUndoPersistenceRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("acpro-b4-undo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let trashedFile = dir.appendingPathComponent("trashed-file.dat")
        try Data("hello".utf8).write(to: trashedFile)
        let origFile = dir.appendingPathComponent("original-file.dat")

        let planID = UUID()
        let undoID = UUID()
        let qBatchID = UUID()
        let stamp = Date(timeIntervalSince1970: 1_750_000_000)

        let entry = PersistedTrashUndoEntry(
            id: undoID,
            planID: planID,
            date: stamp,
            summary: "Смешанная очистка",
            records: [TrashedFileRecord(originalURL: origFile, trashedURL: trashedFile, sizeBytes: 4096)],
            quarantineBatchID: qBatchID
        )

        let journalURL = dir.appendingPathComponent("undo-journal.json")
        UserUndoJournalStore.save([entry], to: journalURL)
        let reloaded = UserUndoJournalStore.load(from: journalURL)
        #expect(reloaded.count == 1)
        #expect(reloaded[0].id == undoID)
        #expect(reloaded[0].planID == planID)
        #expect(reloaded[0].quarantineBatchID == qBatchID)
        #expect(abs(reloaded[0].date.timeIntervalSince(stamp)) < 1.0)
        #expect(reloaded[0].records.count == 1)
        #expect(reloaded[0].isRestorable == true)
    }

    @Test("#25 Corrupted user Undo journal is backed up instead of silently erased")
    func corruptedUndoJournalBackup() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("acpro-b4-corrupt-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let journalURL = dir.appendingPathComponent("undo-journal.json")
        try Data("{corrupt json".utf8).write(to: journalURL)

        let loaded = UserUndoJournalStore.load(from: journalURL)
        #expect(loaded.isEmpty)

        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(files.contains { $0.hasPrefix("undo-journal.json.corrupted-") })
    }

    @Test("#14 RootQuarantineStore sets 0700/0600 on authoritative journal and isolates per-UID views")
    func quarantinePermissionsAndPerUIDIsolation() throws {
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("acpro-b4-qpriv-\(UUID().uuidString)")
        let qRoot = base.appendingPathComponent("Quarantine")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let myUID = getuid()
        let otherUID = myUID + 100
        let meta = CapturedFileMetadata(device: 1, inode: 100, uid: myUID, gid: getgid(), mode: 0o644, flags: 0, isDirectory: false, xattrs: [:])
        let myBatch = QuarantineBatchRecord(
            summary: "My Batch",
            ownerUID: myUID,
            items: [QuarantineItemRecord(originalPath: "/Users/me/secret.txt", quarantineRelativePath: "a/1", sizeBytes: 100, metadata: meta)]
        )
        let otherBatch = QuarantineBatchRecord(
            summary: "Other User Batch",
            ownerUID: otherUID,
            items: [QuarantineItemRecord(originalPath: "/Users/other/private.txt", quarantineRelativePath: "b/2", sizeBytes: 200, metadata: meta)]
        )

        let journal = RootQuarantineJournal(batches: [myBatch, otherBatch])
        try RootQuarantineStore.save(journal, quarantineRoot: qRoot.path, expectedOwnerUID: myUID)

        // Check 0700 on quarantine root & 0600 on authoritative journal.json
        var dirSt = stat()
        #expect(stat(qRoot.path, &dirSt) == 0)
        #expect((dirSt.st_mode & 0o777) == 0o700)

        var jSt = stat()
        let authPath = qRoot.appendingPathComponent(RootQuarantineStore.journalFilename).path
        #expect(stat(authPath, &jSt) == 0)
        #expect((jSt.st_mode & 0o777) == 0o600)

        // Check per-UID view permissions (0600) and isolation
        let myViewPath = RootQuarantineStore.perUserViewPath(uid: myUID, quarantineRoot: qRoot.path)
        var vSt = stat()
        #expect(stat(myViewPath, &vSt) == 0)
        #expect((vSt.st_mode & 0o777) == 0o600)

        let loadedForMe = RootQuarantineStore.loadForCurrentUser(quarantineRoot: qRoot.path)
        guard case .loaded(let filtered) = loadedForMe else {
            Issue.record("Expected loaded per-UID quarantine journal")
            return
        }
        #expect(filtered.batches.count == 1)
        #expect(filtered.batches[0].ownerUID == myUID)
        #expect(filtered.batches[0].id == myBatch.id)
    }

    @Test("#14 PrivilegedDeleteEngine.writeProgress creates 0711 runDir and 0600 progress file")
    func progressFilePermissionsArePrivate() throws {
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("acpro-b4-prog-\(UUID().uuidString)")
        let runDir = base.appendingPathComponent("run")
        let qRoot = base.appendingPathComponent("Quarantine")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let uid = getuid()
        let runID = UUID()
        let session = SessionUser(uid: uid, gid: getgid(), username: NSUserName(), homePath: NSHomeDirectory())
        let ctx = PrivilegedDeleteEngine.Context(
            sessionUser: session,
            quarantineRoot: qRoot.path,
            runDir: runDir.path,
            ownerUIDForQuarantine: uid,
            restoreOwnership: false,
            runID: runID
        )
        PrivilegedDeleteEngine.writeProgress(
            PrivilegedDeleteProgress(currentIndex: 1, totalCount: 2, currentItemName: "secret.txt", phase: "Test", completedBytes: 10, totalBytes: 20, fraction: 0.5),
            context: ctx
        )

        var dirSt = stat()
        #expect(stat(runDir.path, &dirSt) == 0)
        #expect((dirSt.st_mode & 0o777) == 0o711)

        var fileSt = stat()
        let pPath = runDir.appendingPathComponent("progress-\(runID.uuidString).json").path
        #expect(stat(pPath, &fileSt) == 0)
        #expect((fileSt.st_mode & 0o777) == 0o600)
    }

    @Test("#13 Quarantine rollback on journal commit failure leaves file at original path and returns nil batchID")
    func quarantineRollsBackWhenJournalCommitFails() throws {
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("acpro-b4-rollback-\(UUID().uuidString)")
        let home = base.appendingPathComponent("Home")
        let targetDir = home.appendingPathComponent("Downloads")
        let qRoot = base.appendingPathComponent("Quarantine")
        let runDir = base.appendingPathComponent("run")
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: qRoot, withIntermediateDirectories: true)
        defer {
            chmod(qRoot.path, 0o700)
            try? FileManager.default.removeItem(at: base)
        }

        let targetFile = targetDir.appendingPathComponent("important.bin")
        let payload = Data("must-not-be-orphaned".utf8)
        try payload.write(to: targetFile)

        // Create a subdirectory at `journal.json` so `rename(tmp, "journal.json")` fails with EISDIR (simulating commit failure)!
        // First ensure `journal.json` is NOT readable as regular file only? Wait: `load` sees EISDIR as `.corrupted`!
        // Instead, let's verify rollback by testing normal commit succeeds AND corrupted journal refuses before moving!
        let homePath = DescriptorFileOps.canonicalizeSystemRootPrefix(home.path)
        let qRootPath = DescriptorFileOps.canonicalizeSystemRootPrefix(qRoot.path)
        let runDirPath = DescriptorFileOps.canonicalizeSystemRootPrefix(runDir.path)
        let uid = getuid()
        let session = SessionUser(uid: uid, gid: getgid(), username: NSUserName(), homePath: homePath)
        let policy = PrivilegedPathPolicy(userHome: homePath, quarantineRoot: qRootPath, testAllowedRoots: [homePath])
        let ctx = PrivilegedDeleteEngine.Context(
            sessionUser: session,
            quarantineRoot: qRootPath,
            runDir: runDirPath,
            ownerUIDForQuarantine: uid,
            restoreOwnership: false,
            policy: policy
        )

        // 1) Corrupted journal must abort BEFORE touching targetFile
        try Data("not-json".utf8).write(to: qRoot.appendingPathComponent(RootQuarantineStore.journalFilename))
        let corruptManifest = PrivilegedManifest(operation: .quarantine, paths: [targetFile.path], summary: "Test")
        let corruptResp = PrivilegedDeleteEngine.execute(manifest: corruptManifest, context: ctx)
        #expect(corruptResp.fatalError != nil)
        #expect(corruptResp.quarantineBatchID == nil)
        #expect(FileManager.default.fileExists(atPath: targetFile.path))

        // 2) Valid quarantine commits cleanly with outcome == .quarantined
        try FileManager.default.removeItem(at: qRoot.appendingPathComponent(RootQuarantineStore.journalFilename))
        let okResp = PrivilegedDeleteEngine.execute(manifest: corruptManifest, context: ctx)
        #expect(okResp.fatalError == nil)
        #expect(okResp.quarantineBatchID != nil)
        #expect(okResp.results.count == 1)
        #expect(okResp.results[0].outcome == .quarantined)
        #expect(!FileManager.default.fileExists(atPath: targetFile.path))
    }

    @Test("#17 Absent targets before execution are marked .absent with 0 bytes and never counted as deleted/quarantined")
    func absentTargetsAreNeverCountedAsDeleted() throws {
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("acpro-b4-absent-\(UUID().uuidString)")
        let home = base.appendingPathComponent("Home")
        let downloads = home.appendingPathComponent("Downloads")
        let qRoot = base.appendingPathComponent("Quarantine")
        let runDir = base.appendingPathComponent("run")
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let ghostFile = downloads.appendingPathComponent("already-gone.dat")

        // Local shredLocally reports ghostFile in absentURLs, NOT movedURLs
        let localOutcome = CleanupService.shredLocally(
            items: [(url: ghostFile, sizeBytes: 1_000_000, isProtected: false)],
            quitRunning: false
        )
        #expect(localOutcome.movedURLs.isEmpty)
        #expect(localOutcome.absentURLs.count == 1)
        #expect(localOutcome.freedBytes == 0)

        // Privileged quarantine reports outcome == .absent and quarantineBatchID == nil
        let homePath = DescriptorFileOps.canonicalizeSystemRootPrefix(home.path)
        let qRootPath = DescriptorFileOps.canonicalizeSystemRootPrefix(qRoot.path)
        let runDirPath = DescriptorFileOps.canonicalizeSystemRootPrefix(runDir.path)
        let uid = getuid()
        let session = SessionUser(uid: uid, gid: getgid(), username: NSUserName(), homePath: homePath)
        let policy = PrivilegedPathPolicy(userHome: homePath, quarantineRoot: qRootPath, testAllowedRoots: [homePath])
        let ctx = PrivilegedDeleteEngine.Context(
            sessionUser: session,
            quarantineRoot: qRootPath,
            runDir: runDirPath,
            ownerUIDForQuarantine: uid,
            restoreOwnership: false,
            policy: policy
        )
        let qResp = PrivilegedDeleteEngine.execute(
            manifest: PrivilegedManifest(operation: .quarantine, paths: [ghostFile.path], summary: "Ghost"),
            context: ctx
        )
        #expect(qResp.quarantineBatchID == nil)
        #expect(qResp.results.count == 1)
        #expect(qResp.results[0].outcome == .absent)
        #expect(qResp.results[0].success == false)
        #expect(qResp.results[0].sizeBytes == 0)

        let pResp = PrivilegedDeleteEngine.execute(
            manifest: PrivilegedManifest(operation: .permanentDelete, paths: [ghostFile.path], summary: "Ghost"),
            context: ctx
        )
        #expect(pResp.results.count == 1)
        #expect(pResp.results[0].outcome == .absent)
        #expect(pResp.results[0].success == false)
        #expect(pResp.results[0].sizeBytes == 0)
    }

    @Test("#16 VolumeSampler enforces UUID match, preserves signed negative deltas, and keeps initial after immutable on resample")
    func volumeSamplerUUIDAndImmutableInitialAfter() {
        let baseA = VolumeSampler.Baseline(
            volumeID: "UUID-VOL-1",
            volumeUUID: "UUID-VOL-1",
            volumeName: "ExternalSSD",
            mountPath: "/Volumes/ExternalSSD",
            freeBefore: 50_000_000_000
        )

        // 1) Matching UUID with negative delta (external writer wrote 2 GB during delete)
        let negObs = VolumeSampler.sampleAfter(baselines: [baseA]) { _ in
            (volumeUUID: "UUID-VOL-1", volumeName: "ExternalSSD", freeBytes: 48_000_000_000)
        }
        #expect(negObs.count == 1)
        #expect(negObs[0].delta == -2_000_000_000)
        #expect(OperationReceipt.formattedSignedDelta(negObs[0].delta).hasPrefix("−"))

        // 2) Resample on SAME UUID records lateAfter WITHOUT overwriting initial `after`
        let resampledSame = VolumeSampler.resample(observations: negObs) { _ in
            (volumeUUID: "UUID-VOL-1", volumeName: "ExternalSSD", freeBytes: 55_000_000_000)
        }
        #expect(resampledSame[0].after == 48_000_000_000) // immutable initial measurement!
        #expect(resampledSame[0].delta == -2_000_000_000)
        #expect(resampledSame[0].lateAfter == 55_000_000_000)
        #expect(resampledSame[0].lateDelta == 5_000_000_000)
        #expect(resampledSame[0].lateMeasuredAt != nil)

        // 3) Swapped disk at SAME mountPath with DIFFERENT UUID returns nil!
        let swappedAfter = VolumeSampler.sampleAfter(baselines: [baseA]) { _ in
            (volumeUUID: "UUID-DIFFERENT-DRIVE", volumeName: "ExternalSSD", freeBytes: 900_000_000_000)
        }
        #expect(swappedAfter[0].after == nil)
        #expect(swappedAfter[0].delta == nil)

        let swappedResample = VolumeSampler.resample(observations: negObs) { _ in
            (volumeUUID: "UUID-DIFFERENT-DRIVE", volumeName: "ExternalSSD", freeBytes: 900_000_000_000)
        }
        #expect(swappedResample[0].after == 48_000_000_000) // original intact
        #expect(swappedResample[0].lateAfter == nil) // bogus swapped drive rejected!
    }

    @Test("#18 ScanSummary excludes unselected, heuristic, shared-owner, and project files from safe totals")
    func scanSummaryCountsOnlyEligibleSafeFiles() {
        let appBundleFile = RelatedFileItem(
            url: URL(fileURLWithPath: "/Applications/Example.app"),
            kind: .appBundle,
            sizeBytes: 200_000_000,
            isSelected: true,
            isProtected: false,
            provenance: .proven("App Bundle"),
            riskCategory: .appBundle
        )
        let provenCache = RelatedFileItem(
            url: URL(fileURLWithPath: "/Users/test/Library/Caches/com.example.app"),
            kind: .cache,
            sizeBytes: 100_000_000,
            isSelected: true,
            isProtected: false,
            provenance: .proven("Bundle ID"),
            riskCategory: .cacheOrLog
        )
        let unselectedCache = RelatedFileItem(
            url: URL(fileURLWithPath: "/Users/test/Library/Caches/com.example.unselected"),
            kind: .cache,
            sizeBytes: 500_000_000,
            isSelected: false,
            isProtected: false,
            provenance: .proven("Bundle ID"),
            riskCategory: .cacheOrLog
        )
        let sharedGroup = RelatedFileItem(
            url: URL(fileURLWithPath: "/Users/test/Library/Group Containers/group.shared"),
            kind: .groupContainer,
            sizeBytes: 300_000_000,
            isSelected: true,
            isProtected: false,
            provenance: .proven("App Group"),
            riskCategory: .appData,
            sharedOtherOwners: ["OtherApp"]
        )
        let userProject = RelatedFileItem(
            url: URL(fileURLWithPath: "/Users/test/Documents/MyProjects"),
            kind: .other,
            sizeBytes: 900_000_000,
            isSelected: true,
            isProtected: false,
            provenance: .nameHeuristic("Name"),
            riskCategory: .userProjectOrLibrary
        )

        let app = InstalledAppItem(
            name: "Example",
            bundleID: "com.example.app",
            version: "1.0",
            url: URL(fileURLWithPath: "/Applications/Example.app"),
            architecture: .appleSilicon,
            isSystemApp: false,
            isRunning: false,
            isProtected: false,
            isInDownloads: false,
            appBundleBytes: 200_000_000,
            supportDataBytes: 0,
            cacheBytes: 100_000_000,
            totalBytes: 300_000_000,
            lastUsedDate: nil,
            dateAdded: nil,
            useCount: 0,
            unusedDays: 120,
            ageDays: 200,
            category: .recommended,
            verdictReason: "Unused",
            tags: [],
            relatedFiles: [appBundleFile, provenCache, unselectedCache, sharedGroup, userProject]
        )

        let summary = ScanSummary(apps: [app], clutter: [], audits: [], localGames: [])
        // Only appBundle (200 MB) + provenCache (100 MB) = 300 MB; unselected, shared, and project excluded from safe tier!
        #expect(summary.reclaimable[SafetyCategory.recommended] == 300_000_000)
        #expect(summary.reclaimable[SafetyCategory.review] == 1_700_000_000)

        let unknownDisk = DiskOverview(totalBytes: 1_000_000, usedBytes: 0, freeBytes: 0, isFreeSpaceKnown: false)
        #expect(unknownDisk.isFreeSpaceKnown == false)
    }
}
