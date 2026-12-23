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
public struct PowerTransitionPlan: Equatable, Sendable {
    /// `nil` leaves the charging flag exactly as it is.
    public let inhibitCharging: Bool?
    /// Always true when the adapter was switched off: nobody will be there to switch it back on.
    public let restoreAdapter: Bool
    public let led: MagSafeLEDMode?
    public let summary: String?
}

public enum PowerTransitionPolicy {
    public static func beforeSleep(config: BatteryLimitConfig, smcState: SMCChargingState) -> PowerTransitionPlan {
        guard config.isLimitActive, config.keepLimitDuringSleep else {
            return PowerTransitionPlan(inhibitCharging: nil, restoreAdapter: smcState.adapterInhibited, led: nil, summary: nil)
        }
        return PowerTransitionPlan(
            inhibitCharging: true,
            restoreAdapter: smcState.adapterInhibited,
            led: config.magsafeGreenLedWhenPaused ? .green : nil,
            summary: "Сон: зарядка аппаратно остановлена (лимит \(config.limitPercent)%)"
        )
    }

    /// With macOS switched off nothing watches the percentage, so only a pause that the limit has already
    /// reached is kept. Below the resume threshold charging is released, otherwise a Mac shut down at 10%
    /// would stay at 10% no matter how long it is plugged in.
    public static func beforeExit(
        config: BatteryLimitConfig,
        percent: Int?,
        smcState: SMCChargingState
    ) -> PowerTransitionPlan {
        let reachedLimit = percent.map { $0 > config.resumePercent } ?? false
        if config.isLimitActive, config.keepLimitOnShutdown, reachedLimit {
            return PowerTransitionPlan(
                inhibitCharging: true,
                restoreAdapter: smcState.adapterInhibited,
                led: config.magsafeGreenLedWhenPaused ? .green : nil,
                summary: "Выключение Mac: пауза на лимите сохранена в SMC"
            )
        }
        return PowerTransitionPlan(
            inhibitCharging: false,
            restoreAdapter: smcState.adapterInhibited,
            led: .auto,
            summary: "Сервис остановлен — обычная зарядка восстановлена"
        )
    }
}

/// Tracks sleep so that the control loop does not re-enable charging during a Dark Wake.
///
/// A Dark Wake lets timers run for a few seconds without a "has powered on" message. A tick at that moment
/// used to see "below the limit", switch charging on, and the Mac fell asleep again with nobody watching.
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
            || previous.activeConfig != next.activeConfig
            || previous.smcState != next.smcState
            || previous.heatPauseActive != next.heatPauseActive
            || previous.daemonRunning != next.daemonRunning
    }
}
