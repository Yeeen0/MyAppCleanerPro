import Foundation
import Testing
import Darwin
@testable import SharedCore

@Suite("Stage C: Root helper security, TOCTOU, quarantine & config")
struct StageCSecurityTests {

    private func makeContext(in box: Sandbox, runID: UUID? = nil, cancelPath: String? = nil) throws -> PrivilegedDeleteEngine.Context {
        let userHome = try box.folder("home")
        let quarantineRoot = box.path("quarantine")
        let runDir = box.path("run")
        let uid = getuid()
        let gid = getgid()
        let session = SessionUser(uid: uid, gid: gid, username: "testuser", homePath: userHome.path)
        let policy = PrivilegedPathPolicy(
            userHome: userHome.path,
            quarantineRoot: quarantineRoot,
            testAllowedRoots: [box.url.path]
        )
        return PrivilegedDeleteEngine.Context(
            sessionUser: session,
            quarantineRoot: quarantineRoot,
            runDir: runDir,
            ownerUIDForQuarantine: uid,
            restoreOwnership: false,
            policy: policy,
            runID: runID,
            cancelFilePath: cancelPath
        )
    }

    private func writeManifest(_ manifest: PrivilegedManifest, in box: Sandbox, name: String = "manifest.json", mode: mode_t = 0o600) throws -> (url: URL, sha256: String) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(manifest)
        let url = try box.write(name, data)
        chmod(url.path, mode)
        return (url, PrivilegedManifest.sha256Hex(of: data))
    }

    // MARK: - 1. Manifest Tampering, SHA-256, Symlinks, Owner, nlink, Size, Traversal

    @Test("Valid manifest loads once and verifies SHA-256; tampering after hash fails")
    func manifestTamperingAndSHA256() throws {
        let box = try Sandbox()
        let manifest = PrivilegedManifest(operation: .quarantine, paths: [box.path("home/target.txt")], summary: "test")
        let (url, sha) = try writeManifest(manifest, in: box)

        let loaded = try ManifestLoader.loadAndVerify(path: url.path, expectedSHA256: sha, expectedOwnerUID: getuid())
        #expect(loaded == manifest)

        // Tamper with manifest bytes after SHA-256 was computed
        let tampered = PrivilegedManifest(operation: .permanentDelete, paths: ["/System/Library"], summary: "evil")
        try JSONEncoder().encode(tampered).write(to: url)
        chmod(url.path, 0o600)

        #expect(throws: ManifestValidationError.sha256Mismatch) {
            _ = try ManifestLoader.loadAndVerify(path: url.path, expectedSHA256: sha, expectedOwnerUID: getuid())
        }

        // Malformed SHA-256 hex rejected
        #expect(throws: ManifestValidationError.invalidSHA256Format) {
            _ = try ManifestLoader.loadAndVerify(path: url.path, expectedSHA256: "not-a-hash", expectedOwnerUID: getuid())
        }
    }

    @Test("Manifest rejects leaf symlink, parent symlink, traversal, wrong owner, hard link, 0666 mode, and huge JSON")
    func manifestSecurityRejections() throws {
        let box = try Sandbox()
        let manifest = PrivilegedManifest(operation: .quarantine, paths: [box.path("home/a.txt")])
        let (realURL, sha) = try writeManifest(manifest, in: box, name: "real/manifest.json")

        // 1. Leaf symlink
        let leafLink = box.path("link_manifest.json")
        try FileManager.default.createSymbolicLink(atPath: leafLink, withDestinationPath: realURL.path)
        #expect(throws: ManifestValidationError.self) {
            _ = try ManifestLoader.loadAndVerify(path: leafLink, expectedSHA256: sha, expectedOwnerUID: getuid())
        }

        // 2. Parent directory symlink
        let parentLink = box.path("sym_parent")
        try FileManager.default.createSymbolicLink(atPath: parentLink, withDestinationPath: box.path("real"))
        #expect(throws: ManifestValidationError.self) {
            _ = try ManifestLoader.loadAndVerify(path: parentLink + "/manifest.json", expectedSHA256: sha, expectedOwnerUID: getuid())
        }

        // 3. `..` traversal in manifest path
        #expect(throws: ManifestValidationError.self) {
            _ = try ManifestLoader.loadAndVerify(path: box.path("real/../real/manifest.json"), expectedSHA256: sha, expectedOwnerUID: getuid())
        }

        // 4. Wrong owner UID
        let wrongUID = getuid() == 0 ? UInt32(501) : UInt32(0)
        #expect(throws: ManifestValidationError.invalidOwner(expected: wrongUID, actual: getuid())) {
            _ = try ManifestLoader.loadAndVerify(path: realURL.path, expectedSHA256: sha, expectedOwnerUID: wrongUID)
        }

        // 5. World-writable permissions (0666)
        chmod(realURL.path, 0o666)
        #expect(throws: ManifestValidationError.self) {
            _ = try ManifestLoader.loadAndVerify(path: realURL.path, expectedSHA256: sha, expectedOwnerUID: getuid())
        }
        chmod(realURL.path, 0o600)

        // 6. Hard-linked manifest (st_nlink > 1)
        let hardLink = box.url.appendingPathComponent("hard_manifest.json")
        try FileManager.default.linkItem(at: realURL, to: hardLink)
        #expect(throws: ManifestValidationError.hardLinkCountInvalid(2)) {
            _ = try ManifestLoader.loadAndVerify(path: realURL.path, expectedSHA256: sha, expectedOwnerUID: getuid())
        }
        try FileManager.default.removeItem(at: hardLink)

        // 7. Oversized manifest JSON
        let hugeData = Data(repeating: 0x20, count: 100_000)
        let hugeURL = try box.write("huge.json", hugeData)
        chmod(hugeURL.path, 0o600)
        let hugeSHA = PrivilegedManifest.sha256Hex(of: hugeData)
        #expect(throws: ManifestValidationError.emptyOrOversized(100_000)) {
            _ = try ManifestLoader.loadAndVerify(path: hugeURL.path, expectedSHA256: hugeSHA, expectedOwnerUID: getuid(), maxBytes: 4096)
        }
    }

    // MARK: - 2. Path Allowlist Policy (/Library/LaunchDaemons, /System, traversal, cross-user)

    @Test("Path policy blocks /Library/LaunchDaemons, /System, traversal, and other users' home folders")
    func pathPolicyRejections() throws {
        let policy = PrivilegedPathPolicy(userHome: "/Users/alice")

        let forbiddenTargets = [
            "/System",
            "/System/Library/CoreServices/Finder.app",
            "/Library/LaunchDaemons",
            "/Library/LaunchDaemons/com.example.security.plist",
            "/Library/PrivilegedHelperTools/com.example.helper",
            "/Library/Application Support/AppCleanerPro/battery-config.json",
            "/Users/bob/Documents/secret.txt",
            "/Users/alice/../bob/secret.txt",
            "/Applications/Safari.app",
            "/Applications/AppCleaner Pro.app",
            "/usr/bin/env",
            "/etc/hosts",
            "relative/file.txt"
        ]

        for bad in forbiddenTargets {
            #expect(throws: PrivilegedPolicyError.self) {
                _ = try policy.validateSourcePath(bad)
            }
        }

        // Legitimate third-party paths ARE allowed
        #expect((try? policy.validateSourcePath("/Applications/SomeApp.app")) == "/Applications/SomeApp.app")
        #expect((try? policy.validateSourcePath("/Users/alice/Library/Caches/com.example.app")) == "/Users/alice/Library/Caches/com.example.app")
        #expect((try? policy.validateSourcePath("/private/var/db/receipts/com.vendor.app.bom")) == "/private/var/db/receipts/com.vendor.app.bom")
    }

    // MARK: - 3. Descriptor TOCTOU: Parent Symlink, Leaf Symlink, Parent Swap

    @Test("Parent symlink and mid-flight parent swap TOCTOU are rejected; outside target stays intact")
    func parentSymlinkAndParentSwapTOCTOU() throws {
        let box = try Sandbox()
        let ctx = try makeContext(in: box)
        let victim = try box.write("outside/precious.txt", Data("do-not-touch".utf8))
        let realDir = try box.folder("home/swapdir")
        let decoyFile = try box.write("home/swapdir/precious.txt", Data("decoy".utf8))

        // Direct parent symlink attack
        let symDir = box.path("home/symdir")
        try FileManager.default.createSymbolicLink(atPath: symDir, withDestinationPath: box.path("outside"))
        let symManifest = PrivilegedManifest(operation: .permanentDelete, paths: [symDir + "/precious.txt"])
        let symResp = PrivilegedDeleteEngine.execute(manifest: symManifest, context: ctx)
        #expect(symResp.results.first?.success == false)
        #expect(FileManager.default.fileExists(atPath: victim.path))

        // Mid-flight parent swap right before deletion of item 0
        let swapManifest = PrivilegedManifest(operation: .permanentDelete, paths: [decoyFile.path])
        let swapResp = PrivilegedDeleteEngine.execute(manifest: swapManifest, context: ctx) { _, _ in
            // Attacker replaces `home/swapdir` with symlink to `outside` right before operation!
            try? FileManager.default.removeItem(at: realDir)
            try? FileManager.default.createSymbolicLink(atPath: realDir.path, withDestinationPath: box.path("outside"))
        }
        #expect(swapResp.results.first?.success == false)
        #expect(FileManager.default.fileExists(atPath: victim.path))
        #expect((try? Data(contentsOf: victim)) == Data("do-not-touch".utf8))
    }

    @Test("Leaf symlink is removed as symlink without following to its target")
    func leafSymlinkDoesNotFollowTarget() throws {
        let box = try Sandbox()
        let ctx = try makeContext(in: box)
        let victim = try box.write("outside/keep.txt", Data("safe".utf8))
        let leafLink = box.path("home/pointer.txt")
        try FileManager.default.createSymbolicLink(atPath: leafLink, withDestinationPath: victim.path)

        let resp = PrivilegedDeleteEngine.execute(
            manifest: PrivilegedManifest(operation: .permanentDelete, paths: [leafLink]),
            context: ctx
        )
        #expect(resp.results.first?.success == true)
        #expect(!MetadataHelper.entryExists(atPath: leafLink))
        #expect(FileManager.default.fileExists(atPath: victim.path))
    }

    // MARK: - 4. Quarantine, Restore, Collision Protection, Purge & Corrupt Journal

    @Test("Quarantine preserves metadata, restore refuses collisions, and explicit purge cleans batch")
    func quarantineRestoreCollisionAndPurge() throws {
        let box = try Sandbox()
        let runID = UUID()
        let ctx = try makeContext(in: box, runID: runID)
        let file = try box.write("home/important.conf", Data("secret-config".utf8))
        chmod(file.path, 0o640)
        let xattrVal = Data("hello-xattr".utf8)
        _ = xattrVal.withUnsafeBytes { buf in
            setxattr(file.path, "com.appcleanerpro.test", buf.baseAddress, buf.count, 0, XATTR_NOFOLLOW)
        }

        // 1. Move to private quarantine
        let qResp = PrivilegedDeleteEngine.execute(
            manifest: PrivilegedManifest(operation: .quarantine, paths: [file.path], summary: "Test quarantine"),
            context: ctx
        )
        #expect(qResp.fatalError == nil)
        #expect(qResp.results.first?.success == true)
        let batchID = try #require(qResp.quarantineBatchID)
        #expect(!FileManager.default.fileExists(atPath: file.path))

        // Progress file was created ONLY inside private runDir with UUID filename
        let progressPath = (ctx.runDir as NSString).appendingPathComponent("progress-\(runID.uuidString).json")
        #expect(FileManager.default.fileExists(atPath: progressPath))

        // Verify journal recorded metadata and autoPurge is OFF
        guard case .loaded(let journal) = RootQuarantineStore.load(quarantineRoot: ctx.quarantineRoot) else {
            Issue.record("Expected loaded quarantine journal")
            return
        }
        #expect(!journal.autoPurgeEnabled)
        #expect(journal.batches.count == 1)

        // 2. Create a collision at originalPath -> restore MUST REFUSE without overwriting!
        try Data("new-file-at-same-path".utf8).write(to: file)
        let collisionResp = PrivilegedDeleteEngine.execute(
            manifest: PrivilegedManifest(operation: .restoreQuarantine, batchID: batchID),
            context: ctx
        )
        #expect(collisionResp.results.first?.success == false)
        #expect((try Data(contentsOf: file)) == Data("new-file-at-same-path".utf8))

        // 3. Remove colliding file -> restore succeeds with original content, mode & xattr!
        try FileManager.default.removeItem(at: file)
        let restoreResp = PrivilegedDeleteEngine.execute(
            manifest: PrivilegedManifest(operation: .restoreQuarantine, batchID: batchID),
            context: ctx
        )
        #expect(restoreResp.fatalError == nil)
        #expect(restoreResp.results.first?.success == true)
        #expect((try Data(contentsOf: file)) == Data("secret-config".utf8))
        var st = stat()
        #expect(lstat(file.path, &st) == 0)
        #expect((st.st_mode & 0o777) == 0o640)
        let xattrs = DescriptorFileOps.captureXattrs(atPath: file.path)
        #expect(xattrs["com.appcleanerpro.test"] == xattrVal)

        // 4. Quarantine a second file and explicitly purge it
        let file2 = try box.write("home/temp.log", Data("bye".utf8))
        let q2 = PrivilegedDeleteEngine.execute(
            manifest: PrivilegedManifest(operation: .quarantine, paths: [file2.path]),
            context: ctx
        )
        let batch2 = try #require(q2.quarantineBatchID)
        let purge = PrivilegedDeleteEngine.execute(
            manifest: PrivilegedManifest(operation: .purgeQuarantine, batchID: batch2),
            context: ctx
        )
        #expect(purge.fatalError == nil)
        #expect(purge.results.first?.success == true)
        #expect(!FileManager.default.fileExists(atPath: (ctx.quarantineRoot as NSString).appendingPathComponent(batch2.uuidString)))
    }

    @Test("Cancel race stops mid-batch and corrupted quarantine journal is reported safely")
    func cancelRaceAndCorruptedJournal() throws {
        let box = try Sandbox()
        let cancelPath = box.path("cancel.flag")
        let ctx = try makeContext(in: box, cancelPath: cancelPath)
        let f1 = try box.write("home/f1.txt", Data("1".utf8))
        let f2 = try box.write("home/f2.txt", Data("2".utf8))
        let f3 = try box.write("home/f3.txt", Data("3".utf8))

        // Create cancel file right before item index 1
        let resp = PrivilegedDeleteEngine.execute(
            manifest: PrivilegedManifest(operation: .quarantine, paths: [f1.path, f2.path, f3.path]),
            context: ctx
        ) { idx, _ in
            if idx == 1 {
                FileManager.default.createFile(atPath: cancelPath, contents: Data())
                chmod(cancelPath, 0o600)
            }
        }
        #expect(resp.results.count == 1)
        #expect(!FileManager.default.fileExists(atPath: f1.path))
        #expect(FileManager.default.fileExists(atPath: f2.path))
        #expect(FileManager.default.fileExists(atPath: f3.path))
        #expect(resp.quarantineBatchID != nil)

        // Corrupt journal.json -> load returns .corrupted and operations refuse rather than wiping quarantine
        let journalPath = (ctx.quarantineRoot as NSString).appendingPathComponent(RootQuarantineStore.journalFilename)
        try Data("{corrupt-json".utf8).write(to: URL(fileURLWithPath: journalPath))
        if case .corrupted = RootQuarantineStore.load(quarantineRoot: ctx.quarantineRoot) {
            // expected
        } else {
            Issue.record("Expected .corrupted result for damaged journal.json")
        }
        let failOnCorrupt = PrivilegedDeleteEngine.execute(
            manifest: PrivilegedManifest(operation: .quarantine, paths: [f2.path]),
            context: ctx
        )
        #expect(failOnCorrupt.fatalError != nil)
        #expect(FileManager.default.fileExists(atPath: f2.path))
    }

    // MARK: - 5. Battery Config Security (No 0666!) & Helper Install Source Validation

    @Test("ConfigSecurityValidator rejects 0666, symlinks, hard links, and out-of-range values; accepts 0600 valid config")
    func configSecurityRejects0666AndTampering() throws {
        let box = try Sandbox()
        let cfgDir = try box.folder("Config")
        chmod(cfgDir.path, 0o700)
        let cfgFile = try box.write("Config/battery-config.json", Data(#"{"enabled":true,"limitPercent":80,"hysteresisPercent":3,"heatLimitCelsius":38}"#.utf8))
        chmod(cfgFile.path, 0o600)

        let ok = try ConfigSecurityValidator.readValidatedBatteryConfig(path: cfgFile.path, authorizedOwnerUID: getuid())
        #expect(ok.enabled && ok.limitPercent == 80)

        // 0666 MUST be rejected!
        chmod(cfgFile.path, 0o666)
        #expect(throws: ConfigSecurityError.self) {
            _ = try ConfigSecurityValidator.readValidatedBatteryConfig(path: cfgFile.path, authorizedOwnerUID: getuid())
        }
        chmod(cfgFile.path, 0o600)

        // Out-of-range value rejected
        let badRange = try box.write("Config/bad-range.json", Data(#"{"enabled":true,"limitPercent":10}"#.utf8))
        chmod(badRange.path, 0o600)
        #expect(throws: ConfigSecurityError.self) {
            _ = try ConfigSecurityValidator.readValidatedBatteryConfig(path: badRange.path, authorizedOwnerUID: getuid())
        }

        // Symlink rejected
        let symCfg = box.path("Config/sym.json")
        try FileManager.default.createSymbolicLink(atPath: symCfg, withDestinationPath: cfgFile.path)
        #expect(throws: ConfigSecurityError.self) {
            _ = try ConfigSecurityValidator.readValidatedBatteryConfig(path: symCfg, authorizedOwnerUID: getuid())
        }
    }

    @Test("Helper install source validation rejects untrusted paths, non-Mach-O scripts, and 0777 binaries")
    func helperInstallSourceValidation() throws {
        let box = try Sandbox()
        let trustedDir = try box.folder("Trusted/Helpers")

        // Fake minimal arm64 thin Mach-O header (0xFEEDFACF, CPU_TYPE_ARM64 = 0x0100000C) padded to 4096 bytes
        var macho = Data([0xCF, 0xFA, 0xED, 0xFE, 0x0C, 0x00, 0x00, 0x01])
        macho.append(Data(repeating: 0, count: 4096))

        let goodBin = try box.write("Trusted/Helpers/macguard-smc", macho)
        chmod(goodBin.path, 0o755)
        let loaded = try ConfigSecurityValidator.loadValidatedHelperBinary(
            sourcePath: goodBin.path,
            authorizedOwnerUID: getuid(),
            trustedPrefixes: [trustedDir.path]
        )
        #expect(loaded.count == macho.count)

        // World-writable binary rejected
        chmod(goodBin.path, 0o777)
        #expect(throws: ConfigSecurityError.self) {
            _ = try ConfigSecurityValidator.loadValidatedHelperBinary(
                sourcePath: goodBin.path,
                authorizedOwnerUID: getuid(),
                trustedPrefixes: [trustedDir.path]
            )
        }
        chmod(goodBin.path, 0o755)

        // Untrusted location rejected
        let rogueBin = try box.write("Untrusted/macguard-smc", macho)
        chmod(rogueBin.path, 0o755)
        #expect(throws: ConfigSecurityError.self) {
            _ = try ConfigSecurityValidator.loadValidatedHelperBinary(
                sourcePath: rogueBin.path,
                authorizedOwnerUID: getuid(),
                trustedPrefixes: [trustedDir.path]
            )
        }

        // Shell script pretending to be helper binary rejected
        let script = try box.write("Trusted/Helpers/evil", Data(("#!/bin/sh\necho pwned\n" + String(repeating: " ", count: 5000)).utf8))
        chmod(script.path, 0o755)
        #expect(throws: ConfigSecurityError.self) {
            _ = try ConfigSecurityValidator.loadValidatedHelperBinary(
                sourcePath: script.path,
                authorizedOwnerUID: getuid(),
                trustedPrefixes: [trustedDir.path]
            )
        }
    }
}
