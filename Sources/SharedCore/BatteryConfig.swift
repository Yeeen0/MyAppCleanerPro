import Foundation

public enum AppPaths {
    public static let supportDir = "/Library/Application Support/AppCleanerPro"
    public static let quarantineDir = "/Library/Application Support/AppCleanerPro/Quarantine"
    public static let runDir = "/Library/Application Support/AppCleanerPro/Run"
    public static let secureConfigDir = "/Library/Application Support/AppCleanerPro/Config"
    public static let secureConfigPath = "/Library/Application Support/AppCleanerPro/Config/battery-config.json"
    public static let daemonOwnerPath = "/Library/Application Support/AppCleanerPro/daemon-owner.json"
    /// Legacy path kept only for one-time migration away from 0666.
    public static let legacyConfigPath = "/Library/Application Support/AppCleanerPro/battery-config.json"
    public static let configPath = secureConfigPath
    public static let statusPath = "/Library/Application Support/AppCleanerPro/battery-status.json"
    public static let batteryHistoryPath = "/Library/Application Support/AppCleanerPro/battery-history.json"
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

    public static var undoJournalURL: URL {
        userSupportDir.appendingPathComponent("undo-journal.json")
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

    public static var localBatteryHistoryURL: URL {
        userSupportDir.appendingPathComponent("battery-history.json")
    }

    public static var scanSizesURL: URL {
        userSupportDir.appendingPathComponent("scan-sizes.json")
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
    /// Pauses charging while the battery is hotter than `heatLimitCelsius`. Works with the limit on or off.
    public var heatProtectionEnabled: Bool
    public var heatLimitCelsius: Double

    public static let heatLimitRange: ClosedRange<Double> = 35...42

    public init(
        enabled: Bool = false,
        limitPercent: Int = 80,
        hysteresisPercent: Int = 3,
        topUpOnce: Bool = false,
        allowDischargeToLimit: Bool = false,
        keepLimitDuringSleep: Bool = true,
        magsafeGreenLedWhenPaused: Bool = true,
        keepLimitOnShutdown: Bool = true,
        preventSleepUntilLimit: Bool = false,
        heatProtectionEnabled: Bool = false,
        heatLimitCelsius: Double = 38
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
        self.heatProtectionEnabled = heatProtectionEnabled
        self.heatLimitCelsius = Self.clampHeat(heatLimitCelsius)
    }

    private static func clampHeat(_ value: Double) -> Double {
        guard value.isFinite else { return 38 }
        return min(heatLimitRange.upperBound, max(heatLimitRange.lowerBound, value))
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, limitPercent, hysteresisPercent, topUpOnce, allowDischargeToLimit
        case keepLimitDuringSleep, magsafeGreenLedWhenPaused, keepLimitOnShutdown, preventSleepUntilLimit
        case heatProtectionEnabled, heatLimitCelsius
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
        heatProtectionEnabled = try c.decodeIfPresent(Bool.self, forKey: .heatProtectionEnabled) ?? false
        heatLimitCelsius = Self.clampHeat(try c.decodeIfPresent(Double.self, forKey: .heatLimitCelsius) ?? 38)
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
            preventSleepUntilLimit: preventSleepUntilLimit,
            heatProtectionEnabled: heatProtectionEnabled,
            heatLimitCelsius: heatLimitCelsius
        )
    }

    /// Below this charge the limiter resumes charging.
    public var resumePercent: Int { max(20, limitPercent - hysteresisPercent) }

    /// The limit is on and really restricts charging right now.
    public var isLimitActive: Bool { enabled && limitPercent < 100 && !topUpOnce }
}

public struct BatteryDaemonStatus: Codable, Equatable, Sendable {
    public static let currentDaemonVersion = AppVersion.current

    public let daemonRunning: Bool
    public let daemonPID: Int32
    public let updatedAt: Date
    public let activeConfig: BatteryLimitConfig
    public let smcState: SMCChargingState
    public let lastAction: String
    public let lastError: String?
    public let daemonVersion: String?
    public let heatPauseActive: Bool

    public init(
        daemonRunning: Bool,
        daemonPID: Int32,
        updatedAt: Date = Date(),
        activeConfig: BatteryLimitConfig,
        smcState: SMCChargingState,
        lastAction: String,
        lastError: String? = nil,
        daemonVersion: String? = nil,
        heatPauseActive: Bool = false
    ) {
        self.daemonRunning = daemonRunning
        self.daemonPID = daemonPID
        self.updatedAt = updatedAt
        self.activeConfig = activeConfig
        self.smcState = smcState
        self.lastAction = lastAction
        self.lastError = lastError
        self.daemonVersion = daemonVersion
        self.heatPauseActive = heatPauseActive
    }

    private enum CodingKeys: String, CodingKey {
        case daemonRunning, daemonPID, updatedAt, activeConfig, smcState, lastAction, lastError, daemonVersion, heatPauseActive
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
        heatPauseActive = try c.decodeIfPresent(Bool.self, forKey: .heatPauseActive) ?? false
    }
}
