import Foundation
import Darwin
import IOKit
import IOKit.pwr_mgt
import SharedCore

private let messageCanSystemSleep: UInt32 = 0xE000_0270
private let messageSystemWillSleep: UInt32 = 0xE000_0280
private let messageSystemWillNotSleep: UInt32 = 0xE000_0290
private let messageSystemHasPoweredOn: UInt32 = 0xE000_0300

/// Root control loop of the charge limiter.
///
/// All state is confined to `queue`: the timer, both signal sources, the config watcher and the IOKit power
/// notifications are delivered there, so nothing here needs a lock.
final class BatteryDaemon: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.appcleanerpro.batteryd", qos: .utility)
    private let pid = getpid()

    private var config = BatteryLimitConfig.default
    private var sleepGate = SleepGate()
    private var appPresence = DaemonAppPresenceTracker(requiredConsecutiveMisses: 2)
    private var capabilityProfile = SMCController.probeCapabilityProfile()
    private var wasHeatPaused = false
    private var lostKeysHandled = false
    private var lastRefresh = Date.distantPast
    private var lastHistoryCheck = Date.distantPast
    private var lastAppCheck = Date.distantPast
    private var appMissingPaused = false
    private var lastWrittenStatus: BatteryDaemonStatus?
    private var idleSleepAssertion: IOPMAssertionID = 0
    private var currentInterval: TimeInterval = 0

    private var timer: DispatchSourceTimer?
    private var configWatcher: DispatchSourceFileSystemObject?
    private var signalSources: [DispatchSourceSignal] = []
    private var rootPowerPort: io_connect_t = 0
    private var powerNotifier: io_object_t = 0
    private var notificationPort: IONotificationPortRef?
    private var batteryNotifier: io_object_t = 0
    private var wasExternalConnected: Bool?

    func run() -> Never {
        try? FileManager.default.createDirectory(atPath: AppPaths.supportDir, withIntermediateDirectories: true)
        queue.async {
            self.registerForPowerEvents()
            self.watchSignals()
            self.watchConfig()
            self.tick(force: true)
        }
        dispatchMain()
    }

    // MARK: - Control loop

    private func tick(force: Bool = false) {
        defer { schedule() }
        // A file caught half-written must not look like "limit switched off", so the last good config stays.
        if let fresh = readConfig() { config = fresh }

        // During a Dark Wake the sleep plan stays in force; see `SleepGate`.
        if sleepGate.isHolding(uptime: ProcessInfo.processInfo.systemUptime) { return }

        // Self-cleanup: if the user deleted AppCleaner Pro.app, restore normal charging and unload daemon.
        if checkAppRemovedAndSelfCleanupIfNeeded() { return }

        guard let battery = BatteryTelemetry.read() else {
            // Without a charge level nobody can tell when 25% is reached: give the adapter back at once.
            var smc = SMCController.readChargingState()
            var recoveryError: String? = "Не удалось прочитать AppleSmartBattery"
            if smc.adapterInhibited {
                let report = SMCController.setAdapterInhibited(false, currentPercent: nil)
                smc = report.stateAfter ?? smc
                if !report.success, let err = report.errorMessage { recoveryError = err }
            }
            publish(smc: smc, action: "Не удалось прочитать данные батареи", error: recoveryError, ledError: nil)
            return
        }

        var smc = SMCController.readChargingState()
        let assessment = BatteryCapabilityResolver.assess(
            hasBattery: true,
            smcState: smc,
            profile: capabilityProfile,
            config: config
        )

        if !assessment.allowsSMCWrites {
            setIdleSleepPrevented(false)
            wasHeatPaused = false
            var transitionError: String?
            if case .lostKeysTransition = assessment.mode, !lostKeysHandled {
                lostKeysHandled = true
                if assessment.allowsAdapterControl && smc.adapterInhibited {
                    let restore = SMCController.setAdapterInhibited(false, currentPercent: nil)
                    if let after = restore.stateAfter { smc = after }
                    if !restore.success { transitionError = restore.errorMessage }
                }
            } else if assessment.mode.isObservation {
                lostKeysHandled = false
            }
            recordHistoryIfNeeded(battery)
            publish(smc: smc, action: assessment.modeSubtitle, error: transitionError, ledError: nil)
            return
        }
        lostKeysHandled = false

        let decision = BatteryLimiterEngine.evaluate(
            config: config,
            snapshot: battery,
            smcState: smc,
            wasHeatPaused: wasHeatPaused,
            supportsNativeOSChargeLimit: capabilityProfile.supportsNativeOSChargeLimit
        )
        wasHeatPaused = decision.isHeatPause

        if decision.shouldClearTopUp && config.topUpOnce {
            config.topUpOnce = false
            saveConfig(config)
        }

        let isRefreshDue = force || Date().timeIntervalSince(lastRefresh) >= 60
        var writeError: String?
        var ledError: String?
        func applyPower(_ report: SMCWriteReport) {
            if let after = report.stateAfter { smc = after }
            if !report.success, writeError == nil { writeError = report.errorMessage }
        }

        if decision.shouldInhibitCharging != smc.chargingInhibited || (isRefreshDue && decision.shouldInhibitCharging) {
            applyPower(SMCController.setChargingInhibited(decision.shouldInhibitCharging))
            if writeError == nil { lastRefresh = Date() }
        }
        if assessment.allowsAdapterControl && decision.shouldInhibitAdapter != smc.adapterInhibited {
            applyPower(SMCController.setAdapterInhibited(decision.shouldInhibitAdapter, currentPercent: battery.currentCapacity))
        }
        // MagSafe LED errors are tracked independently so they NEVER mask charging/adapter status.
        if assessment.allowsMagSafeLED {
            if decision.desiredMagSafeLED == .green {
                if smc.magsafeLEDMode != .green || isRefreshDue {
                    let ledReport = SMCController.setMagSafeLED(.green)
                    if let after = ledReport.stateAfter { smc = after }
                    if !ledReport.success { ledError = ledReport.errorMessage }
                }
            } else if smc.magsafeLEDMode == .green || smc.magsafeLEDMode == .off || force {
                let ledReport = SMCController.setMagSafeLED(.auto)
                if let after = ledReport.stateAfter { smc = after }
                if !ledReport.success { ledError = ledReport.errorMessage }
            }
        }

        setIdleSleepPrevented(decision.shouldPreventIdleSleep)
        recordHistoryIfNeeded(battery)
        let actionText = BatteryStatusFormatter.actionSummary(decision: decision, smcState: smc, writeError: writeError)
        publish(smc: smc, action: actionText, error: writeError, ledError: ledError)
    }

    private func checkAppRemovedAndSelfCleanupIfNeeded() -> Bool {
        guard Date().timeIntervalSince(lastAppCheck) >= 30 else { return appMissingPaused }
        lastAppCheck = Date()
        let userHome = (try? SessionUserResolver.resolveActiveConsoleUser().homePath)
        let installed = DaemonAppPresenceTracker.defaultAppInstalled(userHome: userHome)
        let missingLongEnough = appPresence.recordCheck(appExists: installed)

        if installed {
            if appMissingPaused { appMissingPaused = false }
            return false
        }
        guard missingLongEnough else { return appMissingPaused }

        // Restore normal charging & LED safely without deleting the LaunchDaemon plist
        // (the user may have moved AppCleaner Pro.app to a subfolder).
        if !appMissingPaused {
            appMissingPaused = true
            setIdleSleepPrevented(false)
            let chg = SMCController.setChargingInhibited(false)
            let led = SMCController.setMagSafeLED(.auto)
            wasHeatPaused = false
            publish(
                smc: led.stateAfter ?? chg.stateAfter ?? SMCController.readChargingState(),
                action: "AppCleaner Pro не найден по стандартному пути — обычная зарядка восстановлена (лимит на паузе)",
                error: chg.success ? nil : chg.errorMessage,
                ledError: led.success ? nil : led.errorMessage,
                running: true
            )
        }
        return true
    }

    private func schedule() {
        let external = BatteryTelemetry.isExternalPowerConnected() || lastWrittenStatus?.smcState.adapterInhibited == true
        let interval = DaemonPacing.interval(config: config, externalConnected: external)
        guard interval != currentInterval || timer == nil else { return }
        currentInterval = interval
        timer?.cancel()
        let next = DispatchSource.makeTimerSource(queue: queue)
        // A generous leeway lets macOS merge this wake-up with others, so an idle daemon costs no CPU.
        next.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(Int(interval * 200)))
        next.setEventHandler { [weak self] in self?.tick() }
        next.resume()
        timer = next
    }

    private func publish(
        smc: SMCChargingState,
        action: String,
        error: String?,
        ledError: String? = nil,
        running: Bool = true
    ) {
        let status = BatteryDaemonStatus(
            daemonRunning: running,
            daemonPID: pid,
            updatedAt: Date(),
            activeConfig: config,
            smcState: smc,
            lastAction: action,
            lastError: error,
            ledError: ledError,
            daemonVersion: BatteryDaemonStatus.currentDaemonVersion,
            daemonProtocolVersion: BatteryDaemonStatus.currentProtocolVersion,
            heatPauseActive: wasHeatPaused
        )
        guard DaemonPacing.shouldWriteStatus(previous: lastWrittenStatus, next: status) else { return }
        saveDaemonStatus(status)
        lastWrittenStatus = status
    }

    private func recordHistoryIfNeeded(_ battery: BatterySnapshot) {
        guard Date().timeIntervalSince(lastHistoryCheck) >= 1800 else { return }
        lastHistoryCheck = Date()
        if BatteryHistory.record(battery, to: URL(fileURLWithPath: AppPaths.batteryHistoryPath)) {
            chmod(AppPaths.batteryHistoryPath, 0o644)
        }
    }

    private func setIdleSleepPrevented(_ prevented: Bool) {
        if prevented, idleSleepAssertion == 0 {
            var identifier: IOPMAssertionID = 0
            let result = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "AppCleaner Pro: зарядка до лимита" as CFString,
                &identifier
            )
            if result == kIOReturnSuccess { idleSleepAssertion = identifier }
        } else if !prevented, idleSleepAssertion != 0 {
            IOPMAssertionRelease(idleSleepAssertion)
            idleSleepAssertion = 0
        }
    }

    // MARK: - Sleep, wake and exit

    private func execute(_ plan: PowerTransitionPlan) -> (powerError: String?, ledError: String?) {
        let smcNow = SMCController.readChargingState()
        let assessment = BatteryCapabilityResolver.assess(
            hasBattery: BatteryTelemetry.read() != nil,
            smcState: smcNow,
            profile: capabilityProfile,
            config: config
        )
        // Steady read-only / Apple Native / checking mode: perform ZERO SMC writes on sleep/exit.
        if !assessment.allowsSMCWrites {
            if plan.restoreAdapter && assessment.allowsAdapterControl && smcNow.adapterInhibited {
                let restore = SMCController.setAdapterInhibited(false, currentPercent: nil)
                return (restore.success ? nil : restore.errorMessage, nil)
            }
            return (nil, nil)
        }

        var powerError: String?
        var ledError: String?
        // The adapter goes first: if the process is killed right after, this is the write that matters.
        if plan.restoreAdapter && assessment.allowsAdapterControl {
            let adapterReport = SMCController.setAdapterInhibited(false, currentPercent: nil)
            if !adapterReport.success { powerError = adapterReport.errorMessage }
        }
        let chargeReport = SMCController.setChargingInhibited(plan.inhibitCharging)
        if !chargeReport.success, powerError == nil { powerError = chargeReport.errorMessage }

        if assessment.allowsMagSafeLED {
            let ledReport = SMCController.setMagSafeLED(plan.led)
            if !ledReport.success { ledError = ledReport.errorMessage }
        }
        return (powerError, ledError)
    }

    fileprivate func handlePowerMessage(_ type: UInt32, argument: UnsafeMutableRawPointer?) {
        switch type {
        case messageCanSystemSleep:
            IOAllowPowerChange(rootPowerPort, Int(bitPattern: argument))
        case messageSystemWillSleep:
            setIdleSleepPrevented(false)
            if let fresh = readConfig() { config = fresh }
            let plan = PowerTransitionPolicy.beforeSleep(
                config: config,
                smcState: SMCController.readChargingState(),
                wasHeatPaused: wasHeatPaused,
                supportsNativeOSChargeLimit: capabilityProfile.supportsNativeOSChargeLimit
            )
            let errs = execute(plan)
            if !plan.inhibitCharging { wasHeatPaused = false }
            if plan.holdDuringDarkWake {
                sleepGate.willSleep(uptime: ProcessInfo.processInfo.systemUptime)
            } else {
                sleepGate.didWake()
            }
            if let summary = plan.summary {
                publish(smc: SMCController.readChargingState(), action: summary, error: errs.powerError, ledError: errs.ledError)
            }
            IOAllowPowerChange(rootPowerPort, Int(bitPattern: argument))
        case messageSystemWillNotSleep, messageSystemHasPoweredOn:
            sleepGate.didWake()
            // Re-probe SMC capabilities on wake in case firmware or OS changed.
            capabilityProfile = SMCController.probeCapabilityProfile()
            tick(force: true)
        default:
            break
        }
    }

    private func terminate() {
        setIdleSleepPrevented(false)
        if let fresh = readConfig() { config = fresh }
        let plan = PowerTransitionPolicy.beforeExit(
            config: config,
            percent: BatteryTelemetry.read()?.currentCapacity,
            smcState: SMCController.readChargingState(),
            supportsNativeOSChargeLimit: capabilityProfile.supportsNativeOSChargeLimit
        )
        let errs = execute(plan)
        wasHeatPaused = false
        publish(
            smc: SMCController.readChargingState(),
            action: plan.summary ?? "Сервис остановлен",
            error: errs.powerError,
            ledError: errs.ledError,
            running: false
        )

        if batteryNotifier != 0 { IOObjectRelease(batteryNotifier) }
        if powerNotifier != 0 { IODeregisterForSystemPower(&powerNotifier) }
        if let port = notificationPort { IONotificationPortDestroy(port) }
        if rootPowerPort != 0 { IOServiceClose(rootPowerPort) }
        exit(0)
    }

    // MARK: - Event sources

    private func registerForPowerEvents() {
        let callback: IOServiceInterestCallback = { context, _, type, argument in
            guard let context else { return }
            Unmanaged<BatteryDaemon>.fromOpaque(context).takeUnretainedValue().handlePowerMessage(type, argument: argument)
        }
        // `self` lives until exit(): `run()` never returns.
        rootPowerPort = IORegisterForSystemPower(
            Unmanaged.passUnretained(self).toOpaque(), &notificationPort, callback, &powerNotifier
        )
        if rootPowerPort != 0, let port = notificationPort {
            IONotificationPortSetDispatchQueue(port, queue)
            watchPowerAdapter(port: port)
        }
    }

    /// Plugging the cable in or out is handled at once instead of waiting for the next tick.
    private func watchPowerAdapter(port: IONotificationPortRef) {
        guard let matching = IOServiceMatching("AppleSmartBattery") else { return }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else { return }
        defer { IOObjectRelease(service) }
        let callback: IOServiceInterestCallback = { context, _, _, _ in
            guard let context else { return }
            Unmanaged<BatteryDaemon>.fromOpaque(context).takeUnretainedValue().adapterMayHaveChanged()
        }
        _ = IOServiceAddInterestNotification(
            port, service, kIOGeneralInterest, callback, Unmanaged.passUnretained(self).toOpaque(), &batteryNotifier
        )
    }

    private func adapterMayHaveChanged() {
        let connected = BatteryTelemetry.isExternalPowerConnected()
        guard connected != wasExternalConnected else { return }
        wasExternalConnected = connected
        tick()
    }

    private func watchSignals() {
        for number in [SIGTERM, SIGINT] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: queue)
            source.setEventHandler { [weak self] in self?.terminate() }
            source.resume()
            signalSources.append(source)
        }
    }

    /// Reacts to atomic config replacement inside `Config/` immediately, making a rare idle tick acceptable.
    private func watchConfig() {
        let watchPath = FileManager.default.fileExists(atPath: AppPaths.secureConfigDir)
            ? AppPaths.secureConfigDir
            : AppPaths.configPath
        let descriptor = open(watchPath, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .extend, .delete, .rename], queue: queue
        )
        source.setEventHandler { [weak self] in
            guard let self, let current = self.configWatcher else { return }
            if !current.data.isDisjoint(with: [.delete, .rename]) {
                current.cancel()
                self.configWatcher = nil
                self.queue.asyncAfter(deadline: .now() + 1) { self.watchConfig() }
            }
            self.queue.asyncAfter(deadline: .now() + 0.15) { self.tick() }
        }
        source.setCancelHandler { close(descriptor) }
        configWatcher = source
        source.resume()
    }
}
