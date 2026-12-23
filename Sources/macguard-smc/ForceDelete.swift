import Foundation
import Darwin
import SharedCore

private func writeProgress(_ path: String?, _ progress: PrivilegedDeleteProgress) {
    guard let path, !path.isEmpty else { return }
    guard let data = try? JSONEncoder().encode(progress) else { return }
    let url = URL(fileURLWithPath: path)
    try? data.write(to: url, options: .atomic)
    chmod(path, 0o644)
}

func runForceDelete(manifestPath: String, progressPath: String?, outputPath: String?, cancelPath: String?) -> Int32 {
    func emit(_ resp: PrivilegedDeleteResponse) {
        if let outputPath, !outputPath.isEmpty,
           let data = try? makeEncoder().encode(resp) {
            try? data.write(to: URL(fileURLWithPath: outputPath), options: .atomic)
            chmod(outputPath, 0o644)
        } else {
            printJSON(resp)
        }
    }

    guard geteuid() == 0 else {
        emit(PrivilegedDeleteResponse(results: [], fatalError: "force-delete должен запускаться с правами администратора (root)."))
        return 1
    }
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: manifestPath)),
          let req = try? JSONDecoder().decode(PrivilegedDeleteRequest.self, from: data) else {
        emit(PrivilegedDeleteResponse(results: [], fatalError: "Не удалось прочитать манифест удаления: \(manifestPath)"))
        return 1
    }

    // Tells the app that the password was accepted, before the slow size calculation starts.
    writeProgress(progressPath, PrivilegedDeleteProgress(
        currentIndex: 0, totalCount: req.paths.count, currentItemName: "Подсчёт размеров...",
        phase: "Подготовка...", completedBytes: 0, totalBytes: 0, fraction: 0.01
    ))

    let fm = FileManager.default
    var results: [PrivilegedDeleteItemResult] = []
    let df = DateFormatter()
    df.dateFormat = "HH-mm-ss"

    if req.mode == "trash" {
        try? fm.createDirectory(atPath: req.trashDir, withIntermediateDirectories: true)
    }

    // Deduplicate parent/child paths so deleting a folder + nested file never fails on the second item.
    let sortedPaths = req.paths.sorted { $0.count < $1.count }
    var dedupPaths: [String] = []
    for rawPath in sortedPaths {
        let std = URL(fileURLWithPath: rawPath).standardizedFileURL.path
        if !dedupPaths.contains(where: { std == $0 || std.hasPrefix($0 + "/") }) {
            dedupPaths.append(std)
        }
    }

    let totalCount = max(1, dedupPaths.count)
    var totalEstimatedBytes: Int64 = 0
    var itemSizes: [String: Int64] = [:]
    for p in dedupPaths {
        let sz = MetadataHelper.entryExists(atPath: p) ? MetadataHelper.fastDirectorySizeIncludingHidden(at: URL(fileURLWithPath: p)) : 0
        itemSizes[p] = sz
        totalEstimatedBytes += sz
    }

    var completedBytes: Int64 = 0
    writeProgress(progressPath, PrivilegedDeleteProgress(
        currentIndex: 0,
        totalCount: dedupPaths.count,
        currentItemName: "Подготовка к удалению...",
        phase: req.mode == "shred" ? "Удаление навсегда..." : "Перемещение в Корзину...",
        completedBytes: 0,
        totalBytes: totalEstimatedBytes,
        fraction: 0.02
    ))

    for (idx, std) in dedupPaths.enumerated() {
        if let cancelPath, fm.fileExists(atPath: cancelPath) {
            emit(PrivilegedDeleteResponse(results: results, fatalError: "Удаление остановлено: обработано \(idx) из \(dedupPaths.count)."))
            return 0
        }
        let url = URL(fileURLWithPath: std)
        let name = url.lastPathComponent
        let size = itemSizes[std] ?? 0

        writeProgress(progressPath, PrivilegedDeleteProgress(
            currentIndex: idx + 1,
            totalCount: dedupPaths.count,
            currentItemName: name,
            phase: req.mode == "shred" ? "Удаление \(idx + 1)/\(dedupPaths.count)..." : "Перемещение в Корзину \(idx + 1)/\(dedupPaths.count)...",
            completedBytes: completedBytes,
            totalBytes: totalEstimatedBytes,
            fraction: Double(idx) / Double(totalCount)
        ))

        // Ironclad red-line guard: NEVER touch SIP / macOS core / root container dirs / AppCleaner Pro itself.
        if VerdictEngine.isHardCriticalPath(std) || MetadataHelper.isSIPProtected(url: url) {
            results.append(PrivilegedDeleteItemResult(
                originalPath: std,
                trashedPath: nil,
                success: false,
                error: "Удалять нельзя: это компонент macOS или папка верхнего уровня.",
                sizeBytes: 0
            ))
            continue
        }

        guard MetadataHelper.entryExists(atPath: std) else {
            results.append(PrivilegedDeleteItemResult(originalPath: std, trashedPath: nil, success: true, error: nil, sizeBytes: 0))
            continue
        }

        // Terminate running process if this is an .app bundle.
        if req.quitRunningApps && std.lowercased().hasSuffix(".app") {
            let pattern = ProcessRunner.pkillPattern(forPath: std + "/Contents/MacOS/")
            _ = runTool("/usr/bin/pkill", ["-TERM", "-f", pattern], timeoutSeconds: 3)
            usleep(250_000)
            _ = runTool("/usr/bin/pkill", ["-KILL", "-f", pattern], timeoutSeconds: 3)
        }

        // Unload LaunchDaemon / LaunchAgent plist cleanly before removing it.
        if std.hasSuffix(".plist") && (std.contains("/LaunchDaemons/") || std.contains("/LaunchAgents/")) {
            _ = runTool("/bin/launchctl", ["bootout", "system", std], timeoutSeconds: 5)
            _ = runTool("/bin/launchctl", ["bootout", "gui/\(req.uid)", std], timeoutSeconds: 5)
        }

        if req.mode == "shred" {
            // FAST PATH FIRST: direct APFS removeItem (no slow recursive chflags/chmod unless needed!).
            var ok = false
            do {
                try fm.removeItem(atPath: std)
                ok = true
            } catch {
                _ = runTool("/usr/bin/chflags", ["-R", "nouchg,noschg", std], timeoutSeconds: 15)
                _ = runTool("/bin/chmod", ["-R", "u+w", std], timeoutSeconds: 15)
                ok = (runTool("/bin/rm", ["-rf", std], timeoutSeconds: 60) == 0)
            }
            if ok || !MetadataHelper.entryExists(atPath: std) {
                completedBytes += size
                results.append(PrivilegedDeleteItemResult(originalPath: std, trashedPath: nil, success: true, error: nil, sizeBytes: size))
            } else {
                let isTCCContainer = std.contains("/Library/Containers/") || std.contains("/Library/Group Containers/")
                let msg = isTCCContainer
                    ? "Защищено системным менеджером контейнеров macOS (TCC / containermanagerd). Выдайте AppCleaner Pro «Доступ к диску» или перезагрузите Mac."
                    : "Не удалось уничтожить файл даже с правами root."
                results.append(PrivilegedDeleteItemResult(originalPath: std, trashedPath: nil, success: false, error: msg, sizeBytes: 0))
            }
        } else {
            let baseName = url.lastPathComponent
            var destURL = URL(fileURLWithPath: req.trashDir).appendingPathComponent(baseName)
            if MetadataHelper.entryExists(atPath: destURL.path) {
                let stem = url.deletingPathExtension().lastPathComponent
                let ext = url.pathExtension
                let stamp = df.string(from: Date()) + "-\(idx + 1)"
                let newName = ext.isEmpty ? "\(stem) \(stamp)" : "\(stem) \(stamp).\(ext)"
                destURL = URL(fileURLWithPath: req.trashDir).appendingPathComponent(newName)
            }

            // FAST PATH FIRST: atomic APFS rename into Trash!
            var moved = false
            var lastErr = ""
            do {
                try fm.moveItem(at: url, to: destURL)
                moved = true
            } catch {
                lastErr = error.localizedDescription
                _ = runTool("/usr/bin/chflags", ["-R", "nouchg,noschg", std], timeoutSeconds: 15)
                moved = (runTool("/bin/mv", [std, destURL.path], timeoutSeconds: 30) == 0)
            }

            if moved {
                _ = runTool("/usr/sbin/chown", ["-R", "\(req.uid):\(req.gid)", destURL.path], timeoutSeconds: 15)
                completedBytes += size
                results.append(PrivilegedDeleteItemResult(originalPath: std, trashedPath: destURL.path, success: true, error: nil, sizeBytes: size))
            } else {
                let isTCCContainer = std.contains("/Library/Containers/") || std.contains("/Library/Group Containers/")
                let msg = isTCCContainer
                    ? "Защищено системным менеджером контейнеров macOS (TCC / containermanagerd). Выдайте AppCleaner Pro «Доступ к диску» или перезагрузите Mac."
                    : (lastErr.isEmpty ? "Не удалось переместить в Корзину." : lastErr)
                results.append(PrivilegedDeleteItemResult(originalPath: std, trashedPath: nil, success: false, error: msg, sizeBytes: 0))
            }
        }

        writeProgress(progressPath, PrivilegedDeleteProgress(
            currentIndex: idx + 1,
            totalCount: dedupPaths.count,
            currentItemName: name,
            phase: req.mode == "shred" ? "Удалено \(idx + 1)/\(dedupPaths.count)" : "В Корзине \(idx + 1)/\(dedupPaths.count)",
            completedBytes: completedBytes,
            totalBytes: totalEstimatedBytes,
            fraction: Double(idx + 1) / Double(totalCount)
        ))
    }

    emit(PrivilegedDeleteResponse(results: results, fatalError: nil))
    return 0
}
