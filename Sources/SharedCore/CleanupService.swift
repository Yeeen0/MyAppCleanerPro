import Foundation
import AppKit
import Darwin

public struct TrashedFileRecord: Codable, Equatable, Sendable {
    public let originalURL: URL
    public let trashedURL: URL
    public let sizeBytes: Int64

    public init(originalURL: URL, trashedURL: URL, sizeBytes: Int64) {
        self.originalURL = originalURL
        self.trashedURL = trashedURL
        self.sizeBytes = sizeBytes
    }
}

public struct TrashBatch: Identifiable, Sendable {
    public let id: UUID
    public let date: Date
    public let summary: String
    public let records: [TrashedFileRecord]

    public var totalBytes: Int64 {
        records.reduce(0) { $0 + $1.sizeBytes }
    }

    public init(id: UUID = UUID(), date: Date = Date(), summary: String, records: [TrashedFileRecord]) {
        self.id = id
        self.date = date
        self.summary = summary
        self.records = records
    }
}

public struct TrashOutcome: Sendable {
    public let movedURLs: [URL]
    public let absentURLs: [URL]
    public let needsElevation: [(url: URL, sizeBytes: Int64)]
    public let failed: [(url: URL, reason: String)]
    public let freedBytes: Int64
    public let batch: TrashBatch?
    public let benignStubURLs: [URL]
    public let benignStubBytes: Int64
    public let needsFDA: Bool

    public init(
        movedURLs: [URL],
        absentURLs: [URL] = [],
        needsElevation: [(url: URL, sizeBytes: Int64)],
        failed: [(url: URL, reason: String)],
        freedBytes: Int64,
        batch: TrashBatch?,
        benignStubURLs: [URL] = [],
        benignStubBytes: Int64 = 0,
        needsFDA: Bool = false
    ) {
        self.movedURLs = movedURLs
        self.absentURLs = absentURLs
        self.needsElevation = needsElevation
        self.failed = failed
        self.freedBytes = freedBytes
        self.batch = batch
        self.benignStubURLs = benignStubURLs
        self.benignStubBytes = benignStubBytes
        self.needsFDA = needsFDA
    }

    func with(batch: TrashBatch?) -> TrashOutcome {
        TrashOutcome(
            movedURLs: movedURLs, absentURLs: absentURLs, needsElevation: needsElevation, failed: failed, freedBytes: freedBytes,
            batch: batch, benignStubURLs: benignStubURLs, benignStubBytes: benignStubBytes, needsFDA: needsFDA
        )
    }
}

public struct UndoOutcome: Sendable {
    public let restoredCount: Int
    public let restoredBytes: Int64
    public let failed: [(url: URL, reason: String)]
    public let restoredURLs: [URL]

    public init(restoredCount: Int, restoredBytes: Int64, failed: [(url: URL, reason: String)], restoredURLs: [URL]) {
        self.restoredCount = restoredCount
        self.restoredBytes = restoredBytes
        self.failed = failed
        self.restoredURLs = restoredURLs
    }
}

public struct PrivilegedDeleteRequest: Codable, Sendable {
    public let paths: [String]
    public let mode: String // "trash" or "shred"
    public let trashDir: String
    public let uid: UInt32
    public let gid: UInt32
    public let quitRunningApps: Bool

    public init(
        paths: [String],
        mode: String,
        trashDir: String,
        uid: UInt32,
        gid: UInt32,
        quitRunningApps: Bool = true
    ) {
        self.paths = paths
        self.mode = mode
        self.trashDir = trashDir
        self.uid = uid
        self.gid = gid
        self.quitRunningApps = quitRunningApps
    }
}

/// Mutually exclusive per-target execution outcome (`#17`).
public enum TargetOutcomeKind: String, Codable, Equatable, Sendable {
    case trashed
    case quarantined
    case permanentlyDeleted
    case absent
    case skipped
    case failed
    case pending
}

public struct PrivilegedDeleteItemResult: Codable, Sendable {
    public let originalPath: String
    public let trashedPath: String?
    public let success: Bool
    public let error: String?
    public let sizeBytes: Int64
    public let outcome: TargetOutcomeKind

    public init(
        originalPath: String,
        trashedPath: String?,
        success: Bool,
        error: String?,
        sizeBytes: Int64,
        outcome: TargetOutcomeKind? = nil
    ) {
        self.originalPath = originalPath
        self.trashedPath = trashedPath
        self.success = success
        self.error = error
        self.sizeBytes = sizeBytes
        if let outcome {
            self.outcome = outcome
        } else if success {
            self.outcome = trashedPath != nil ? .quarantined : .permanentlyDeleted
        } else {
            self.outcome = .failed
        }
    }

    private enum CodingKeys: String, CodingKey {
        case originalPath, trashedPath, success, error, sizeBytes, outcome
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        originalPath = try c.decode(String.self, forKey: .originalPath)
        trashedPath = try c.decodeIfPresent(String.self, forKey: .trashedPath)
        success = try c.decode(Bool.self, forKey: .success)
        error = try c.decodeIfPresent(String.self, forKey: .error)
        sizeBytes = try c.decode(Int64.self, forKey: .sizeBytes)
        if let decoded = try c.decodeIfPresent(TargetOutcomeKind.self, forKey: .outcome) {
            outcome = decoded
        } else if success {
            outcome = trashedPath != nil ? .quarantined : .permanentlyDeleted
        } else {
            outcome = .failed
        }
    }
}

public struct PrivilegedDeleteResponse: Codable, Sendable {
    public let results: [PrivilegedDeleteItemResult]
    public let fatalError: String?
    public let quarantineBatchID: UUID?

    public init(results: [PrivilegedDeleteItemResult], fatalError: String? = nil, quarantineBatchID: UUID? = nil) {
        self.results = results
        self.fatalError = fatalError
        self.quarantineBatchID = quarantineBatchID
    }

    private enum CodingKeys: String, CodingKey {
        case results, fatalError, quarantineBatchID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        results = try c.decode([PrivilegedDeleteItemResult].self, forKey: .results)
        fatalError = try c.decodeIfPresent(String.self, forKey: .fatalError)
        quarantineBatchID = try c.decodeIfPresent(UUID.self, forKey: .quarantineBatchID)
    }
}

public struct PrivilegedDeleteProgress: Codable, Equatable, Sendable {
    public let currentIndex: Int
    public let totalCount: Int
    public let currentItemName: String
    public let phase: String
    public let completedBytes: Int64
    public let totalBytes: Int64
    public let fraction: Double

    public init(
        currentIndex: Int,
        totalCount: Int,
        currentItemName: String,
        phase: String,
        completedBytes: Int64,
        totalBytes: Int64,
        fraction: Double
    ) {
        self.currentIndex = currentIndex
        self.totalCount = totalCount
        self.currentItemName = currentItemName
        self.phase = phase
        self.completedBytes = completedBytes
        self.totalBytes = totalBytes
        self.fraction = min(1.0, max(0.0, fraction))
    }
}

public enum SoundPlayer {
    public static func playTrashSound(enabled: Bool = true) {
        guard enabled else { return }
        let paths = [
            "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/dock/drag to trash.aif",
            "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/finder/move to trash.aif"
        ]
        for p in paths {
            if let s = NSSound(contentsOfFile: p, byReference: true) {
                s.play()
                return
            }
        }
        NSSound(named: NSSound.Name("Tink"))?.play()
    }

    public static func playRestoreSound(enabled: Bool = true) {
        guard enabled else { return }
        NSSound(named: NSSound.Name("Glass"))?.play()
    }
}

public enum CleanupService {
    /// Drops redundant child paths whenever their parent directory is also in the list.
    public static func deduplicateParentChildPaths(
        _ items: [(url: URL, sizeBytes: Int64, isProtected: Bool)]
    ) -> [(url: URL, sizeBytes: Int64, isProtected: Bool)] {
        let sorted = items.sorted { $0.url.standardizedFileURL.path.count < $1.url.standardizedFileURL.path.count }
        var kept: [(url: URL, sizeBytes: Int64, isProtected: Bool)] = []
        var keptPrefixes: [String] = []
        for item in sorted {
            let std = item.url.standardizedFileURL.path
            let isChildOfKept = keptPrefixes.contains { std == $0 || std.hasPrefix($0 + "/") }
            if !isChildOfKept {
                kept.append(item)
                keptPrefixes.append(std)
            }
        }
        return kept
    }

    /// Gracefully asks matching running apps to quit (`terminate()`) and waits up to `waitTimeout`.
    /// NEVER blindly calls `forceTerminate()` so unsaved user work is never lost.
    /// Returns the standardized bundle paths of apps that refused to terminate cleanly.
    @discardableResult
    public static func terminateRunningApps(for urls: [URL], waitTimeout: TimeInterval = 4.0) -> [String] {
        let targets = urls.map { $0.standardizedFileURL.path }
        let running = NSWorkspace.shared.runningApplications.filter { app in
            guard let bPath = app.bundleURL?.standardizedFileURL.path else { return false }
            return targets.contains { bPath == $0 || bPath.hasPrefix($0 + "/") }
        }
        for app in running {
            app.terminate()
        }
        if !running.isEmpty {
            let deadline = Date().addingTimeInterval(max(0.2, waitTimeout))
            while Date() < deadline && running.contains(where: { !$0.isTerminated }) {
                Thread.sleep(forTimeInterval: 0.1)
            }
        }
        let stillRunning = Set(running.filter { !$0.isTerminated }.compactMap { $0.bundleURL?.standardizedFileURL.path })
        return Array(stillRunning).sorted()
    }

    /// Explicit force-termination called ONLY when the user consciously presses a Force Quit confirmation button.
    public static func forceTerminateRunningApps(for urls: [URL]) {
        let targets = urls.map { $0.standardizedFileURL.path }
        let running = NSWorkspace.shared.runningApplications.filter { app in
            guard let bPath = app.bundleURL?.standardizedFileURL.path else { return false }
            return targets.contains { bPath == $0 || bPath.hasPrefix($0 + "/") }
        }
        for app in running where !app.isTerminated {
            app.forceTerminate()
        }
    }

    /// Returns true if an app bundle at `bundleURL` is currently running.
    public static func isAppRunning(at bundleURL: URL) -> Bool {
        let target = bundleURL.standardizedFileURL.path
        return NSWorkspace.shared.runningApplications.contains { app in
            app.bundleURL?.standardizedFileURL.path == target && !app.isTerminated
        }
    }

    /// Returns true if `url` is a macOS Managed Sandbox Container (or Group Container).
    public static func isManagedSandboxContainer(_ url: URL) -> Bool {
        let fm = FileManager.default
        let std = url.standardizedFileURL
        let parentPath = std.deletingLastPathComponent().path
        let home = fm.homeDirectoryForCurrentUser.standardizedFileURL.path
        let containersRoot = home + "/Library/Containers"
        let groupContainersRoot = home + "/Library/Group Containers"
        if parentPath == containersRoot || parentPath == groupContainersRoot {
            return true
        }
        let meta = std.appendingPathComponent(".com.apple.containermanagerd.metadata.plist").path
        return fm.fileExists(atPath: meta)
    }

    private static func releaseExtensionHoldIfNeeded(for url: URL) {
        let bundleID = url.lastPathComponent
        guard !bundleID.isEmpty, bundleID.contains(".") else { return }
        ProcessRunner.run("/usr/bin/pluginkit", ["-e", "ignore", "-i", bundleID], timeout: 2)
    }

    private struct SandboxFallbackResult {
        let freedBytes: Int64
        let remainingBytes: Int64
        let needsFDA: Bool
        let isBenignStub: Bool
        let message: String
    }

    /// Read-only diagnosis for a protected sandbox container during Trash mode:
    /// NEVER calls `removeItem` on any child.
    private static func diagnoseProtectedSandboxContainer(at url: URL, originalSize: Int64) -> SandboxFallbackResult {
        let measured = MetadataHelper.fastDirectorySizeIncludingHidden(at: url)
        let remaining = measured > 0 ? measured : originalSize

        if !hasFullDiskAccess() {
            return SandboxFallbackResult(
                freedBytes: 0,
                remainingBytes: remaining,
                needsFDA: true,
                isBenignStub: false,
                message: "Защита песочницы macOS (Containers) — выдайте AppCleaner Pro «Доступ к диску» (Full Disk Access) в Настройках macOS."
            )
        }
        return SandboxFallbackResult(
            freedBytes: 0,
            remainingBytes: remaining,
            needsFDA: false,
            isBenignStub: false,
            message: "Контейнер защищён TCC / containermanagerd и пропущен в режиме Корзины (безвозвратное удаление запрещено в режиме Корзины)."
        )
    }

    private static func handleProtectedSandboxContainer(at url: URL, originalSize: Int64) -> SandboxFallbackResult {
        let fm = FileManager.default
        var freed: Int64 = 0
        let subDirs = [
            url.appendingPathComponent("Data/Library/Caches"),
            url.appendingPathComponent("Data/tmp")
        ]
        for sub in subDirs {
            guard let children = try? fm.contentsOfDirectory(at: sub, includingPropertiesForKeys: nil) else { continue }
            for child in children {
                let sz = MetadataHelper.fastDirectorySizeIncludingHidden(at: child)
                if (try? fm.removeItem(at: child)) != nil {
                    freed += sz
                }
            }
        }
        let measured = MetadataHelper.fastDirectorySizeIncludingHidden(at: url)
        let remaining = measured > 0 ? measured : max(0, originalSize - freed)

        if !hasFullDiskAccess() {
            return SandboxFallbackResult(
                freedBytes: freed,
                remainingBytes: remaining,
                needsFDA: true,
                isBenignStub: false,
                message: "Защита песочницы macOS (Containers) — выдайте AppCleaner Pro «Доступ к диску» (Full Disk Access) в Настройках macOS."
            )
        }
        if remaining <= 1_048_576 {
            return SandboxFallbackResult(
                freedBytes: freed,
                remainingBytes: remaining,
                needsFDA: false,
                isBenignStub: true,
                message: "Системная заглушка контейнера (containermanagerd, \(RUFormat.bytes(remaining))) — macOS очистит после перезагрузки."
            )
        }
        return SandboxFallbackResult(
            freedBytes: freed,
            remainingBytes: remaining,
            needsFDA: false,
            isBenignStub: false,
            message: "Защищено системным менеджером контейнеров macOS (TCC / containermanagerd). Перезагрузите Mac и повторите попытку."
        )
    }

    public static func isPermissionError(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain && (ns.code == NSFileWriteNoPermissionError || ns.code == NSFileReadNoPermissionError || ns.code == 513 || ns.code == 257) {
            return true
        }
        if ns.domain == NSPOSIXErrorDomain && (ns.code == Int(EACCES) || ns.code == Int(EPERM)) {
            return true
        }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? Error {
            return isPermissionError(underlying)
        }
        let msg = error.localizedDescription.lowercased()
        return msg.contains("нет прав доступа") || msg.contains("permission denied") || msg.contains("don’t have permission")
    }

    public static func moveToTrash(
        items: [(url: URL, sizeBytes: Int64, isProtected: Bool)],
        summaryTitle: String,
        recordHistory: Bool = true,
        playSound: Bool = false,
        quitRunning: Bool = false,
        expectedIdentities: [String: TargetFileIdentity] = [:],
        isCancelled: (() -> Bool)? = nil
    ) -> TrashOutcome {
        var records: [TrashedFileRecord] = []
        let outcome = removeItems(
            items,
            isPermanent: false,
            quitRunning: quitRunning,
            expectedIdentities: expectedIdentities,
            isCancelled: isCancelled
        ) { item in
            var resulting: NSURL?
            try FileManager.default.trashItem(at: item.url, resultingItemURL: &resulting)
            if let trashedURL = resulting as URL? {
                records.append(TrashedFileRecord(originalURL: item.url, trashedURL: trashedURL, sizeBytes: item.sizeBytes))
            }
        }

        if recordHistory && !outcome.movedURLs.isEmpty && outcome.needsElevation.isEmpty {
            appendHistory(CleanupHistoryEntry(
                itemCount: outcome.movedURLs.count,
                freedBytes: outcome.freedBytes,
                summary: summaryTitle,
                actionKind: .movedToTrash,
                volumeDeltaBytes: nil
            ))
        }
        if playSound && !outcome.movedURLs.isEmpty && outcome.needsElevation.isEmpty {
            SoundPlayer.playTrashSound(enabled: true)
        }
        return outcome.with(batch: records.isEmpty ? nil : TrashBatch(summary: summaryTitle, records: records))
    }

    /// Permanently removes items inside the AppCleaner Pro process first so it inherits Full Disk Access
    /// for TCC-protected user containers. Only root-owned paths are returned in `needsElevation`.
    public static func shredLocally(
        items: [(url: URL, sizeBytes: Int64, isProtected: Bool)],
        quitRunning: Bool = true,
        expectedIdentities: [String: TargetFileIdentity] = [:],
        isCancelled: (() -> Bool)? = nil
    ) -> TrashOutcome {
        removeItems(
            items,
            isPermanent: true,
            quitRunning: quitRunning,
            expectedIdentities: expectedIdentities,
            isCancelled: isCancelled
        ) { item in
            try FileManager.default.removeItem(at: item.url)
        }
    }

    /// Shared pipeline of both deletion modes: safety checks first, then `remove`, then the TCC and root fallbacks.
    private static func removeItems(
        _ rawItems: [(url: URL, sizeBytes: Int64, isProtected: Bool)],
        isPermanent: Bool,
        quitRunning: Bool,
        expectedIdentities: [String: TargetFileIdentity],
        isCancelled: (() -> Bool)?,
        remove: ((url: URL, sizeBytes: Int64, isProtected: Bool)) throws -> Void
    ) -> TrashOutcome {
        let items = deduplicateParentChildPaths(rawItems)
        var removed: [URL] = []
        var absent: [URL] = []
        var needsElevation: [(URL, Int64)] = []
        var failed: [(URL, String)] = []
        var benignStubURLs: [URL] = []
        var benignStubBytes: Int64 = 0
        var needsFDA = false
        var freed: Int64 = 0

        var refusedToQuit = Set<String>()
        if quitRunning {
            let safeURLs = items.filter { !$0.isProtected && !VerdictEngine.isHardCriticalPath($0.url.path) }.map(\.url)
            refusedToQuit = Set(terminateRunningApps(for: safeURLs))
        }

        // Re-check live running apps immediately prior to execution to catch apps that relaunched (`#02`).
        let liveRunningPaths = Set(NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }.compactMap { $0.bundleURL?.standardizedFileURL.path })
        let blockedRunningApps = refusedToQuit.union(items.map { $0.url.standardizedFileURL.path }.filter { liveRunningPaths.contains($0) })

        // If any targeted `.app` in this group refused to quit or relaunched, block the ENTIRE group
        // so related data/containers are NEVER deleted while the app stays open (`#02`).
        if !blockedRunningApps.isEmpty {
            let appNames = blockedRunningApps.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent }.sorted().joined(separator: ", ")
            let msg = quitRunning
                ? "Приложение «\(appNames)» не закрылось автоматически (возможно, есть несохранённые данные). Вся группа удаления остановлена — закройте программу вручную и повторите."
                : "Приложение «\(appNames)» сейчас запущено. Вся группа удаления остановлена — закройте программу вручную и повторите."
            for item in items {
                failed.append((item.url, msg))
            }
            return TrashOutcome(
                movedURLs: [], needsElevation: [], failed: failed,
                freedBytes: 0, batch: nil, benignStubURLs: [], benignStubBytes: 0, needsFDA: false
            )
        }

        for item in items {
            if isCancelled?() == true { break }
            let stdPath = item.url.standardizedFileURL.path
            if item.isProtected || VerdictEngine.isHardCriticalPath(stdPath) {
                failed.append((item.url, "Защищённый системный файл — удаление заблокировано."))
                continue
            }
            // Reject paths passing through an unexpected ancestor symlink (`#07`/`#08`).
            let resolved = FileHierarchyResolver.resolve(stdPath)
            if resolved.hasSymlinkInAncestors {
                failed.append((item.url, "Путь проходит через символическую ссылку в родительском каталоге — удаление отклонено."))
                continue
            }
            // Not `fileExists`: it follows links, so a leftover symlink to a removed app was silently skipped.
            var liveStat = stat()
            guard lstat(stdPath, &liveStat) == 0 else {
                absent.append(item.url)
                continue
            }
            // Verify captured preview object identity (`dev`, `ino`, `modeType`) before removing (`#08`).
            if let expected = expectedIdentities[stdPath], !expected.matches(liveStat) {
                failed.append((item.url, "Объект изменился после предпросмотра (подмена или обновление файла) — удаление отменено."))
                continue
            }
            // Also check immediately before touching a `.app` if it was launched mid-batch.
            if stdPath.lowercased().hasSuffix(".app"), isAppRunning(at: item.url) {
                failed.append((item.url, "Приложение было запущено снова во время операции — удаление остановлено."))
                continue
            }

            let isContainer = isManagedSandboxContainer(item.url)

            do {
                try remove(item)
                if isContainer {
                    releaseExtensionHoldIfNeeded(for: item.url)
                }
                removed.append(item.url)
                freed += item.sizeBytes
                DirectorySizeCache.shared.invalidate(path: stdPath)
            } catch {
                guard isPermissionError(error) else {
                    failed.append((item.url, error.localizedDescription))
                    continue
                }
                guard isContainer else {
                    needsElevation.append((item.url, item.sizeBytes))
                    continue
                }
                // Trash mode NEVER calls permanent removeItem; only permanent mode may clear inner cache/tmp.
                let fallback = isPermanent
                    ? handleProtectedSandboxContainer(at: item.url, originalSize: item.sizeBytes)
                    : diagnoseProtectedSandboxContainer(at: item.url, originalSize: item.sizeBytes)
                freed += fallback.freedBytes
                if fallback.needsFDA {
                    needsFDA = true
                    failed.append((item.url, fallback.message))
                } else if fallback.isBenignStub {
                    benignStubURLs.append(item.url)
                    benignStubBytes += fallback.remainingBytes
                } else {
                    failed.append((item.url, fallback.message))
                }
            }
        }

        return TrashOutcome(
            movedURLs: removed,
            absentURLs: absent,
            needsElevation: needsElevation,
            failed: failed,
            freedBytes: freed,
            batch: nil,
            benignStubURLs: benignStubURLs,
            benignStubBytes: benignStubBytes,
            needsFDA: needsFDA
        )
    }

    /// Runs `macguard-smc` privileged operation as root via ONE macOS admin password prompt.
    ///
    /// Security invariants:
    /// - Manifest is written with mode `0600` and its SHA-256 is computed BEFORE the password prompt and passed via CLI.
    /// - Root helper NEVER writes or chmods caller-supplied paths: final JSON is read from `osascript` stdout (owned by the
    ///   unprivileged app process), and live progress is polled from the root-owned private `AppPaths.runDir/progress-<uuid>.json`.
    /// - Cancel file is strictly read-only on the helper side (`O_NOFOLLOW` + owner UID check).
    public static func runPrivilegedOperation(
        helperPath: String,
        manifest: PrivilegedManifest,
        isCancelled: (@Sendable () -> Bool)? = nil,
        onProgress: (@Sendable (PrivilegedDeleteProgress) -> Void)? = nil
    ) -> PrivilegedDeleteResponse {
        let runID = UUID()
        let uuid = runID.uuidString
        let tmpDir = FileManager.default.temporaryDirectory
        let manifestURL = tmpDir.appendingPathComponent("acpro_manifest_\(uuid).json")
        let outURL = tmpDir.appendingPathComponent("acpro_stdout_\(uuid).json")
        let errURL = tmpDir.appendingPathComponent("acpro_err_\(uuid).log")
        let cancelURL = tmpDir.appendingPathComponent("acpro_cancel_\(uuid)")
        let progressURL = URL(fileURLWithPath: AppPaths.runDir).appendingPathComponent("progress-\(uuid).json")
        var cancelSent = false
        defer {
            if !cancelSent { try? FileManager.default.removeItem(at: cancelURL) }
            try? FileManager.default.removeItem(at: manifestURL)
            try? FileManager.default.removeItem(at: outURL)
            try? FileManager.default.removeItem(at: errURL)
        }

        let manifestSHA256: String
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(manifest)
            try data.write(to: manifestURL, options: .atomic)
            chmod(manifestURL.path, 0o600)
            manifestSHA256 = PrivilegedManifest.sha256Hex(of: data)
            try Data().write(to: outURL)
            chmod(outURL.path, 0o600)
            try Data().write(to: errURL)
            chmod(errURL.path, 0o600)
        } catch {
            return PrivilegedDeleteResponse(results: [], fatalError: "Не удалось создать манифест операции: \(error.localizedDescription)")
        }

        let arguments = [
            "force-delete",
            "--manifest", manifestURL.path,
            "--manifest-sha256", manifestSHA256,
            "--run-id", uuid,
            "--cancel-file", cancelURL.path
        ]
        // Security invariant (#01): NEVER execute a user-writable bundle/sibling copy directly as root.
        // Either run an already-verified root-owned copy (`uid == 0`, full ancestor chain verified),
        // OR stage a SHA-256-verified one-shot copy into root-owned storage before executing.
        let shellCmd: String
        if AdminCommandPolicy.verifyRootOwnedExecutable(atPath: helperPath) {
            shellCmd = ([helperPath] + arguments).map(ProcessRunner.shellQuote).joined(separator: " ")
        } else {
            guard let helperSHA = try? AdminCommandPolicy.sha256Hex(ofFileAtPath: helperPath),
                  let staged = AdminCommandPolicy.stagedOneShotShellScript(
                      sourcePath: helperPath,
                      expectedSHA256: helperSHA,
                      arguments: arguments
                  ) else {
                return PrivilegedDeleteResponse(
                    results: [],
                    fatalError: "Не удалось проверить контрольную сумму SHA-256 helper-модуля macguard-smc."
                )
            }
            shellCmd = staged
        }
        let script = ProcessRunner.administratorScript(for: shellCmd)

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", script]
        // Output files are owned and written by the UNPRIVILEGED osascript process, never by root.
        let outHandle = try? FileHandle(forWritingTo: outURL)
        let errHandle = try? FileHandle(forWritingTo: errURL)
        p.standardOutput = outHandle ?? FileHandle.nullDevice
        p.standardError = errHandle ?? FileHandle.nullDevice

        do {
            try p.run()
        } catch {
            try? outHandle?.close()
            try? errHandle?.close()
            return PrivilegedDeleteResponse(results: [], fatalError: error.localizedDescription)
        }

        var lastProgressData = Data()
        while p.isRunning {
            Thread.sleep(forTimeInterval: 0.15)
            if !cancelSent, isCancelled?() == true {
                cancelSent = true
                _ = FileManager.default.createFile(atPath: cancelURL.path, contents: Data())
                chmod(cancelURL.path, 0o600)
                if lastProgressData.isEmpty { p.terminate() }
            }
            if let data = try? Data(contentsOf: progressURL), !data.isEmpty, data != lastProgressData {
                lastProgressData = data
                if let prog = try? JSONDecoder().decode(PrivilegedDeleteProgress.self, from: data) {
                    onProgress?(prog)
                }
            }
        }
        p.waitUntilExit()
        try? outHandle?.close()
        try? errHandle?.close()

        if let data = try? Data(contentsOf: progressURL),
           let prog = try? JSONDecoder().decode(PrivilegedDeleteProgress.self, from: data) {
            onProgress?(prog)
        }

        if p.terminationStatus != 0 {
            let errText = ((try? String(contentsOf: errURL, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if p.terminationReason == .uncaughtSignal {
                return PrivilegedDeleteResponse(results: [], fatalError: "Удаление остановлено пользователем.")
            }
            if errText.contains("-128") || errText.lowercased().contains("canceled") || errText.lowercased().contains("отмен") {
                return PrivilegedDeleteResponse(results: [], fatalError: "Ввод пароля администратора отменён.")
            }
            // Helper may have printed structured JSON error on stdout before exiting non-zero.
            if let outData = try? Data(contentsOf: outURL),
               let decoded = try? JSONDecoder().decode(PrivilegedDeleteResponse.self, from: outData) {
                return decoded
            }
            return PrivilegedDeleteResponse(results: [], fatalError: errText.isEmpty ? "Ошибка запуска с правами администратора." : errText)
        }

        if let outData = try? Data(contentsOf: outURL),
           let decoded = try? JSONDecoder().decode(PrivilegedDeleteResponse.self, from: outData) {
            return decoded
        }
        return PrivilegedDeleteResponse(results: [], fatalError: "Не удалось прочитать результат привилегированной операции.")
    }

    /// Backwards-compatible wrapper translating legacy `PrivilegedDeleteRequest` into a hardened `PrivilegedManifest`.
    public static func runPrivilegedDelete(
        helperPath: String,
        request: PrivilegedDeleteRequest,
        isCancelled: (@Sendable () -> Bool)? = nil,
        onProgress: (@Sendable (PrivilegedDeleteProgress) -> Void)? = nil
    ) -> PrivilegedDeleteResponse {
        let op: PrivilegedOperationKind = request.mode == "shred" ? .permanentDelete : .quarantine
        let manifest = PrivilegedManifest(
            operation: op,
            paths: request.paths,
            summary: op == .permanentDelete ? "Удаление навсегда" : "Системный карантин",
            quitRunningApps: request.quitRunningApps
        )
        return runPrivilegedOperation(
            helperPath: helperPath,
            manifest: manifest,
            isCancelled: isCancelled,
            onProgress: onProgress
        )
    }

    public static func undoBatch(_ batch: TrashBatch, playSound: Bool = false) -> UndoOutcome {
        let fm = FileManager.default
        var restored = 0
        var restoredURLs: [URL] = []
        var bytes: Int64 = 0
        var failed: [(URL, String)] = []

        for rec in batch.records {
            guard MetadataHelper.entryExists(atPath: rec.trashedURL.path) else {
                failed.append((rec.originalURL, "Файл уже удалён из Корзины."))
                continue
            }
            if MetadataHelper.entryExists(atPath: rec.originalURL.path) {
                failed.append((rec.originalURL, "На исходном месте уже существует файл."))
                continue
            }
            do {
                let parent = rec.originalURL.deletingLastPathComponent()
                try fm.createDirectory(at: parent, withIntermediateDirectories: true)
                try fm.moveItem(at: rec.trashedURL, to: rec.originalURL)
                restored += 1
                restoredURLs.append(rec.originalURL)
                bytes += rec.sizeBytes
            } catch {
                failed.append((rec.originalURL, error.localizedDescription))
            }
        }

        if playSound && restored > 0 {
            SoundPlayer.playRestoreSound(enabled: true)
        }
        return UndoOutcome(restoredCount: restored, restoredBytes: bytes, failed: failed, restoredURLs: restoredURLs)
    }

    public static func loadHistory() -> [CleanupHistoryEntry] {
        let url = AppPaths.historyURL
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: url),
              let list = try? decoder.decode([CleanupHistoryEntry].self, from: data) else {
            return []
        }
        return list.sorted { $0.date > $1.date }
    }

    public static func appendHistory(_ entry: CleanupHistoryEntry) {
        let fm = FileManager.default
        let dir = AppPaths.userSupportDir
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var history = loadHistory()
        history.insert(entry, at: 0)
        if history.count > 100 {
            history = Array(history.prefix(100))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(history) {
            try? data.write(to: AppPaths.historyURL, options: .atomic)
        }
    }

    /// Opens a file that only Full Disk Access unlocks. A plain permission check on ~/Library/Safari is not
    /// enough: it looks at POSIX rights, while TCC refuses later, when the file is really opened.
    public static func hasFullDiskAccess() -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let database = home.appendingPathComponent("Library/Application Support/com.apple.TCC/TCC.db").path
        let descriptor = open(database, O_RDONLY)
        if descriptor >= 0 {
            close(descriptor)
            return true
        }
        guard errno == ENOENT else { return false }
        return (try? FileManager.default.contentsOfDirectory(atPath: home.appendingPathComponent("Library/Safari").path)) != nil
    }
}
