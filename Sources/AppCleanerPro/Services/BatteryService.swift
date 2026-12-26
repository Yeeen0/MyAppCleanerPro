import Foundation
import AppKit
import Observation
import IOKit.ps
import SharedCore

public enum DaemonUninstallError: Error, LocalizedError, Sendable {
    case busy
    case missingHelper
    case cancelled
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .busy: return "Дождитесь завершения текущей операции с сервисом батареи."
        case .missingHelper: return "Не найден helper-модуль macguard-smc."
        case .cancelled: return "Удаление фонового сервиса отменено пользователем — локальные данные не изменены."
        case .failed(let msg): return msg
        }
    }
}

@MainActor
@Observable
public final class BatteryService {
    public private(set) var snapshot: BatterySnapshot?
    public private(set) var smcState = SMCChargingState(keys: [], chargingInhibited: false, adapterInhibited: false, supportedMethods: [])
    public private(set) var capabilityProfile: SMCCapabilityProfile = SMCController.probeCapabilityProfile()
    public private(set) var assessment: BatteryCapabilityAssessment = BatteryCapabilityResolver.assess(
        hasBattery: true,
        smcState: SMCChargingState(keys: [], chargingInhibited: false, adapterInhibited: false, supportedMethods: []),
        profile: SMCController.probeCapabilityProfile(),
        config: .default
    )
    public private(set) var config: BatteryLimitConfig = .default
    public private(set) var history: [BatteryHistorySample] = []
    public private(set) var fanSpeeds: [Int] = []
    public private(set) var daemonInstalled: Bool = false
    public private(set) var daemonRunning: Bool = false
    public private(set) var daemonNeedsUpdate: Bool = false
    public private(set) var daemonCompatibility: DaemonCompatibilityState = .notInstalled
    public private(set) var daemonPID: Int32 = 0
    public private(set) var isHeatPaused: Bool = false
    public private(set) var statusMessage: String = "Загрузка телеметрии..."
    public private(set) var lastError: String?
    public private(set) var ledError: String?
    public private(set) var isWorking: Bool = false

    /// True ONLY when hardware allows SMC writes AND no incompatible/stale daemon is installed (`#06`).
    public var canControlBattery: Bool {
        assessment.allowsSMCWrites && daemonCompatibility.allowsControl
    }

    /// True when the user may switch between macOS 26.4+ Apple Native and Advanced SMC (`#20`).
    public var canSwitchControlMode: Bool {
        capabilityProfile.supportsNativeOSChargeLimit && daemonCompatibility.allowsControl
    }

    @ObservationIgnored private var poller: AdaptivePoller?
    @ObservationIgnored private var powerSource: CFRunLoopSource?
    @ObservationIgnored private var isRefreshing = false
    @ObservationIgnored private var configSave: Task<Void, Never>?
    @ObservationIgnored private var lastHistoryCheck = Date.distantPast

    /// Everything read in one go, away from the main thread.
    private struct Reading: Sendable {
        let hasBatteryHW: Bool
        let snapshot: BatterySnapshot?
        let smc: SMCChargingState
        let profile: SMCCapabilityProfile
        let fans: [Int]
        let installed: Bool
        let status: BatteryDaemonStatus?

        static func take() -> Reading {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return Reading(
                hasBatteryHW: BatteryTelemetry.hasInternalBattery(),
                snapshot: BatteryTelemetry.read(),
                smc: SMCController.readChargingState(),
                profile: SMCController.probeCapabilityProfile(),
                fans: SMCController.readFanSpeeds(),
                installed: FileManager.default.fileExists(atPath: AppPaths.launchDaemonPlist),
                status: (try? Data(contentsOf: URL(fileURLWithPath: AppPaths.statusPath)))
                    .flatMap { try? decoder.decode(BatteryDaemonStatus.self, from: $0) }
            )
        }
    }

    @ObservationIgnored private var wakeObserver: NSObjectProtocol?

    public init() {
        config = Self.loadConfig()
        refresh()
        // Every 3 seconds only while a battery screen is visible. The menu bar needs just the percentage.
        let poller = AdaptivePoller(live: 3, idle: 30) { [weak self] in self?.refresh() }
        poller.start()
        self.poller = poller
        watchPowerSource()
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
    }

    public func beginLiveUpdates() { poller?.addViewer() }
    public func endLiveUpdates() { poller?.removeViewer() }

    /// Plugging the cable in or out shows up at once, whatever the polling interval is.
    private func watchPowerSource() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOPowerSourceCallbackType = { context in
            guard let context else { return }
            let service = Unmanaged<BatteryService>.fromOpaque(context).takeUnretainedValue()
            Task { @MainActor in service.refresh() }
        }
        guard let source = IOPSNotificationCreateRunLoopSource(callback, context)?.takeRetainedValue() else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
        powerSource = source
    }

    public func refresh() {
        guard !isRefreshing else { return }
        isRefreshing = true
        Task.detached(priority: .utility) { [weak self] in
            let reading = Reading.take()
            await self?.apply(reading)
        }
    }

    /// Assigns only what changed: with @Observable every assignment redraws the views that read the property.
    private func apply(_ reading: Reading) {
        isRefreshing = false
        if let new = reading.snapshot, let old = snapshot {
            if new.isVisiblyDifferent(from: old) { snapshot = new }
        } else if (snapshot == nil) != (reading.snapshot == nil) {
            snapshot = reading.snapshot
        }
        update(\.smcState, reading.smc)
        update(\.capabilityProfile, reading.profile)
        update(\.fanSpeeds, reading.fans)
        update(\.daemonInstalled, reading.installed)

        let presence: BatteryPresence = reading.snapshot != nil
            ? .present
            : (reading.hasBatteryHW ? .transientReadFailure : .absent)
        let nextAssessment = BatteryCapabilityResolver.assess(
            batteryPresence: presence,
            smcState: reading.smc,
            profile: reading.profile,
            config: config
        )
        update(\.assessment, nextAssessment)

        let status = reading.status
        let compat = DaemonCompatibilityState.evaluate(daemonInstalled: reading.installed, status: status)
        update(\.daemonCompatibility, compat)
        let isFresh = status.map { $0.daemonRunning && Date().timeIntervalSince($0.updatedAt) < 25 } ?? false
        update(\.daemonRunning, reading.installed && isFresh)
        update(\.daemonNeedsUpdate, compat.requiresUserAction)
        update(\.daemonPID, status?.daemonPID ?? 0)
        update(\.isHeatPaused, daemonRunning && compat == .compatibleV3 && status?.heatPauseActive == true && nextAssessment.allowsSMCWrites)

        if !nextAssessment.allowsSMCWrites {
            update(\.ledError, nil)
            update(\.statusMessage, nextAssessment.modeSubtitle)
            update(\.lastError, daemonRunning ? status?.lastError : nil)
        } else if daemonRunning, let status {
            update(\.statusMessage, status.lastAction)
            update(\.lastError, status.lastError)
            update(\.ledError, status.ledError)
        } else if let snapshot {
            update(\.ledError, nil)
            update(\.statusMessage, daemonInstalled
                ? "Фоновый сервис установлен, но не отвечает."
                : BatteryLimiterEngine.evaluate(
                    config: config,
                    snapshot: snapshot,
                    smcState: smcState,
                    supportsNativeOSChargeLimit: capabilityProfile.supportsNativeOSChargeLimit
                ).statusSummary)
        } else {
            update(\.ledError, nil)
            update(\.statusMessage, "На этом Mac нет батареи")
        }
        updateHistoryIfNeeded()
    }

    private func update<Value: Equatable>(_ path: ReferenceWritableKeyPath<BatteryService, Value>, _ value: Value) {
        if self[keyPath: path] != value { self[keyPath: path] = value }
    }

    // MARK: - History

    private func updateHistoryIfNeeded() {
        guard Date().timeIntervalSince(lastHistoryCheck) >= 1800, let snapshot else { return }
        lastHistoryCheck = Date()
        let daemonRecords = daemonRunning && !daemonNeedsUpdate
        Task.detached(priority: .utility) { [weak self] in
            // The daemon keeps the main file. Without it the app records its own, while it is open.
            if !daemonRecords { BatteryHistory.record(snapshot, to: AppPaths.localBatteryHistoryURL) }
            let merged = BatteryHistory.merged(
                BatteryHistory.load(from: URL(fileURLWithPath: AppPaths.batteryHistoryPath)),
                BatteryHistory.load(from: AppPaths.localBatteryHistoryURL)
            )
            await self?.setHistory(merged)
        }
    }

    private func setHistory(_ samples: [BatteryHistorySample]) { update(\.history, samples) }

    // MARK: - Configuration

    @discardableResult
    public func updateConfig(allowModeSwitchOnly: Bool = false, _ mutate: (inout BatteryLimitConfig) -> Void) -> Bool {
        if !allowModeSwitchOnly && !canControlBattery {
            if daemonCompatibility.requiresUserAction {
                lastError = "Фоновый сервис батареи устарел или не отвечает — обновите или удалите его перед изменением лимита."
            } else {
                lastError = assessment.explanation
            }
            return false
        }
        if allowModeSwitchOnly && !canSwitchControlMode {
            lastError = "Обновите или остановите устаревший фоновый сервис перед переключением режима."
            return false
        }
        var next = config
        mutate(&next)
        next = next.clamped()
        guard next != config else { return true }
        config = next
        // Dragging the slider produces dozens of values; only the last one has to reach the disk.
        configSave?.cancel()
        configSave = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            self?.persistConfig()
        }
        return true
    }

    private static func loadConfig() -> BatteryLimitConfig {
        for url in [
            URL(fileURLWithPath: AppPaths.secureConfigPath),
            URL(fileURLWithPath: AppPaths.legacyConfigPath),
            AppPaths.localConfigFallbackURL
        ] {
            if let data = try? Data(contentsOf: url),
               let config = try? JSONDecoder().decode(BatteryLimitConfig.self, from: data) {
                return config.clamped()
            }
        }
        return .default
    }

    private func persistConfig() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(config) else { return }
        try? FileManager.default.createDirectory(at: AppPaths.userSupportDir, withIntermediateDirectories: true)
        try? data.write(to: AppPaths.localConfigFallbackURL, options: .atomic)
        chmod(AppPaths.localConfigFallbackURL.path, 0o600)

        // Secure user-owned Config/ directory (`0700 <user>:wheel`) allows true atomic tmp + rename (`0600`).
        if FileManager.default.isWritableFile(atPath: AppPaths.secureConfigDir) {
            do {
                let dirFD = try DescriptorFileOps.openDirectoryNoFollow(path: AppPaths.secureConfigDir)
                defer { close(dirFD) }
                try DescriptorFileOps.writeAtomic(
                    data: data,
                    filename: "battery-config.json",
                    inDirectoryFD: dirFD,
                    mode: 0o600
                )
                update(\.lastError, nil)
            } catch {
                lastError = "Не удалось передать настройки фоновому сервису: \(error.localizedDescription)"
            }
        } else if daemonInstalled {
            lastError = "Переустановите фоновый сервис для безопасного хранения настроек (без 0666)."
        }
        refresh()
    }

    // MARK: - Administrator actions

    public func installDaemon() {
        guard !isWorking else { return }
        guard HelperLocator.bundledHelperPath() != nil else { return reportMissingHelper() }
        isWorking = true
        lastError = nil
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                HelperLocator.installDaemonAsAdministrator()
            }.value
            guard let self else { return }
            guard result.succeeded else {
                self.finish(result, cancelled: "Установка отменена.") { _ in }
                return
            }
            self.persistConfig()
            // Verify fresh v3 daemon handshake after install instead of trusting exit code 0 alone (`#06`).
            var confirmedV3 = false
            for _ in 0..<6 {
                try? await Task.sleep(nanoseconds: 500_000_000)
                let reading = await Task.detached(priority: .utility) { Reading.take() }.value
                self.apply(reading)
                if self.daemonCompatibility == .compatibleV3 {
                    confirmedV3 = true
                    break
                }
            }
            self.isWorking = false
            if confirmedV3 {
                self.statusMessage = "Фоновый сервис v\(BatteryDaemonStatus.currentProtocolVersion) установлен (SHA-256 проверен) и подтверждён."
                self.lastError = nil
            } else {
                self.lastError = "Сервис установлен, но пока не подтвердил свежий статус протокола v\(BatteryDaemonStatus.currentProtocolVersion). Нажмите «Обновить чтение» через пару секунд."
            }
        }
    }

    public func uninstallDaemon() {
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.uninstallDaemonAsync()
            } catch {
                self.lastError = error.localizedDescription
            }
        }
    }

    /// Sequential, verifiable daemon uninstall (`#03`): awaits administrator prompt & helper exit code,
    /// throwing `.cancelled` if the user cancels the password prompt or `.failed` if plist/daemon remains.
    public func uninstallDaemonAsync() async throws {
        guard !isWorking else { throw DaemonUninstallError.busy }
        guard let helper = HelperLocator.installedRootHelperPath() ?? HelperLocator.bundledHelperPath() else {
            throw DaemonUninstallError.missingHelper
        }
        isWorking = true
        lastError = nil
        defer { isWorking = false }

        let result = await Task.detached(priority: .userInitiated) {
            HelperLocator.runAsAdministrator(helper, ["uninstall-daemon"])
        }.value

        let reading = await Task.detached(priority: .utility) { Reading.take() }.value
        apply(reading)

        if result.succeeded && !reading.installed {
            statusMessage = "Фоновый сервис удалён, обычная зарядка восстановлена."
            return
        }
        if result.stderr.contains("-128") {
            lastError = DaemonUninstallError.cancelled.localizedDescription
            throw DaemonUninstallError.cancelled
        }
        let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let msg = detail.isEmpty
            ? "Фоновый сервис не удалось полностью удалить (plist всё ещё присутствует)."
            : detail
        lastError = msg
        throw DaemonUninstallError.failed(msg)
    }

    public func applyLimitOnce() {
        guard canControlBattery else {
            lastError = daemonCompatibility.requiresUserAction
                ? "Сначала обновите или удалите несовместимый фоновый сервис."
                : assessment.explanation
            return
        }
        guard let helper = HelperLocator.installedRootHelperPath() ?? HelperLocator.bundledHelperPath() else {
            return reportMissingHelper()
        }
        guard let snapshot else {
            lastError = "На этом Mac нет батареи."
            return
        }
        let action = BatteryLimiterEngine.evaluate(
            config: config,
            snapshot: snapshot,
            smcState: smcState,
            supportsNativeOSChargeLimit: capabilityProfile.supportsNativeOSChargeLimit
        )
        let arguments = action.shouldInhibitCharging
            ? ["inhibit-charging"] + (action.desiredMagSafeLED == .green ? ["--green-led"] : [])
            : ["enable-charging"]
        run(helper, arguments, cancelled: "Команда отменена.") { service in
            service.statusMessage = action.shouldInhibitCharging
                ? "Зарядка приостановлена до следующей команды."
                : "Обычная зарядка включена."
        }
    }

    public func resetSMC() {
        guard let helper = HelperLocator.installedRootHelperPath() ?? HelperLocator.bundledHelperPath() else { return reportMissingHelper() }
        // Update local intent without failing on read-only checks, then invoke authorized `reset` via staged root helper.
        config.enabled = false
        config.topUpOnce = false
        config.heatProtectionEnabled = false
        persistConfig()
        run(helper, ["reset"], cancelled: "Сброс отменён.") { service in
            service.statusMessage = "Ограничения сняты, Mac заряжается как обычно."
        }
    }

    private func reportMissingHelper() {
        lastError = "Не найден helper-модуль macguard-smc внутри приложения."
    }

    private func run(
        _ helper: String, _ arguments: [String], cancelled: String,
        onSuccess: @escaping @MainActor @Sendable (BatteryService) -> Void
    ) {
        guard !isWorking else { return }
        isWorking = true
        lastError = nil
        Task.detached(priority: .userInitiated) { [weak self] in
            let result = HelperLocator.runAsAdministrator(helper, arguments)
            await self?.finish(result, cancelled: cancelled, onSuccess: onSuccess)
        }
    }

    private func finish(_ result: ProcessRunner.Result, cancelled: String, onSuccess: @MainActor (BatteryService) -> Void) {
        isWorking = false
        if result.succeeded {
            onSuccess(self)
        } else if result.stderr.contains("-128") {
            lastError = cancelled
        } else {
            let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            lastError = detail.isEmpty ? "Команда не выполнена." : detail
        }
        refresh()
    }
}
