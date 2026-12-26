import Foundation

/// Hard limits that every SMC write goes through, regardless of who asked for it.
public enum SMCSafetyPolicy {
    /// At or below this charge the adapter must never be switched off (CHIE / CH0I).
    public static let adapterCutoffPercent = 25

    /// An unknown charge level counts as unsafe.
    public static func mayInhibitAdapter(percent: Int?) -> Bool {
        guard let percent else { return false }
        return percent > adapterCutoffPercent && percent <= 100
    }

    public static func adapterRefusalMessage(percent: Int?) -> String {
        guard let percent else {
            return "Защита батареи: заряд не удалось прочитать, поэтому отключать адаптер нельзя."
        }
        return "Защита батареи: отключение адаптера запрещено при заряде ≤ \(adapterCutoffPercent)% (сейчас \(percent)%)."
    }
}

/// What the daemon must leave in the SMC before the Mac sleeps or the daemon exits.
/// Charging, adapter, and LED states are ALWAYS set explicitly so a temporary thermal pause can never remain stuck.
public struct PowerTransitionPlan: Equatable, Sendable {
    public let inhibitCharging: Bool
    /// Always true when the adapter was switched off: nobody will be there to switch it back on.
    public let restoreAdapter: Bool
    public let led: MagSafeLEDMode
    /// True only when keeping a charging pause across Dark Wakes.
    public let holdDuringDarkWake: Bool
    public let summary: String?

    public init(
        inhibitCharging: Bool,
        restoreAdapter: Bool,
        led: MagSafeLEDMode,
        holdDuringDarkWake: Bool = false,
        summary: String?
    ) {
        self.inhibitCharging = inhibitCharging
        self.restoreAdapter = restoreAdapter
        self.led = led
        self.holdDuringDarkWake = holdDuringDarkWake
        self.summary = summary
    }
}

public enum PowerTransitionPolicy {
    /// Computes the explicit SMC target state before macOS enters sleep.
    /// Never leaves charging inhibited when the limit is disabled, `keepLimitDuringSleep == false`,
    /// or Apple Native OS mode is active — even if a thermal pause was active immediately before sleep.
    public static func beforeSleep(
        config: BatteryLimitConfig,
        smcState: SMCChargingState,
        wasHeatPaused: Bool = false,
        supportsNativeOSChargeLimit: Bool = false
    ) -> PowerTransitionPlan {
        let appleNative = supportsNativeOSChargeLimit && config.controlMode == .appleNative
        guard !appleNative, config.isLimitActive, config.keepLimitDuringSleep else {
            let reason: String?
            if wasHeatPaused {
                reason = "Сон: тепловая пауза снята — обычная зарядка восстановлена"
            } else if smcState.chargingInhibited || smcState.adapterInhibited {
                reason = "Сон: обычная зарядка восстановлена"
            } else {
                reason = nil
            }
            return PowerTransitionPlan(
                inhibitCharging: false,
                restoreAdapter: smcState.adapterInhibited,
                led: .auto,
                holdDuringDarkWake: false,
                summary: reason
            )
        }
        return PowerTransitionPlan(
            inhibitCharging: true,
            restoreAdapter: smcState.adapterInhibited,
            led: config.magsafeGreenLedWhenPaused ? .green : .auto,
            holdDuringDarkWake: true,
            summary: "Сон: зарядка аппаратно остановлена (лимит \(config.limitPercent)%)"
        )
    }

    /// With macOS switched off nothing watches the percentage, so only a pause that is ALREADY active
    /// in the hysteresis band OR has strictly reached `limitPercent` is kept (`#21`).
    /// Never newly triggers a charging pause inside the hysteresis band on daemon `SIGTERM`!
    public static func beforeExit(
        config: BatteryLimitConfig,
        percent: Int?,
        smcState: SMCChargingState,
        supportsNativeOSChargeLimit: Bool = false
    ) -> PowerTransitionPlan {
        let appleNative = supportsNativeOSChargeLimit && config.controlMode == .appleNative
        let keepPaused: Bool = {
            guard let pct = percent else { return false }
            if pct >= config.limitPercent { return true }
            return smcState.chargingInhibited && pct > config.resumePercent
        }()
        if !appleNative, config.isLimitActive, config.keepLimitOnShutdown, keepPaused {
            return PowerTransitionPlan(
                inhibitCharging: true,
                restoreAdapter: smcState.adapterInhibited,
                led: config.magsafeGreenLedWhenPaused ? .green : .auto,
                holdDuringDarkWake: false,
                summary: "Выключение Mac: пауза на лимите сохранена в SMC"
            )
        }
        return PowerTransitionPlan(
            inhibitCharging: false,
            restoreAdapter: smcState.adapterInhibited,
            led: .auto,
            holdDuringDarkWake: false,
            summary: "Сервис остановлен — обычная зарядка восстановлена"
        )
    }
}

/// Tracks sleep so that the control loop does not re-enable charging during a Dark Wake.
public struct SleepGate: Equatable, Sendable {
    /// If a wake message is lost, normal control returns after this much *awake* time.
    public static let maximumAwakeSeconds: TimeInterval = 180

    private var sleepStartedAt: TimeInterval?

    public init() {}

    /// - Parameter uptime: `ProcessInfo.systemUptime`, which does not advance while the Mac sleeps.
    public mutating func willSleep(uptime: TimeInterval) { sleepStartedAt = uptime }
    public mutating func didWake() { sleepStartedAt = nil }

    public mutating func isHolding(uptime: TimeInterval) -> Bool {
        guard let started = sleepStartedAt else { return false }
        if uptime - started > Self.maximumAwakeSeconds {
            sleepStartedAt = nil
            return false
        }
        return true
    }
}

/// Detects when the user has uninstalled `/Applications/AppCleaner Pro.app` so the root battery daemon
/// restores normal charging and unloads itself instead of staying orphaned.
/// Requires `requiredConsecutiveMisses` consecutive checks (default 2) so an atomic app upgrade swap never triggers cleanup.
public struct DaemonAppPresenceTracker: Equatable, Sendable {
    public let requiredConsecutiveMisses: Int
    public private(set) var consecutiveMisses: Int = 0

    public init(requiredConsecutiveMisses: Int = 2) {
        self.requiredConsecutiveMisses = max(1, requiredConsecutiveMisses)
    }

    /// Returns `true` when the app has been missing long enough to trigger daemon self-cleanup.
    public mutating func recordCheck(appExists: Bool) -> Bool {
        if appExists {
            consecutiveMisses = 0
            return false
        }
        consecutiveMisses += 1
        return consecutiveMisses >= requiredConsecutiveMisses
    }

    public static func defaultAppInstalled(
        userHome: String? = nil,
        recordedAppPath: String? = nil,
        exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> Bool {
        var candidates = ["/Applications/AppCleaner Pro.app"]
        if let userHome, !userHome.isEmpty {
            candidates.append("\(userHome)/Applications/AppCleaner Pro.app")
        }
        if let recordedAppPath,
           recordedAppPath.hasPrefix("/"),
           recordedAppPath.hasSuffix(".app"),
           !recordedAppPath.contains("..") {
            candidates.append(recordedAppPath)
        }
        return candidates.contains(where: exists)
    }
}

/// Decides how often the daemon has to look at the battery and when its status file is worth rewriting.
public enum DaemonPacing {
    public static let activeInterval: TimeInterval = 5
    public static let idleInterval: TimeInterval = 15
    /// The app treats a status older than 25 seconds as "daemon not responding".
    public static let statusHeartbeat: TimeInterval = 15

    public static func interval(config: BatteryLimitConfig, externalConnected: Bool) -> TimeInterval {
        let hasWork = config.isLimitActive || config.topUpOnce || config.heatProtectionEnabled
        return hasWork && externalConnected ? activeInterval : idleInterval
    }

    public static func shouldWriteStatus(
        previous: BatteryDaemonStatus?,
        next: BatteryDaemonStatus
    ) -> Bool {
        guard let previous else { return true }
        if next.updatedAt.timeIntervalSince(previous.updatedAt) >= statusHeartbeat - 1 { return true }
        return previous.lastAction != next.lastAction
            || previous.lastError != next.lastError
            || previous.ledError != next.ledError
            || previous.activeConfig != next.activeConfig
            || previous.smcState != next.smcState
            || previous.heatPauseActive != next.heatPauseActive
            || previous.daemonRunning != next.daemonRunning
            || previous.daemonProtocolVersion != next.daemonProtocolVersion
    }
}
