import Foundation
import Observation
import SharedCore

@MainActor
@Observable
public final class BatteryService {
    public var snapshot: BatterySnapshot?
    public var smcState: SMCChargingState = SMCChargingState(keys: [], chargingInhibited: false, adapterInhibited: false, supportedMethods: [])
    public var config: BatteryLimitConfig = .default
    public var daemonInstalled: Bool = false
    public var daemonRunning: Bool = false
    public var daemonNeedsUpdate: Bool = false
    public var daemonStatus: BatteryDaemonStatus?
    public var statusMessage: String = "Загрузка телеметрии..."
    public var lastError: String?
    public var isWorking: Bool = false

    private var timer: Timer?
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

    public init() {
        loadLocalOrSystemConfig()
        refresh()
        startPolling()
    }

    public func startPolling() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }
    }

    public func refresh() {
        let nextSnap = BatteryTelemetry.read()
        if let old = snapshot, let new = nextSnap {
            let changed = old.currentCapacity != new.currentCapacity
                || old.isCharging != new.isCharging
                || old.externalConnected != new.externalConnected
                || abs(old.amperageMilliamps - new.amperageMilliamps) >= 15
                || abs(old.temperatureCelsius - new.temperatureCelsius) >= 0.2
                || old.cycleCount != new.cycleCount
                || old.healthPercent != new.healthPercent
            if changed { snapshot = new }
        } else {
            snapshot = nextSnap
        }

        let nextSMC = SMCController.readChargingState()
        if nextSMC != smcState {
            smcState = nextSMC
        }
        let installed = FileManager.default.fileExists(atPath: AppPaths.launchDaemonPlist)
        if installed != daemonInstalled {
            daemonInstalled = installed
        }

        if let data = try? Data(contentsOf: URL(fileURLWithPath: AppPaths.statusPath)),
           let ds = try? decoder.decode(BatteryDaemonStatus.self, from: data) {
            daemonStatus = ds
            let age = Date().timeIntervalSince(ds.updatedAt)
            daemonRunning = daemonInstalled && ds.daemonRunning && age < 25.0
            daemonNeedsUpdate = daemonInstalled && (ds.daemonVersion != BatteryDaemonStatus.currentDaemonVersion)
            if daemonRunning {
                statusMessage = ds.lastAction
                lastError = ds.lastError
            }
        } else {
            daemonStatus = nil
            daemonRunning = false
            daemonNeedsUpdate = daemonInstalled
        }

        if !daemonRunning {
            if let snap = snapshot {
                let eval = BatteryLimiterEngine.evaluate(config: config, snapshot: snap, smcState: smcState)
                statusMessage = daemonInstalled
                    ? "Фоновый сервис установлен, но не отвечает."
                    : eval.statusSummary
            }
        }
    }

    public func updateConfig(_ mutate: (inout BatteryLimitConfig) -> Void) {
        var next = config
        mutate(&next)
        next = next.clamped()
        config = next
        persistConfig(next)
        refresh()
    }

    private func loadLocalOrSystemConfig() {
        let sysURL = URL(fileURLWithPath: AppPaths.configPath)
        if let data = try? Data(contentsOf: sysURL),
           let cfg = try? decoder.decode(BatteryLimitConfig.self, from: data) {
            config = cfg.clamped()
            return
        }
        let localURL = AppPaths.localConfigFallbackURL
        if let data = try? Data(contentsOf: localURL),
           let cfg = try? decoder.decode(BatteryLimitConfig.self, from: data) {
            config = cfg.clamped()
        }
    }

    private func persistConfig(_ cfg: BatteryLimitConfig) {
        guard let data = try? encoder.encode(cfg) else { return }
        // Always save user-local copy.
        try? FileManager.default.createDirectory(at: AppPaths.userSupportDir, withIntermediateDirectories: true)
        try? data.write(to: AppPaths.localConfigFallbackURL, options: .atomic)

        // Write in-place to root-dir 0666 config file so the daemon picks up slider changes without admin prompts.
        let sysPath = AppPaths.configPath
        if FileManager.default.isWritableFile(atPath: sysPath) {
            do {
                try data.write(to: URL(fileURLWithPath: sysPath), options: [])
                lastError = nil
            } catch {
                lastError = "Не удалось обновить конфиг демона: \(error.localizedDescription)"
            }
        }
    }

    public func helperExecutablePath() -> String? {
        let bundleHelper = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/macguard-smc").path
        if FileManager.default.isExecutableFile(atPath: bundleHelper) {
            return bundleHelper
        }
        if FileManager.default.isExecutableFile(atPath: AppPaths.daemonBinaryPath) {
            return AppPaths.daemonBinaryPath
        }
        let sibling = URL(fileURLWithPath: CommandLine.arguments[0])
            .deletingLastPathComponent()
            .appendingPathComponent("macguard-smc").path
        if FileManager.default.isExecutableFile(atPath: sibling) {
            return sibling
        }
        return nil
    }

    public func installDaemon() {
        guard let helper = helperExecutablePath() else {
            lastError = "Не найден helper-модуль macguard-smc внутри пакета приложения."
            return
        }
        isWorking = true
        lastError = nil
        let escaped = shellEscape(helper)
        let cmd = "\(escaped) install-daemon --source \(escaped)"
        runPrivileged(shellCommand: cmd) { [weak self] success, output in
            guard let self else { return }
            self.isWorking = false
            if success {
                self.persistConfig(self.config)
                self.statusMessage = "Фоновый сервис установлен и запущен."
            } else {
                self.lastError = output.isEmpty ? "Установка отменена пользователем." : output
            }
            self.refresh()
        }
    }

    public func uninstallDaemon() {
        guard let helper = helperExecutablePath() else {
            lastError = "Не найден helper-модуль macguard-smc."
            return
        }
        isWorking = true
        lastError = nil
        let cmd = "\(shellEscape(helper)) uninstall-daemon"
        runPrivileged(shellCommand: cmd) { [weak self] success, output in
            guard let self else { return }
            self.isWorking = false
            if success {
                self.statusMessage = "Фоновый сервис удалён, обычная зарядка восстановлена."
            } else {
                self.lastError = output.isEmpty ? "Удаление отменено." : output
            }
            self.refresh()
        }
    }

    public func applyLimitOnce() {
        guard let helper = helperExecutablePath(), let snap = snapshot else {
            lastError = "Не найден helper-модуль macguard-smc."
            return
        }
        let action = BatteryLimiterEngine.evaluate(config: config, snapshot: snap, smcState: smcState)
        let sub: String
        if action.shouldInhibitCharging {
            sub = action.desiredMagSafeLED == .green ? "inhibit-charging --green-led" : "inhibit-charging"
        } else {
            sub = "enable-charging"
        }
        isWorking = true
        lastError = nil
        runPrivileged(shellCommand: "\(shellEscape(helper)) \(sub)") { [weak self] success, output in
            guard let self else { return }
            self.isWorking = false
            if success {
                self.statusMessage = action.shouldInhibitCharging
                    ? "Разовая команда выполнена: зарядка приостановлена."
                    : "Разовая команда выполнена: обычная зарядка включена."
            } else {
                self.lastError = output.isEmpty ? "Команда отменена или отклонена AppleSMC." : output
            }
            self.refresh()
        }
    }

    public func resetSMC() {
        guard let helper = helperExecutablePath() else {
            lastError = "Не найден helper-модуль macguard-smc."
            return
        }
        isWorking = true
        lastError = nil
        updateConfig { $0.enabled = false; $0.topUpOnce = false }
        runPrivileged(shellCommand: "\(shellEscape(helper)) reset") { [weak self] success, output in
            guard let self else { return }
            self.isWorking = false
            if success {
                self.statusMessage = "SMC сброшен — зарядка восстановлена в обычный режим."
            } else {
                self.lastError = output.isEmpty ? "Сброс отменён." : output
            }
            self.refresh()
        }
    }

    private func shellEscape(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func runPrivileged(shellCommand: String, completion: @escaping @MainActor (Bool, String) -> Void) {
        let appleScriptEscaped = shellCommand
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let scriptSource = "do shell script \"\(appleScriptEscaped)\" with administrator privileges"

        DispatchQueue.global(qos: .userInitiated).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            p.arguments = ["-e", scriptSource]
            let outPipe = Pipe()
            let errPipe = Pipe()
            p.standardOutput = outPipe
            p.standardError = errPipe
            do {
                try p.run()
                p.waitUntilExit()
                let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                let combined = (String(data: errData, encoding: .utf8) ?? "") + (String(data: outData, encoding: .utf8) ?? "")
                let ok = (p.terminationStatus == 0)
                Task { @MainActor in
                    completion(ok, combined.trimmingCharacters(in: .whitespacesAndNewlines))
                }
            } catch {
                Task { @MainActor in
                    completion(false, error.localizedDescription)
                }
            }
        }
    }
}
