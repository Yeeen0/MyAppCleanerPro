import Foundation
import AppKit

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
    public let needsElevation: [(url: URL, sizeBytes: Int64)]
    public let failed: [(url: URL, reason: String)]
    public let freedBytes: Int64
    public let batch: TrashBatch?
    public let benignStubURLs: [URL]
    public let benignStubBytes: Int64
    public let needsFDA: Bool

    public init(
        movedURLs: [URL],
        needsElevation: [(url: URL, sizeBytes: Int64)],
        failed: [(url: URL, reason: String)],
        freedBytes: Int64,
        batch: TrashBatch?,
        benignStubURLs: [URL] = [],
        benignStubBytes: Int64 = 0,
        needsFDA: Bool = false
    ) {
        self.movedURLs = movedURLs
        self.needsElevation = needsElevation
        self.failed = failed
        self.freedBytes = freedBytes
        self.batch = batch
        self.benignStubURLs = benignStubURLs
        self.benignStubBytes = benignStubBytes
        self.needsFDA = needsFDA
    }
}

public struct UndoOutcome: Sendable {
    public let restoredCount: Int
    public let restoredBytes: Int64
    public let failed: [(url: URL, reason: String)]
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

public struct PrivilegedDeleteItemResult: Codable, Sendable {
    public let originalPath: String
    public let trashedPath: String?
    public let success: Bool
    public let error: String?
    public let sizeBytes: Int64

    public init(originalPath: String, trashedPath: String?, success: Bool, error: String?, sizeBytes: Int64) {
        self.originalPath = originalPath
        self.trashedPath = trashedPath
        self.success = success
        self.error = error
        self.sizeBytes = sizeBytes
    }
}

public struct PrivilegedDeleteResponse: Codable, Sendable {
    public let results: [PrivilegedDeleteItemResult]
    public let fatalError: String?

    public init(results: [PrivilegedDeleteItemResult], fatalError: String? = nil) {
        self.results = results
        self.fatalError = fatalError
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

    private static func runQuietly(_ executable: String, _ args: [String], timeout: TimeInterval = 2.0) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
        } catch {
            return
        }
        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if p.isRunning {
            p.terminate()
        }
    }

    public static func terminateRunningApps(for urls: [URL]) {
        let targets = urls.map { $0.standardizedFileURL.path }
        let running = NSWorkspace.shared.runningApplications.filter { app in
            guard let bPath = app.bundleURL?.standardizedFileURL.path else { return false }
            return targets.contains { bPath == $0 || bPath.hasPrefix($0 + "/") }
        }
        for app in running {
            app.terminate()
        }
        if !running.isEmpty {
            let deadline = Date().addingTimeInterval(1.5)
            while Date() < deadline && running.contains(where: { !$0.isTerminated }) {
                Thread.sleep(forTimeInterval: 0.1)
            }
            for app in running where !app.isTerminated {
                app.forceTerminate()
            }
        }
        // Also terminate orphaned helper subprocesses (e.g. crashpad_handler) inside .app bundles.
        for path in targets where path.lowercased().hasSuffix(".app") {
            let contentsPrefix = path + "/Contents/"
            runQuietly("/usr/bin/pkill", ["-TERM", "-f", contentsPrefix], timeout: 2.0)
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
        runQuietly("/usr/bin/pluginkit", ["-e", "ignore", "-i", bundleID], timeout: 2.0)
    }

    private struct SandboxFallbackResult {
        let freedBytes: Int64
        let remainingBytes: Int64
        let needsFDA: Bool
        let isBenignStub: Bool
        let message: String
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
        items rawItems: [(url: URL, sizeBytes: Int64, isProtected: Bool)],
        summaryTitle: String,
        recordHistory: Bool = true,
        playSound: Bool = false,
        quitRunning: Bool = false
    ) -> TrashOutcome {
        let fm = FileManager.default
        let items = deduplicateParentChildPaths(rawItems)
        var moved: [URL] = []
        var records: [TrashedFileRecord] = []
        var needsElevation: [(URL, Int64)] = []
        var failed: [(URL, String)] = []
        var benignStubURLs: [URL] = []
        var benignStubBytes: Int64 = 0
        var needsFDA = false
        var freed: Int64 = 0

        if quitRunning {
            let safeURLs = items.filter { !$0.isProtected && !VerdictEngine.isHardCriticalPath($0.url.path) }.map(\.url)
            terminateRunningApps(for: safeURLs)
        }

        let runningPaths = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.standardizedFileURL.path })

        for item in items {
            let stdPath = item.url.standardizedFileURL.path
            if item.isProtected || VerdictEngine.isHardCriticalPath(stdPath) {
                failed.append((item.url, "Защищённый системный файл — удаление заблокировано."))
                continue
            }
            if !quitRunning && runningPaths.contains(stdPath) {
                failed.append((item.url, "Приложение сейчас запущено. Закройте его перед удалением."))
                continue
            }
            guard fm.fileExists(atPath: stdPath) else {
                continue
            }

            let isContainer = isManagedSandboxContainer(item.url)
            if isContainer {
                releaseExtensionHoldIfNeeded(for: item.url)
            }

            do {
                var resulting: NSURL?
                try fm.trashItem(at: item.url, resultingItemURL: &resulting)
                moved.append(item.url)
                freed += item.sizeBytes
                if let trashedURL = resulting as URL? {
                    records.append(TrashedFileRecord(
                        originalURL: item.url,
                        trashedURL: trashedURL,
                        sizeBytes: item.sizeBytes
                    ))
                }
            } catch {
                if isPermissionError(error) {
                    if isContainer {
                        let fallback = handleProtectedSandboxContainer(at: item.url, originalSize: item.sizeBytes)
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
                    } else {
                        needsElevation.append((item.url, item.sizeBytes))
                    }
                } else {
                    failed.append((item.url, error.localizedDescription))
                }
            }
        }

        if recordHistory && !moved.isEmpty && needsElevation.isEmpty {
            appendHistory(CleanupHistoryEntry(
                itemCount: moved.count,
                freedBytes: freed,
                summary: summaryTitle
            ))
        }
        if playSound && !moved.isEmpty && needsElevation.isEmpty {
            SoundPlayer.playTrashSound(enabled: true)
        }

        let batch = records.isEmpty ? nil : TrashBatch(summary: summaryTitle, records: records)
        return TrashOutcome(
            movedURLs: moved,
            needsElevation: needsElevation,
            failed: failed,
            freedBytes: freed,
            batch: batch,
            benignStubURLs: benignStubURLs,
            benignStubBytes: benignStubBytes,
            needsFDA: needsFDA
        )
    }

    /// Permanently removes items inside the AppCleaner Pro process first so it inherits Full Disk Access
    /// for TCC-protected user containers. Only root-owned paths are returned in `needsElevation`.
    public static func shredLocally(
        items rawItems: [(url: URL, sizeBytes: Int64, isProtected: Bool)],
        quitRunning: Bool = true
    ) -> TrashOutcome {
        let fm = FileManager.default
        let items = deduplicateParentChildPaths(rawItems)
        var removed: [URL] = []
        var needsElevation: [(URL, Int64)] = []
        var failed: [(URL, String)] = []
        var benignStubURLs: [URL] = []
        var benignStubBytes: Int64 = 0
        var needsFDA = false
        var freed: Int64 = 0

        if quitRunning {
            let safeURLs = items.filter { !$0.isProtected && !VerdictEngine.isHardCriticalPath($0.url.path) }.map(\.url)
            terminateRunningApps(for: safeURLs)
        }

        let runningPaths = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.standardizedFileURL.path })

        for item in items {
            let stdPath = item.url.standardizedFileURL.path
            if item.isProtected || VerdictEngine.isHardCriticalPath(stdPath) {
                failed.append((item.url, "Защищённый системный файл — удаление заблокировано."))
                continue
            }
            if !quitRunning && runningPaths.contains(stdPath) {
                failed.append((item.url, "Приложение сейчас запущено. Закройте его перед удалением."))
                continue
            }
            guard fm.fileExists(atPath: stdPath) else {
                continue
            }

            let isContainer = isManagedSandboxContainer(item.url)
            if isContainer {
                releaseExtensionHoldIfNeeded(for: item.url)
            }

            do {
                try fm.removeItem(at: item.url)
                removed.append(item.url)
                freed += item.sizeBytes
            } catch {
                if isPermissionError(error) {
                    if isContainer {
                        let fallback = handleProtectedSandboxContainer(at: item.url, originalSize: item.sizeBytes)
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
                    } else {
                        needsElevation.append((item.url, item.sizeBytes))
                    }
                } else {
                    failed.append((item.url, error.localizedDescription))
                }
            }
        }

        return TrashOutcome(
            movedURLs: removed,
            needsElevation: needsElevation,
            failed: failed,
            freedBytes: freed,
            batch: nil,
            benignStubURLs: benignStubURLs,
            benignStubBytes: benignStubBytes,
            needsFDA: needsFDA
        )
    }

    /// Runs macguard-smc `force-delete` as root via ONE macOS admin password prompt.
    /// Uses temp files for manifest, progress polling, and result JSON — zero pipe deadlocks!
    public static func runPrivilegedDelete(
        helperPath: String,
        request: PrivilegedDeleteRequest,
        onProcessStarted: (@Sendable (Process) -> Void)? = nil,
        onProgress: (@Sendable (PrivilegedDeleteProgress) -> Void)? = nil
    ) -> PrivilegedDeleteResponse {
        let uuid = UUID().uuidString
        let tmpDir = FileManager.default.temporaryDirectory
        let manifestURL = tmpDir.appendingPathComponent("acpro_delete_\(uuid).json")
        let progressURL = tmpDir.appendingPathComponent("acpro_progress_\(uuid).json")
        let outputURL = tmpDir.appendingPathComponent("acpro_output_\(uuid).json")
        let errURL = tmpDir.appendingPathComponent("acpro_err_\(uuid).log")
        defer {
            try? FileManager.default.removeItem(at: manifestURL)
            try? FileManager.default.removeItem(at: progressURL)
            try? FileManager.default.removeItem(at: outputURL)
            try? FileManager.default.removeItem(at: errURL)
        }

        do {
            let data = try JSONEncoder().encode(request)
            try data.write(to: manifestURL, options: .atomic)
            try Data().write(to: errURL)
        } catch {
            return PrivilegedDeleteResponse(results: [], fatalError: "Не удалось создать манифест удаления: \(error.localizedDescription)")
        }

        func shEscape(_ s: String) -> String {
            "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        let shellCmd = "\(shEscape(helperPath)) force-delete --manifest \(shEscape(manifestURL.path)) --progress \(shEscape(progressURL.path)) --output \(shEscape(outputURL.path))"
        let asEscaped = shellCmd
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = "do shell script \"\(asEscaped)\" with administrator privileges"

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", script]
        p.standardOutput = FileHandle.nullDevice
        let errHandle = try? FileHandle(forWritingTo: errURL)
        p.standardError = errHandle ?? FileHandle.nullDevice

        do {
            try p.run()
            onProcessStarted?(p)
        } catch {
            try? errHandle?.close()
            return PrivilegedDeleteResponse(results: [], fatalError: error.localizedDescription)
        }

        var lastProgressData = Data()
        while p.isRunning {
            Thread.sleep(forTimeInterval: 0.15)
            if let data = try? Data(contentsOf: progressURL), !data.isEmpty, data != lastProgressData {
                lastProgressData = data
                if let prog = try? JSONDecoder().decode(PrivilegedDeleteProgress.self, from: data) {
                    onProgress?(prog)
                }
            }
        }
        p.waitUntilExit()
        try? errHandle?.close()

        // Final progress read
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
            return PrivilegedDeleteResponse(results: [], fatalError: errText.isEmpty ? "Ошибка запуска с правами администратора." : errText)
        }

        if let outData = try? Data(contentsOf: outputURL),
           let decoded = try? JSONDecoder().decode(PrivilegedDeleteResponse.self, from: outData) {
            return decoded
        }
        return PrivilegedDeleteResponse(results: [], fatalError: "Не удалось прочитать результат удаления.")
    }

    public static func undoBatch(_ batch: TrashBatch, playSound: Bool = false) -> UndoOutcome {
        let fm = FileManager.default
        var restored = 0
        var bytes: Int64 = 0
        var failed: [(URL, String)] = []

        for rec in batch.records {
            guard fm.fileExists(atPath: rec.trashedURL.path) else {
                failed.append((rec.originalURL, "Файл уже удалён из Корзины."))
                continue
            }
            if fm.fileExists(atPath: rec.originalURL.path) {
                failed.append((rec.originalURL, "На исходном месте уже существует файл."))
                continue
            }
            do {
                let parent = rec.originalURL.deletingLastPathComponent()
                try fm.createDirectory(at: parent, withIntermediateDirectories: true)
                try fm.moveItem(at: rec.trashedURL, to: rec.originalURL)
                restored += 1
                bytes += rec.sizeBytes
            } catch {
                failed.append((rec.originalURL, error.localizedDescription))
            }
        }

        if playSound && restored > 0 {
            SoundPlayer.playRestoreSound(enabled: true)
        }
        return UndoOutcome(restoredCount: restored, restoredBytes: bytes, failed: failed)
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

    public static func hasFullDiskAccess() -> Bool {
        let testURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Safari")
        return FileManager.default.isReadableFile(atPath: testURL.path)
    }
}
