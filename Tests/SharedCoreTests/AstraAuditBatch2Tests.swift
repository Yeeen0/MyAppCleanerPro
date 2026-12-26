import Foundation
import Darwin
import Testing
@testable import SharedCore

@Suite("Astra Audit Batch 2: Privileged helper staging (#01), no auto-SIGKILL (#02) & preview object identity binding (#08)")
struct AstraAuditBatch2Tests {

    @Test("#01: AdminCommandPolicy stages one-shot root helper with SHA-256 verification and rejects user-owned binaries")
    func stagedOneShotHelperVerification() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("astra-helper-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        let fakeHelper = dir.appendingPathComponent("macguard-smc")
        try Data("#!/bin/sh\necho ok\n".utf8).write(to: fakeHelper)
        chmod(fakeHelper.path, 0o755)

        // User-owned binary in temp directory MUST NEVER pass root-owned executable check!
        #expect(!AdminCommandPolicy.verifyRootOwnedExecutable(atPath: fakeHelper.path))
        #expect(!AdminCommandPolicy.verifyRootOwnedExecutableMatching(installedPath: fakeHelper.path, bundledSourcePath: fakeHelper.path))

        let sha = try AdminCommandPolicy.sha256Hex(ofFileAtPath: fakeHelper.path)
        let script = try #require(AdminCommandPolicy.stagedOneShotShellScript(
            sourcePath: fakeHelper.path,
            expectedSHA256: sha,
            arguments: ["force-delete", "--manifest", "/tmp/m.json"]
        ))

        // Must stage with root:wheel 755, verify SHA-256 via shasum, execute staged path (NOT sourcePath), and remove staged temp copy.
        #expect(script.contains("/usr/bin/install -o root -g wheel -m 755"))
        #expect(script.contains("/usr/bin/shasum -a 256 -c -"))
        #expect(script.contains("exit 78"))
        #expect(script.contains("/bin/rm -f"))
        #expect(!script.contains("install-daemon"))
    }

    @Test("#08: TargetFileIdentity detects file replacement/swap between preview and execution in CleanupService and DescriptorFileOps")
    func objectIdentityDetectsMidFlightSwap() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("astra-swap-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        let target = dir.appendingPathComponent("cache.dat")
        try Data("original".utf8).write(to: target)

        // Capture preview identity BEFORE swap
        let item = DeletionPlanItem(
            url: target,
            kindLabel: "Кэш",
            provenance: .proven("Test"),
            riskCategory: .cacheOrLog,
            mode: .permanentDelete,
            sizeBytes: 8
        )
        let capturedID = try #require(item.expectedIdentity)

        // Simulate atomic replacement with a brand-new inode after preview confirmation!
        let replacement = dir.appendingPathComponent("replacement.dat")
        try Data("important-new-user-file".utf8).write(to: replacement)
        try fm.removeItem(at: target)
        try fm.moveItem(at: replacement, to: target)

        // 1. Local CleanupService MUST reject the swapped file and leave it intact!
        let outcome = CleanupService.shredLocally(
            items: [(url: target, sizeBytes: 8, isProtected: false)],
            quitRunning: false,
            expectedIdentities: [target.standardizedFileURL.path: capturedID]
        )
        #expect(outcome.movedURLs.isEmpty)
        #expect(outcome.failed.count == 1)
        #expect(fm.fileExists(atPath: target.path))

        // 2. DescriptorFileOps (used by root helper) MUST also throw .identityMismatch and leave file intact!
        do {
            try DescriptorFileOps.removeVerifiedTree(at: target.path, expectedIdentity: capturedID)
            Issue.record("Expected DescriptorError.identityMismatch")
        } catch DescriptorError.identityMismatch {
            // Expected!
        }
        #expect(fm.fileExists(atPath: target.path))

        // 3. Matching fresh identity succeeds cleanly!
        let freshID = try #require(TargetFileIdentity.capture(at: target))
        try DescriptorFileOps.removeVerifiedTree(at: target.path, expectedIdentity: freshID)
        #expect(!fm.fileExists(atPath: target.path))
    }

    @Test("#02: PrivilegedManifest preserves optional expectedIdentities and backwards-compatible decoding")
    func manifestRoundTripAndBackwardsCompat() throws {
        let legacyJSON = Data(#"{"schemaVersion":2,"operation":"quarantine","paths":["/tmp/a"],"summary":"s","quitRunningApps":true}"#.utf8)
        let decodedLegacy = try JSONDecoder().decode(PrivilegedManifest.self, from: legacyJSON)
        #expect(decodedLegacy.expectedIdentities == nil)

        let id = TargetFileIdentity(deviceID: 1, fileID: 42, fileModeType: UInt16(S_IFREG), volumeUUID: "VOL-1")
        let manifest = PrivilegedManifest(
            operation: .permanentDelete,
            paths: ["/tmp/a"],
            summary: "test",
            quitRunningApps: true,
            expectedIdentities: ["/tmp/a": id]
        )
        let encoded = try JSONEncoder().encode(manifest)
        let decoded = try JSONDecoder().decode(PrivilegedManifest.self, from: encoded)
        #expect(decoded.expectedIdentities?["/tmp/a"] == id)
    }
}
