import Foundation

public enum AppPaths {
    public static let supportDir = "/Library/Application Support/AppCleanerPro"
    public static let configPath = "/Library/Application Support/AppCleanerPro/battery-config.json"
    public static let statusPath = "/Library/Application Support/AppCleanerPro/battery-status.json"
    public static let daemonBinaryPath = "/Library/Application Support/AppCleanerPro/macguard-smc"
    public static let launchDaemonLabel = "com.appcleanerpro.batteryd"
    public static let launchDaemonPlist = "/Library/LaunchDaemons/com.appcleanerpro.batteryd.plist"

    public static var userSupportDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("AppCleanerPro", isDirectory: true)
    }

    public static var historyURL: URL {
        userSupportDir.appendingPathComponent("history.json")
    }

    public static var settingsURL: URL {
        userSupportDir.appendingPathComponent("settings.json")
    }

    public static var lastScanURL: URL {
        userSupportDir.appendingPathComponent("last-scan.json")
    }

    public static var scanHistoryURL: URL {
        userSupportDir.appendingPathComponent("scan-history.json")
    }

    public static var localConfigFallbackURL: URL {
        userSupportDir.appendingPathComponent("battery-config.json")
    }
}

public struct BatteryLimitConfig: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var limitPercent: Int
    public var hysteresisPercent: Int
    public var topUpOnce: Bool
    public var allowDischargeToLimit: Bool
    public var keepLimitDuringSleep: Bool
    public var magsafeGreenLedWhenPaused: Bool
    public var keepLimitOnShutdown: Bool
    public var preventSleepUntilLimit: Bool

    public init(
        enabled: Bool = false,
        limitPercent: Int = 80,
        hysteresisPercent: Int = 3,
        topUpOnce: Bool = false,
        allowDischargeToLimit: Bool = false,
        keepLimitDuringSleep: Bool = true,
        magsafeGreenLedWhenPaused: Bool = true,
        keepLimitOnShutdown: Bool = true,
        preventSleepUntilLimit: Bool = false
    ) {
        self.enabled = enabled
        self.limitPercent = min(100, max(50, limitPercent))
        self.hysteresisPercent = min(10, max(1, hysteresisPercent))
        self.topUpOnce = topUpOnce
        self.allowDischargeToLimit = allowDischargeToLimit
        self.keepLimitDuringSleep = keepLimitDuringSleep
        self.magsafeGreenLedWhenPaused = magsafeGreenLedWhenPaused
        self.keepLimitOnShutdown = keepLimitOnShutdown
        self.preventSleepUntilLimit = preventSleepUntilLimit
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, limitPercent, hysteresisPercent, topUpOnce, allowDischargeToLimit
        case keepLimitDuringSleep, magsafeGreenLedWhenPaused, keepLimitOnShutdown, preventSleepUntilLimit
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        limitPercent = min(100, max(50, try c.decodeIfPresent(Int.self, forKey: .limitPercent) ?? 80))
        hysteresisPercent = min(10, max(1, try c.decodeIfPresent(Int.self, forKey: .hysteresisPercent) ?? 3))
        topUpOnce = try c.decodeIfPresent(Bool.self, forKey: .topUpOnce) ?? false
        allowDischargeToLimit = try c.decodeIfPresent(Bool.self, forKey: .allowDischargeToLimit) ?? false
        keepLimitDuringSleep = try c.decodeIfPresent(Bool.self, forKey: .keepLimitDuringSleep) ?? true
        magsafeGreenLedWhenPaused = try c.decodeIfPresent(Bool.self, forKey: .magsafeGreenLedWhenPaused) ?? true
        keepLimitOnShutdown = try c.decodeIfPresent(Bool.self, forKey: .keepLimitOnShutdown) ?? true
        preventSleepUntilLimit = try c.decodeIfPresent(Bool.self, forKey: .preventSleepUntilLimit) ?? false
    }

    public static let `default` = BatteryLimitConfig()

    public func clamped() -> BatteryLimitConfig {
        BatteryLimitConfig(
            enabled: enabled,
            limitPercent: min(100, max(50, limitPercent)),
            hysteresisPercent: min(10, max(1, hysteresisPercent)),
            topUpOnce: topUpOnce,
            allowDischargeToLimit: allowDischargeToLimit,
            keepLimitDuringSleep: keepLimitDuringSleep,
            magsafeGreenLedWhenPaused: magsafeGreenLedWhenPaused,
            keepLimitOnShutdown: keepLimitOnShutdown,
            preventSleepUntilLimit: preventSleepUntilLimit
        )
    }
}

public struct BatteryDaemonStatus: Codable, Equatable, Sendable {
    public static let currentDaemonVersion = "2.4.0"

    public let daemonRunning: Bool
    public let daemonPID: Int32
    public let updatedAt: Date
    public let activeConfig: BatteryLimitConfig
    public let smcState: SMCChargingState
    public let lastAction: String
    public let lastError: String?
    public let daemonVersion: String?

    public init(
        daemonRunning: Bool,
        daemonPID: Int32,
        updatedAt: Date = Date(),
        activeConfig: BatteryLimitConfig,
        smcState: SMCChargingState,
        lastAction: String,
        lastError: String? = nil,
        daemonVersion: String? = nil
    ) {
        self.daemonRunning = daemonRunning
        self.daemonPID = daemonPID
        self.updatedAt = updatedAt
        self.activeConfig = activeConfig
        self.smcState = smcState
        self.lastAction = lastAction
        self.lastError = lastError
        self.daemonVersion = daemonVersion
    }

    private enum CodingKeys: String, CodingKey {
        case daemonRunning, daemonPID, updatedAt, activeConfig, smcState, lastAction, lastError, daemonVersion
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        daemonRunning = try c.decode(Bool.self, forKey: .daemonRunning)
        daemonPID = try c.decode(Int32.self, forKey: .daemonPID)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        activeConfig = try c.decode(BatteryLimitConfig.self, forKey: .activeConfig)
        smcState = try c.decode(SMCChargingState.self, forKey: .smcState)
        lastAction = try c.decode(String.self, forKey: .lastAction)
        lastError = try c.decodeIfPresent(String.self, forKey: .lastError)
        daemonVersion = try c.decodeIfPresent(String.self, forKey: .daemonVersion)
    }
}

public struct BatteryControlAction: Equatable, Sendable {
    public let shouldInhibitCharging: Bool
    public let shouldInhibitAdapter: Bool
    public let shouldClearTopUp: Bool
    public let desiredMagSafeLED: MagSafeLEDMode
    public let shouldPreventIdleSleep: Bool
    public let statusSummary: String

    public init(
        shouldInhibitCharging: Bool,
        shouldInhibitAdapter: Bool,
        shouldClearTopUp: Bool,
        desiredMagSafeLED: MagSafeLEDMode = .auto,
        shouldPreventIdleSleep: Bool = false,
        statusSummary: String
    ) {
        self.shouldInhibitCharging = shouldInhibitCharging
        self.shouldInhibitAdapter = shouldInhibitAdapter
        self.shouldClearTopUp = shouldClearTopUp
        self.desiredMagSafeLED = desiredMagSafeLED
        self.shouldPreventIdleSleep = shouldPreventIdleSleep
        self.statusSummary = statusSummary
    }
}

public enum BatteryLimiterEngine {
    public static func evaluate(
        config rawConfig: BatteryLimitConfig,
        snapshot: BatterySnapshot,
        smcState: SMCChargingState
    ) -> BatteryControlAction {
        let config = rawConfig.clamped()

        if !config.enabled || config.limitPercent >= 100 {
            let reason = config.enabled
                ? "Лимит установлен на 100% — обычная зарядка"
                : "Лимит зарядки выключен — обычная зарядка"
            return BatteryControlAction(
                shouldInhibitCharging: false,
                shouldInhibitAdapter: false,
                shouldClearTopUp: config.topUpOnce,
                statusSummary: reason
            )
        }

        var clearTopUp = false
        if config.topUpOnce {
            if snapshot.currentCapacity >= 100 || snapshot.fullyCharged || !snapshot.externalConnected {
                clearTopUp = true
            } else {
                return BatteryControlAction(
                    shouldInhibitCharging: false,
                    shouldInhibitAdapter: false,
                    shouldClearTopUp: false,
                    statusSummary: "Разовая дозарядка до 100% (сейчас \(snapshot.currentCapacity)%)"
                )
            }
        }

        let limit = config.limitPercent
        let hysteresisFloor = max(20, limit - config.hysteresisPercent)

        if snapshot.currentCapacity >= limit {
            let canForceDischarge = config.allowDischargeToLimit
                && snapshot.externalConnected
                && snapshot.currentCapacity > limit + 1
                && snapshot.currentCapacity > 25

            if canForceDischarge {
                return BatteryControlAction(
                    shouldInhibitCharging: true,
                    shouldInhibitAdapter: true,
                    shouldClearTopUp: clearTopUp,
                    desiredMagSafeLED: .auto,
                    shouldPreventIdleSleep: false,
                    statusSummary: "Разрядка до лимита \(limit)% (сейчас \(snapshot.currentCapacity)%)"
                )
            } else {
                let desiredLED: MagSafeLEDMode = (config.magsafeGreenLedWhenPaused && snapshot.externalConnected) ? .green : .auto
                let summary = snapshot.externalConnected
                    ? "Удержание на \(limit)% — питание напрямую от адаптера"
                    : "Лимит \(limit)% активен (работа от батареи)"
                return BatteryControlAction(
                    shouldInhibitCharging: true,
                    shouldInhibitAdapter: false,
                    shouldClearTopUp: clearTopUp,
                    desiredMagSafeLED: desiredLED,
                    shouldPreventIdleSleep: false,
                    statusSummary: summary
                )
            }
        }

        if snapshot.currentCapacity <= hysteresisFloor {
            let preventSleep = config.preventSleepUntilLimit && snapshot.externalConnected
            let summary = snapshot.externalConnected
                ? "Зарядка до лимита \(limit)% (сейчас \(snapshot.currentCapacity)%)"
                : "Ожидание подключения адаптера (лимит \(limit)%)"
            return BatteryControlAction(
                shouldInhibitCharging: false,
                shouldInhibitAdapter: false,
                shouldClearTopUp: clearTopUp,
                desiredMagSafeLED: .auto,
                shouldPreventIdleSleep: preventSleep,
                statusSummary: summary
            )
        }

        // Inside hysteresis band: preserve existing chargingInhibited state to prevent micro-cycles.
        let keepInhibited = smcState.chargingInhibited
        let desiredLED: MagSafeLEDMode = (keepInhibited && config.magsafeGreenLedWhenPaused && snapshot.externalConnected) ? .green : .auto
        let preventSleep = (!keepInhibited && config.preventSleepUntilLimit && snapshot.externalConnected)
        let summary = keepInhibited
            ? "Зона гистерезиса \(hysteresisFloor)–\(limit)% — удержание на паузе"
            : "Зарядка до лимита \(limit)% (сейчас \(snapshot.currentCapacity)%)"
        return BatteryControlAction(
            shouldInhibitCharging: keepInhibited,
            shouldInhibitAdapter: false,
            shouldClearTopUp: clearTopUp,
            desiredMagSafeLED: desiredLED,
            shouldPreventIdleSleep: preventSleep,
            statusSummary: summary
        )
    }
}
