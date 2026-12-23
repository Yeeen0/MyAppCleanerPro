import Foundation
import Darwin
import IOKit
import IOKit.pwr_mgt
import SharedCore

private let kIOMsgCanSystemSleep: UInt32 = 0xE0000270
private let kIOMsgSystemWillSleep: UInt32 = 0xE0000280
private let kIOMsgSystemHasPoweredOn: UInt32 = 0xE0000300

private final class PowerCallbackContext {
    var rootPort: io_connect_t = 0
    let onWillSleep: () -> Void
    let onDidWake: () -> Void

    init(onWillSleep: @escaping () -> Void, onDidWake: @escaping () -> Void) {
        self.onWillSleep = onWillSleep
        self.onDidWake = onDidWake
    }
}

private let systemPowerCallback: IOServiceInterestCallback = { refcon, _, messageType, messageArgument in
    guard let refcon else { return }
    let ctx = Unmanaged<PowerCallbackContext>.fromOpaque(refcon).takeUnretainedValue()
    switch messageType {
    case kIOMsgCanSystemSleep:
        IOAllowPowerChange(ctx.rootPort, Int(bitPattern: messageArgument))
    case kIOMsgSystemWillSleep:
        ctx.onWillSleep()
        IOAllowPowerChange(ctx.rootPort, Int(bitPattern: messageArgument))
    case kIOMsgSystemHasPoweredOn:
        ctx.onDidWake()
    default:
        break
    }
}

struct StatusOutput: Codable {
    let battery: BatterySnapshot?
    let smc: SMCChargingState
    let daemonInstalled: Bool
    let daemonStatus: BatteryDaemonStatus?
    let config: BatteryLimitConfig
}

private let encoder: JSONEncoder = {
    let e = JSONEncoder()
    e.outputFormatting = [.prettyPrinted, .sortedKeys]
    e.dateEncodingStrategy = .iso8601
    return e
}()

private let decoder: JSONDecoder = {
    let d = JSONDecoder()
    d.dateDecodingStrategy = .iso8601
    return d
}()

private func printJSON<T: Encodable>(_ value: T) {
    if let data = try? encoder.encode(value), let str = String(data: data, encoding: .utf8) {
        print(str)
    }
}

private func loadConfig() -> BatteryLimitConfig {
    let url = URL(fileURLWithPath: AppPaths.configPath)
    if let data = try? Data(contentsOf: url),
       let cfg = try? decoder.decode(BatteryLimitConfig.self, from: data) {
        return cfg.clamped()
    }
    return .default
}

private func saveConfig(_ config: BatteryLimitConfig) {
    let url = URL(fileURLWithPath: AppPaths.configPath)
    guard let data = try? encoder.encode(config.clamped()) else { return }
    try? data.write(to: url, options: [])
    chmod(AppPaths.configPath, 0o666)
}

private func loadDaemonStatus() -> BatteryDaemonStatus? {
    let url = URL(fileURLWithPath: AppPaths.statusPath)
    guard let data = try? Data(contentsOf: url),
          let status = try? decoder.decode(BatteryDaemonStatus.self, from: data) else {
        return nil
    }
    return status
}

private func saveDaemonStatus(_ status: BatteryDaemonStatus) {
    let url = URL(fileURLWithPath: AppPaths.statusPath)
    guard let data = try? encoder.encode(status) else { return }
    try? data.write(to: url, options: .atomic)
    chmod(AppPaths.statusPath, 0o644)
}

private func runStatus() {
    let battery = BatteryTelemetry.read()
    let smc = SMCController.readChargingState()
    let installed = FileManager.default.fileExists(atPath: AppPaths.launchDaemonPlist)
    let dStatus = loadDaemonStatus()
    let cfg = loadConfig()
    printJSON(StatusOutput(
        battery: battery,
        smc: smc,
        daemonInstalled: installed,
        daemonStatus: dStatus,
        config: cfg
    ))
}

private func runDaemon() {
    let pid = getpid()
    let fm = FileManager.default
    try? fm.createDirectory(atPath: AppPaths.supportDir, withIntermediateDirectories: true)

    let queue = DispatchQueue(label: "com.appcleanerpro.batteryd", qos: .utility)

    var lastRefreshTime = Date.distantPast
    var lastAction = "Инициализация фонового сервиса..."
    var lastError: String?
    var sleepAssertionID: IOPMAssertionID = 0

    func updateIdleSleepAssertion(prevent: Bool) {
        if prevent && sleepAssertionID == 0 {
            var aid: IOPMAssertionID = 0
            let kr = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "AppCleaner Pro: зарядка до лимита" as CFString,
                &aid
            )
            if kr == kIOReturnSuccess {
                sleepAssertionID = aid
            }
        } else if !prevent && sleepAssertionID != 0 {
            IOPMAssertionRelease(sleepAssertionID)
            sleepAssertionID = 0
        }
    }

    func tick(forceRefresh: Bool = false) {
        var cfg = loadConfig()
        guard let snap = BatteryTelemetry.read() else {
            lastError = "Не удалось прочитать AppleSmartBattery"
            return
        }
        var smc = SMCController.readChargingState()
        let decision = BatteryLimiterEngine.evaluate(config: cfg, snapshot: snap, smcState: smc)

        if decision.shouldClearTopUp && cfg.topUpOnce {
            cfg.topUpOnce = false
            saveConfig(cfg)
        }

        let needsChargingChange = (decision.shouldInhibitCharging != smc.chargingInhibited)
        let needsAdapterChange = (decision.shouldInhibitAdapter != smc.adapterInhibited)
        let periodicRefresh = forceRefresh || Date().timeIntervalSince(lastRefreshTime) >= 60.0

        lastAction = decision.statusSummary
        var writeError: String?

        if needsChargingChange || (periodicRefresh && decision.shouldInhibitCharging) {
            let report = SMCController.setChargingInhibited(decision.shouldInhibitCharging)
            if let after = report.stateAfter { smc = after }
            if !report.success {
                writeError = report.errorMessage
            } else {
                lastRefreshTime = Date()
            }
        }

        if needsAdapterChange || (!decision.shouldInhibitAdapter && smc.adapterInhibited) {
            let report = SMCController.setAdapterInhibited(decision.shouldInhibitAdapter, currentPercent: snap.currentCapacity)
            if let after = report.stateAfter { smc = after }
            if !report.success && writeError == nil {
                writeError = report.errorMessage
            }
        }

        if smc.supportsMagSafeLED {
            if decision.desiredMagSafeLED == .green {
                if smc.magsafeLEDMode != .green || periodicRefresh {
                    let report = SMCController.setMagSafeLED(.green)
                    if let after = report.stateAfter { smc = after }
                    if !report.success && writeError == nil {
                        writeError = report.errorMessage
                    }
                }
            } else if smc.magsafeLEDMode == .green || smc.magsafeLEDMode == .off || forceRefresh {
                let report = SMCController.setMagSafeLED(.auto)
                if let after = report.stateAfter { smc = after }
            }
        }

        updateIdleSleepAssertion(prevent: decision.shouldPreventIdleSleep)

        lastError = writeError
        let status = BatteryDaemonStatus(
            daemonRunning: true,
            daemonPID: pid,
            updatedAt: Date(),
            activeConfig: cfg,
            smcState: smc,
            lastAction: lastAction,
            lastError: lastError,
            daemonVersion: BatteryDaemonStatus.currentDaemonVersion
        )
        saveDaemonStatus(status)
    }

    func handleTermination() {
        updateIdleSleepAssertion(prevent: false)
        let cfg = loadConfig()
        if cfg.enabled && cfg.limitPercent < 100 && !cfg.topUpOnce && cfg.keepLimitOnShutdown {
            _ = SMCController.setChargingInhibited(true)
            if cfg.magsafeGreenLedWhenPaused {
                _ = SMCController.setMagSafeLED(.green)
            }
            let status = BatteryDaemonStatus(
                daemonRunning: false,
                daemonPID: pid,
                updatedAt: Date(),
                activeConfig: cfg,
                smcState: SMCController.readChargingState(),
                lastAction: "Выключение Mac: запрет зарядки и зелёный LED сохранены в SMC",
                lastError: nil,
                daemonVersion: BatteryDaemonStatus.currentDaemonVersion
            )
            saveDaemonStatus(status)
        } else {
            _ = SMCController.setChargingInhibited(false)
            _ = SMCController.setMagSafeLED(.auto)
            let status = BatteryDaemonStatus(
                daemonRunning: false,
                daemonPID: pid,
                updatedAt: Date(),
                activeConfig: cfg,
                smcState: SMCController.readChargingState(),
                lastAction: "Сервис остановлен — обычная зарядка восстановлена",
                lastError: nil,
                daemonVersion: BatteryDaemonStatus.currentDaemonVersion
            )
            saveDaemonStatus(status)
        }
        exit(0)
    }

    // Register sleep/wake interest via IOKit on the daemon serial queue.
    let powerCtx = PowerCallbackContext(
        onWillSleep: {
            updateIdleSleepAssertion(prevent: false)
            let cfg = loadConfig()
            if cfg.enabled && cfg.limitPercent < 100 && !cfg.topUpOnce && cfg.keepLimitDuringSleep {
                _ = SMCController.setChargingInhibited(true)
                if cfg.magsafeGreenLedWhenPaused {
                    _ = SMCController.setMagSafeLED(.green)
                }
                let status = BatteryDaemonStatus(
                    daemonRunning: true,
                    daemonPID: pid,
                    updatedAt: Date(),
                    activeConfig: cfg,
                    smcState: SMCController.readChargingState(),
                    lastAction: "Сон: зарядка аппаратно остановлена (лимит \(cfg.limitPercent)%)",
                    lastError: nil,
                    daemonVersion: BatteryDaemonStatus.currentDaemonVersion
                )
                saveDaemonStatus(status)
            }
        },
        onDidWake: {
            tick(forceRefresh: true)
        }
    )
    var notifyPort: IONotificationPortRef?
    var powerNotifier: io_object_t = 0
    let rootPowerPort = IORegisterForSystemPower(
        Unmanaged.passUnretained(powerCtx).toOpaque(),
        &notifyPort,
        systemPowerCallback,
        &powerNotifier
    )
    powerCtx.rootPort = rootPowerPort
    if rootPowerPort != 0, let port = notifyPort {
        IONotificationPortSetDispatchQueue(port, queue)
    }

    signal(SIGTERM, SIG_IGN)
    signal(SIGINT, SIG_IGN)

    let termSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: queue)
    termSource.setEventHandler {
        _ = (powerCtx, powerNotifier)
        handleTermination()
    }
    termSource.resume()

    let intSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: queue)
    intSource.setEventHandler {
        _ = (powerCtx, powerNotifier)
        handleTermination()
    }
    intSource.resume()

    // Initial tick + 5-second control loop.
    queue.async { tick(forceRefresh: true) }
    let timer = DispatchSource.makeTimerSource(queue: queue)
    timer.schedule(deadline: .now() + 5.0, repeating: 5.0)
    timer.setEventHandler { tick(forceRefresh: false) }
    timer.resume()

    dispatchMain()
}

private func runTool(_ executable: String, _ args: [String], timeoutSeconds: TimeInterval = 15.0) -> Int32 {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: executable)
    p.arguments = args
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    do {
        try p.run()
    } catch {
        return -1
    }
    let deadline = Date().addingTimeInterval(timeoutSeconds)
    while p.isRunning && Date() < deadline {
        usleep(50_000)
    }
    if p.isRunning {
        p.terminate()
        usleep(200_000)
        if p.isRunning {
            kill(p.processIdentifier, SIGKILL)
        }
        return -2
    }
    p.waitUntilExit()
    return p.terminationStatus
}

private func writeProgress(_ path: String?, _ progress: PrivilegedDeleteProgress) {
    guard let path, !path.isEmpty else { return }
    guard let data = try? JSONEncoder().encode(progress) else { return }
    let url = URL(fileURLWithPath: path)
    try? data.write(to: url, options: .atomic)
    chmod(path, 0o644)
}

private func runForceDelete(manifestPath: String, progressPath: String?, outputPath: String?) -> Int32 {
    func emit(_ resp: PrivilegedDeleteResponse) {
        if let outputPath, !outputPath.isEmpty,
           let data = try? encoder.encode(resp) {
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
        let sz = fm.fileExists(atPath: p) ? MetadataHelper.fastDirectorySizeIncludingHidden(at: URL(fileURLWithPath: p)) : 0
        itemSizes[p] = sz
        totalEstimatedBytes += sz
    }

    var completedBytes: Int64 = 0
    writeProgress(progressPath, PrivilegedDeleteProgress(
        currentIndex: 0,
        totalCount: dedupPaths.count,
        currentItemName: "Подготовка к удалению...",
        phase: req.mode == "shred" ? "Абсолютное уничтожение..." : "Удаление в Корзину...",
        completedBytes: 0,
        totalBytes: totalEstimatedBytes,
        fraction: 0.02
    ))

    for (idx, std) in dedupPaths.enumerated() {
        let url = URL(fileURLWithPath: std)
        let name = url.lastPathComponent
        let size = itemSizes[std] ?? 0

        writeProgress(progressPath, PrivilegedDeleteProgress(
            currentIndex: idx + 1,
            totalCount: dedupPaths.count,
            currentItemName: name,
            phase: req.mode == "shred" ? "Уничтожение \(idx + 1)/\(dedupPaths.count)..." : "Перемещение в Корзину \(idx + 1)/\(dedupPaths.count)...",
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
                error: "КАТЕГОРИЧЕСКИ ЗАПРЕЩЕНО: файл защищён SIP или критичен для macOS.",
                sizeBytes: 0
            ))
            continue
        }

        guard fm.fileExists(atPath: std) else {
            results.append(PrivilegedDeleteItemResult(originalPath: std, trashedPath: nil, success: true, error: nil, sizeBytes: 0))
            continue
        }

        // Terminate running process if this is an .app bundle.
        if req.quitRunningApps && std.lowercased().hasSuffix(".app") {
            let macOSDir = std + "/Contents/MacOS/"
            _ = runTool("/usr/bin/pkill", ["-TERM", "-f", macOSDir], timeoutSeconds: 3)
            usleep(250_000)
            _ = runTool("/usr/bin/pkill", ["-KILL", "-f", macOSDir], timeoutSeconds: 3)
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
            if ok || !fm.fileExists(atPath: std) {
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
            if fm.fileExists(atPath: destURL.path) {
                let stem = url.deletingPathExtension().lastPathComponent
                let ext = url.pathExtension
                let stamp = df.string(from: Date())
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
            phase: req.mode == "shred" ? "Уничтожено \(idx + 1)/\(dedupPaths.count)" : "В Корзине \(idx + 1)/\(dedupPaths.count)",
            completedBytes: completedBytes,
            totalBytes: totalEstimatedBytes,
            fraction: Double(idx + 1) / Double(totalCount)
        ))
    }

    emit(PrivilegedDeleteResponse(results: results, fatalError: nil))
    return 0
}

private func runLaunchctl(_ args: [String]) -> Int32 {
    runTool("/bin/launchctl", args, timeoutSeconds: 10)
}

private func runInstallDaemon(sourcePath: String) -> Int32 {
    guard geteuid() == 0 else {
        fputs("Ошибка: install-daemon должен запускаться с правами администратора (root).\n", stderr)
        return 1
    }
    let fm = FileManager.default
    guard fm.fileExists(atPath: sourcePath) else {
        fputs("Ошибка: не найден бинарный файл helper по пути \(sourcePath)\n", stderr)
        return 1
    }

    do {
        try fm.createDirectory(atPath: AppPaths.supportDir, withIntermediateDirectories: true)
        chmod(AppPaths.supportDir, 0o755)
        chown(AppPaths.supportDir, 0, 0)

        // Stop old daemon if loaded.
        _ = runLaunchctl(["bootout", "system/\(AppPaths.launchDaemonLabel)"])

        let destURL = URL(fileURLWithPath: AppPaths.daemonBinaryPath)
        if fm.fileExists(atPath: destURL.path) {
            try fm.removeItem(at: destURL)
        }
        try fm.copyItem(at: URL(fileURLWithPath: sourcePath), to: destURL)
        chmod(AppPaths.daemonBinaryPath, 0o755)
        chown(AppPaths.daemonBinaryPath, 0, 0)

        if !fm.fileExists(atPath: AppPaths.configPath) {
            let data = try encoder.encode(BatteryLimitConfig.default)
            try data.write(to: URL(fileURLWithPath: AppPaths.configPath))
        }
        chmod(AppPaths.configPath, 0o666)

        if !fm.fileExists(atPath: AppPaths.statusPath) {
            try Data("{}".utf8).write(to: URL(fileURLWithPath: AppPaths.statusPath))
        }
        chmod(AppPaths.statusPath, 0o644)

        let plist: [String: Any] = [
            "Label": AppPaths.launchDaemonLabel,
            "ProgramArguments": [AppPaths.daemonBinaryPath, "daemon"],
            "RunAtLoad": true,
            "KeepAlive": true,
            "ProcessType": "Background",
            "StandardOutPath": "/var/log/appcleanerpro-batteryd.log",
            "StandardErrorPath": "/var/log/appcleanerpro-batteryd.log"
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: URL(fileURLWithPath: AppPaths.launchDaemonPlist), options: .atomic)
        chmod(AppPaths.launchDaemonPlist, 0o644)
        chown(AppPaths.launchDaemonPlist, 0, 0)

        let code = runLaunchctl(["bootstrap", "system", AppPaths.launchDaemonPlist])
        if code != 0 {
            fputs("Предупреждение: launchctl bootstrap вернул код \(code)\n", stderr)
            return code
        }
        print("OK: фоновый сервис \(AppPaths.launchDaemonLabel) установлен и запущен.")
        return 0
    } catch {
        fputs("Ошибка установки фонового сервиса: \(error.localizedDescription)\n", stderr)
        return 1
    }
}

private func runUninstallDaemon() -> Int32 {
    guard geteuid() == 0 else {
        fputs("Ошибка: uninstall-daemon должен запускаться с правами администратора (root).\n", stderr)
        return 1
    }
    _ = SMCController.setChargingInhibited(false)
    _ = SMCController.setMagSafeLED(.auto)
    _ = runLaunchctl(["bootout", "system/\(AppPaths.launchDaemonLabel)"])
    let fm = FileManager.default
    try? fm.removeItem(atPath: AppPaths.launchDaemonPlist)
    try? fm.removeItem(atPath: AppPaths.daemonBinaryPath)
    print("OK: фоновый сервис удалён, обычная зарядка восстановлена.")
    return 0
}

let args = Array(CommandLine.arguments.dropFirst())
let command = args.first ?? "status"

switch command {
case "status":
    runStatus()
case "inhibit-charging":
    let report = SMCController.setChargingInhibited(true)
    if report.success && args.contains("--green-led") {
        let ledReport = SMCController.setMagSafeLED(.green)
        printJSON(ledReport.stateAfter != nil ? SMCWriteReport(
            success: report.success,
            outcomes: report.outcomes + ledReport.outcomes,
            errorMessage: report.errorMessage ?? ledReport.errorMessage,
            stateAfter: ledReport.stateAfter
        ) : report)
    } else {
        printJSON(report)
    }
    exit(report.success ? 0 : 1)
case "enable-charging", "reset":
    let report = SMCController.setChargingInhibited(false)
    _ = SMCController.setMagSafeLED(.auto)
    printJSON(report)
    exit(report.success ? 0 : 1)
case "set-led":
    let modeStr = (args.dropFirst().first ?? "auto").lowercased()
    let mode: MagSafeLEDMode
    switch modeStr {
    case "green": mode = .green
    case "amber", "orange": mode = .amber
    case "off": mode = .off
    default: mode = .auto
    }
    let report = SMCController.setMagSafeLED(mode)
    printJSON(report)
    exit(report.success ? 0 : 1)
case "set-adapter":
    let mode = args.dropFirst().first ?? "on"
    let pct = BatteryTelemetry.read()?.currentCapacity ?? 100
    let inhibit = (mode == "off" || mode == "inhibit")
    let report = SMCController.setAdapterInhibited(inhibit, currentPercent: pct)
    printJSON(report)
    exit(report.success ? 0 : 1)
case "daemon":
    runDaemon()
case "install-daemon":
    var src = CommandLine.arguments[0]
    if let idx = args.firstIndex(of: "--source"), idx + 1 < args.count {
        src = args[idx + 1]
    }
    exit(runInstallDaemon(sourcePath: src))
case "uninstall-daemon":
    exit(runUninstallDaemon())
case "force-delete":
    guard let idx = args.firstIndex(of: "--manifest"), idx + 1 < args.count else {
        printJSON(PrivilegedDeleteResponse(results: [], fatalError: "Не указан путь --manifest"))
        exit(2)
    }
    let progPath = args.firstIndex(of: "--progress").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
    let outPath = args.firstIndex(of: "--output").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
    exit(runForceDelete(manifestPath: args[idx + 1], progressPath: progPath, outputPath: outPath))
case "purge-memory":
    let before = MemoryMonitor.readSnapshot()
    let rc = runTool("/usr/sbin/purge", [])
    usleep(300_000)
    let after = MemoryMonitor.readSnapshot()
    struct PurgeResult: Codable {
        let success: Bool
        let before: MemorySnapshot
        let after: MemorySnapshot
        let freedBytes: Int64
    }
    let freed = max(0, Int64(before.inactiveCacheBytes + before.usedBytes) - Int64(after.inactiveCacheBytes + after.usedBytes))
    printJSON(PurgeResult(success: rc == 0, before: before, after: after, freedBytes: freed))
    exit(rc)
case "flush-dns":
    _ = runTool("/usr/bin/dscacheutil", ["-flushcache"])
    let rc = runTool("/usr/bin/killall", ["-HUP", "mDNSResponder"])
    print("OK: DNS-кэш очищен (rc=\(rc)).")
    exit(0)
default:
    fputs("Использование: macguard-smc [status|inhibit-charging [--green-led]|enable-charging|reset|set-adapter on|off|set-led auto|green|amber|off|daemon|install-daemon --source PATH|uninstall-daemon|force-delete --manifest PATH|purge-memory|flush-dns]\n", stderr)
    exit(2)
}
