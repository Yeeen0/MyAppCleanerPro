import Foundation
import Darwin
import IOKit
import IOKit.pwr_mgt
import SharedCore

private let messageCanSystemSleep: UInt32 = 0xE000_0270
private let messageSystemWillSleep: UInt32 = 0xE000_0280
private let messageSystemWillNotSleep: UInt32 = 0xE000_0290
private let messageSystemHasPoweredOn: UInt32 = 0xE000_0300

/// Root control loop of the charge limiter (`#04`, `#05`, `#21`, `#22`).
///
/// All state is confined to `queue`: the timer, both signal sources, the config watcher and the IOKit power
/// notifications are delivered there, so nothing here needs a lock.
/// EVERY hardware write is routed through `SMCWriteAuthorizer`.
final class BatteryDaemon: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.appcleanerpro.batteryd", qos: .utility)
    private let pid = getpid()

    private var config = BatteryLimitConfig.default
    private var sleepGate = SleepGate()
    private var appPresence = DaemonAppPresenceTracker(requiredConsecutiveMisses: 2)
    private var capabilityProfile = SMCController.probeCapabilityProfile()
    private var wasHeatPaused = false
    /// Tracks whether this daemon owns an active SMC hold (charging/adapter/LED) that needs verified release on mode exit.
    private var ownsActiveHold = false
    /// Prevents repeated write loops when a lost-keys recovery fails; reset only on wake or config change.
    private var lostKeysRecoveryAttempted = false
    private var lastTransitionError: String?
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
        let prevConfig = config
        // A file caught half-written must not look like "limit switched off", so the last good config stays.
        if let fresh = readConfig() { config = fresh }
        if config != prevConfig {
            lostKeysRecoveryAttempted = false
            lastTransitionError = nil
        }

        // During a Dark Wake the sleep plan stays in force; see `SleepGate`.
        if sleepGate.isHolding(uptime: ProcessInfo.processInfo.systemUptime) { return }

        // Self-pause if AppCleaner Pro.app was removed (never deletes plist; keeps heartbeat fresh).
        if checkAppRemovedAndPauseIfNeeded() { return }

        let hasBatteryHW = BatteryTelemetry.hasInternalBattery()
        guard let battery = BatteryTelemetry.read() else {
            // Release any idle sleep assertion immediately so Mac doesn't stay awake on telemetry error (`#05`).
            setIdleSleepPrevented(false)
            wasHeatPaused = false
            var smc = SMCController.readChargingState()
            let presence: BatteryPresence = hasBatteryHW ? .transientReadFailure : .absent
            let assessment = BatteryCapabilityResolver.assess(
                batteryPresence: presence,
                smcState: smc,
                profile: capabilityProfile,
                config: config
            )
            // ONLY recover adapter if we physically have a battery AND held an active adapter inhibit (`#05`).
            var recoveryError: String? = hasBatteryHW ? "Не удалось прочитать AppleSmartBattery" : nil
            if hasBatteryHW && smc.adapterInhibited && capabilityProfile.supportsAdapterControl {
                let report = SMCController.setAdapterInhibited(false, currentPercent: nil)
                smc = report.stateAfter ?? smc
                if !report.success, let err = report.errorMessage { recoveryError = err }
            }
            publish(smc: smc, action: assessment.modeSubtitle, error: recoveryError, ledError: nil)
            return
        }

        var smc = SMCController.readChargingState()
        let assessment = BatteryCapabilityResolver.assess(
            batteryPresence: .present,
            smcState: smc,
            profile: capabilityProfile,
            config: config
        )

        if !assessment.allowsSMCWrites {
            setIdleSleepPrevented(false)
            wasHeatPaused = false

            // #04: Transitioning into Apple Native while an own hold (Auto-Discharge / pause) is active:
            // verify adapter release FIRST, then charging release, then LED auto via `SMCWriteAuthorizer`!
            if case .appleNative = assessment.mode, assessment.requiresHoldReleaseBeforeNative {
                let err = releaseActiveHolds(assessment: assessment, smc: &smc)
                let stillHeld = smc.adapterInhibited || smc.chargingInhibited
                if !stillHeld && err == nil {
                    ownsActiveHold = false
                    lastTransitionError = nil
                } else {
                    lastTransitionError = err ?? "Не удалось подтвердить снятие удержания SMC перед переходом в Apple Native."
                }
                recordHistoryIfNeeded(battery)
                let summary = lastTransitionError != nil
                    ? "Ошибка снятия удержания SMC перед переходом в Apple Native"
                    : "Системный режим macOS (Apple Native)"
                publish(smc: smc, action: summary, error: lastTransitionError, ledError: nil)
                return
            }

            // #04/#05: Lost keys while SMC still reports an active hold — run verified one-shot adapter restore,
            // preserving error until read-back confirms `!smc.adapterInhibited`.
            if case .lostKeysTransition = assessment.mode {
                if !lostKeysRecoveryAttempted {
                    lostKeysRecoveryAttempted = true
                    if SMCWriteAuthorizer.authorize(
                        intent: .releaseAdapter,
                        assessment: assessment,
                        smcState: smc,
                        profile: capabilityProfile,
                        ownsActiveHold: ownsActiveHold
                    ).isAllowed {
                        let restore = SMCController.setAdapterInhibited(false, currentPercent: nil)
                        if let after = restore.stateAfter { smc = after }
                        if restore.success && !smc.adapterInhibited {
                            ownsActiveHold = false
                            lastTransitionError = nil
                        } else {
                            lastTransitionError = restore.errorMessage ?? "Read-back показал, что запрет адаптера ещё активен."
                        }
                    } else if smc.adapterInhibited || smc.chargingInhibited {
                        lastTransitionError = "Ключи SMC недоступны для снятия активного ограничения."
                    }
                }
                recordHistoryIfNeeded(battery)
                publish(smc: smc, action: assessment.modeSubtitle, error: lastTransitionError, ledError: nil)
                return
            }

            if assessment.mode.isObservation {
                lostKeysRecoveryAttempted = false
                lastTransitionError = nil
                ownsActiveHold = false
            }
            recordHistoryIfNeeded(battery)
            publish(smc: smc, action: assessment.modeSubtitle, error: lastTransitionError, ledError: nil)
            return
        }

        lostKeysRecoveryAttempted = false
        lastTransitionError = nil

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

        // 1. Charging inhibit / release via SMCWriteAuthorizer
        if decision.shouldInhibitCharging != smc.chargingInhibited || (isRefreshDue && decision.shouldInhibitCharging) {
            let intent: SMCWriteIntent = decision.shouldInhibitCharging ? .inhibitCharging : .releaseCharging
            switch SMCWriteAuthorizer.authorize(intent: intent, assessment: assessment, smcState: smc, profile: capabilityProfile, ownsActiveHold: ownsActiveHold) {
            case .allow:
                applyPower(SMCController.setChargingInhibited(decision.shouldInhibitCharging))
                if writeError == nil {
                    lastRefresh = Date()
                    if decision.shouldInhibitCharging { ownsActiveHold = true }
                }
            case .deny(let reason):
                writeError = reason
            case .skipNoOp:
                break
            }
        }

        // #21: On charging write failure, re-probe capabilityProfile and ABORT dependent adapter/LED writes for this tick!
        if writeError != nil {
            capabilityProfile = SMCController.probeCapabilityProfile()
            setIdleSleepPrevented(false)
            recordHistoryIfNeeded(battery)
            let actionText = BatteryStatusFormatter.actionSummary(decision: decision, smcState: smc, writeError: writeError)
            publish(smc: smc, action: actionText, error: writeError, ledError: nil)
            return
        }

        // 2. Adapter inhibit / release via SMCWriteAuthorizer
        if decision.shouldInhibitAdapter != smc.adapterInhibited {
            let intent: SMCWriteIntent = decision.shouldInhibitAdapter
                ? .inhibitAdapter(percent: battery.currentCapacity)
                : .releaseAdapter
            switch SMCWriteAuthorizer.authorize(intent: intent, assessment: assessment, smcState: smc, profile: capabilityProfile, ownsActiveHold: ownsActiveHold) {
            case .allow:
                applyPower(SMCController.setAdapterInhibited(decision.shouldInhibitAdapter, currentPercent: battery.currentCapacity))
                if writeError == nil && decision.shouldInhibitAdapter { ownsActiveHold = true }
            case .deny(let reason):
                if decision.shouldInhibitAdapter { writeError = reason }
            case .skipNoOp:
                break
            }
        }

        if !smc.chargingInhibited && !smc.adapterInhibited {
            ownsActiveHold = false
        }

        // 3. MagSafe LED errors are tracked independently so they NEVER mask charging/adapter status.
        if writeError == nil && assessment.allowsMagSafeLED {
            if decision.desiredMagSafeLED == .green {
                if smc.magsafeLEDMode != .green || isRefreshDue {
                    if SMCWriteAuthorizer.authorize(intent: .setLED(.green), assessment: assessment, smcState: smc, profile: capabilityProfile, ownsActiveHold: ownsActiveHold).isAllowed {
                        let ledReport = SMCController.setMagSafeLED(.green)
                        if let after = ledReport.stateAfter { smc = after }
                        if !ledReport.success { ledError = ledReport.errorMessage }
                    }
                }
            } else if smc.magsafeLEDMode == .green || smc.magsafeLEDMode == .off || force {
                if SMCWriteAuthorizer.authorize(intent: .setLED(.auto), assessment: assessment, smcState: smc, profile: capabilityProfile, ownsActiveHold: ownsActiveHold).isAllowed {
                    let ledReport = SMCController.setMagSafeLED(.auto)
                    if let after = ledReport.stateAfter { smc = after }
                    if !ledReport.success { ledError = ledReport.errorMessage }
                }
            }
        }

        setIdleSleepPrevented(decision.shouldPreventIdleSleep && writeError == nil)
        recordHistoryIfNeeded(battery)
        let actionText = BatteryStatusFormatter.actionSummary(decision: decision, smcState: smc, writeError: writeError)
        publish(smc: smc, action: actionText, error: writeError, ledError: ledError)
    }

    /// Releases adapter first, then charging, then LED `.auto`, strictly gated by `SMCWriteAuthorizer`.
    private func releaseActiveHolds(assessment: BatteryCapabilityAssessment, smc: inout SMCChargingState) -> String? {
        var firstError: String?
        if SMCWriteAuthorizer.authorize(intent: .releaseAdapter, assessment: assessment, smcState: smc, profile: capabilityProfile, ownsActiveHold: true).isAllowed {
            let r = SMCController.setAdapterInhibited(false, currentPercent: nil)
            if let after = r.stateAfter { smc = after }
            if !r.success { firstError = r.errorMessage }
        }
        if SMCWriteAuthorizer.authorize(intent: .releaseCharging, assessment: assessment, smcState: smc, profile: capabilityProfile, ownsActiveHold: true).isAllowed {
            let r = SMCController.setChargingInhibited(false)
            if let after = r.stateAfter { smc = after }
            if !r.success && firstError == nil { firstError = r.errorMessage }
        }
        if SMCWriteAuthorizer.authorize(intent: .setLED(.auto), assessment: assessment, smcState: smc, profile: capabilityProfile, ownsActiveHold: true).isAllowed {
            let r = SMCController.setMagSafeLED(.auto)
            if let after = r.stateAfter { smc = after }
        }
        return firstError
    }

    private func checkAppRemovedAndPauseIfNeeded() -> Bool {
        let shouldProbeNow = Date().timeIntervalSince(lastAppCheck) >= 30
        if shouldProbeNow {
            lastAppCheck = Date()
            let userHome = (try? SessionUserResolver.resolveActiveConsoleUser().homePath)
            let installed = DaemonAppPresenceTracker.defaultAppInstalled(userHome: userHome)
            let missingLongEnough = appPresence.recordCheck(appExists: installed)

            if installed {
                if appMissingPaused { appMissingPaused = false }
                return false
            }
            if !missingLongEnough {
                return appMissingPaused
            }
            if !appMissingPaused {
                appMissingPaused = true
                setIdleSleepPrevented(false)
                wasHeatPaused = false
                var smc = SMCController.readChargingState()
                let assessment = BatteryCapabilityResolver.assess(
                    batteryPresence: BatteryTelemetry.hasInternalBattery() ? .present : .absent,
                    smcState: smc,
                    profile: capabilityProfile,
                    config: config
                )
                // Release adapter FIRST, then charging, then LED strictly through `SMCWriteAuthorizer` (`#04`/`#05`).
                let err = releaseActiveHolds(assessment: assessment, smc: &smc)
                if !smc.adapterInhibited && !smc.chargingInhibited { ownsActiveHold = false }
                publish(
                    smc: smc,
                    action: "AppCleaner Pro не найден по стандартному пути — обычная зарядка восстановлена (лимит на паузе)",
                    error: err,
                    ledError: nil,
                    running: true
                )
                return true
            }
        }
        if appMissingPaused {
            // Keep heartbeat fresh while paused so UI sees live daemon status instead of "unresponsive" (`#22`).
            publish(
                smc: SMCController.readChargingState(),
                action: "AppCleaner Pro не найден по стандартному пути — лимит на паузе",
                error: nil,
                ledError: nil,
                running: true
            )
            return true
        }
        return false
    }

    private func schedule() {
        let external = BatteryTelemetry.isExternalPowerConnected() || lastWrittenStatus?.smcState.adapterInhibited == true
        let interval = DaemonPacing.interval(config: config, externalConnected: external)
        guard interval != currentInterval || timer == nil else { return }
        currentInterval = interval
        timer?.cancel()
        let next = DispatchSource.makeTimerSource(queue: queue)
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

    private func execute(_ plan: PowerTransitionPlan) -> (smc: SMCChargingState, powerError: String?, ledError: String?, executed: Bool) {
        var smcNow = SMCController.readChargingState()
        let presence: BatteryPresence = BatteryTelemetry.hasInternalBattery()
            ? (BatteryTelemetry.read() != nil ? .present : .transientReadFailure)
            : .absent
        let assessment = BatteryCapabilityResolver.assess(
            batteryPresence: presence,
            smcState: smcNow,
            profile: capabilityProfile,
            config: config
        )

        var powerError: String?
        var ledError: String?
        var wroteAnything = false

        // 1. Always restore adapter FIRST if authorized.
        if plan.restoreAdapter {
            if SMCWriteAuthorizer.authorize(intent: .releaseAdapter, assessment: assessment, smcState: smcNow, profile: capabilityProfile, ownsActiveHold: ownsActiveHold).isAllowed {
                let r = SMCController.setAdapterInhibited(false, currentPercent: nil)
                if let after = r.stateAfter { smcNow = after }
                wroteAnything = true
                if !r.success { powerError = r.errorMessage }
            }
        }

        // 2. Charging state via SMCWriteAuthorizer (zero writes in steady observation / noBattery / checking / Native without hold).
        let chargeIntent: SMCWriteIntent = plan.inhibitCharging ? .inhibitCharging : .releaseCharging
        if SMCWriteAuthorizer.authorize(intent: chargeIntent, assessment: assessment, smcState: smcNow, profile: capabilityProfile, ownsActiveHold: ownsActiveHold).isAllowed {
            let r = SMCController.setChargingInhibited(plan.inhibitCharging)
            if let after = r.stateAfter { smcNow = after }
            wroteAnything = true
            if !r.success && powerError == nil { powerError = r.errorMessage }
        }

        // 3. LED via SMCWriteAuthorizer (only if charging transition succeeded).
        if powerError == nil {
            if SMCWriteAuthorizer.authorize(intent: .setLED(plan.led), assessment: assessment, smcState: smcNow, profile: capabilityProfile, ownsActiveHold: ownsActiveHold).isAllowed {
                let r = SMCController.setMagSafeLED(plan.led)
                if let after = r.stateAfter { smcNow = after }
                wroteAnything = true
                if !r.success { ledError = r.errorMessage }
            }
        }
        return (smcNow, powerError, ledError, wroteAnything)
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
            let outcome = execute(plan)
            if !plan.inhibitCharging { wasHeatPaused = false }
            // #21: Engage SleepGate ONLY when charging pause was actually confirmed by SMC read-back!
            if plan.holdDuringDarkWake && outcome.powerError == nil && outcome.smc.chargingInhibited {
                sleepGate.willSleep(uptime: ProcessInfo.processInfo.systemUptime)
            } else {
                sleepGate.didWake()
            }
            if let summary = plan.summary, outcome.executed || outcome.powerError != nil {
                let actualSummary = outcome.powerError != nil
                    ? "Сон: ошибка записи SMC (\(outcome.powerError ?? ""))"
                    : summary
                publish(smc: outcome.smc, action: actualSummary, error: outcome.powerError, ledError: outcome.ledError)
            }
            IOAllowPowerChange(rootPowerPort, Int(bitPattern: argument))
        case messageSystemWillNotSleep, messageSystemHasPoweredOn:
            sleepGate.didWake()
            lostKeysRecoveryAttempted = false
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
        let outcome = execute(plan)
        wasHeatPaused = false
        let finalSummary: String = {
            if let err = outcome.powerError {
                return "Остановка сервиса: ошибка SMC (\(err))"
            }
            if !outcome.executed {
                return "Сервис остановлен (без изменений SMC)"
            }
            return plan.summary ?? "Сервис остановлен"
        }()
        publish(
            smc: outcome.smc,
            action: finalSummary,
            error: outcome.powerError,
            ledError: outcome.ledError,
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
        rootPowerPort = IORegisterForSystemPower(
            Unmanaged.passUnretained(self).toOpaque(), &notificationPort, callback, &powerNotifier
        )
        if rootPowerPort != 0, let port = notificationPort {
            IONotificationPortSetDispatchQueue(port, queue)
            watchPowerAdapter(port: port)
        }
    }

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
