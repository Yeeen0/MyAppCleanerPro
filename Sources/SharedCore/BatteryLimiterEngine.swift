import Foundation

public struct BatteryControlAction: Equatable, Sendable {
    public let shouldInhibitCharging: Bool
    public let shouldInhibitAdapter: Bool
    public let shouldClearTopUp: Bool
    public let desiredMagSafeLED: MagSafeLEDMode
    public let shouldPreventIdleSleep: Bool
    public let statusSummary: String
    /// Charging is paused because of temperature. The caller passes it back on the next evaluation.
    public let isHeatPause: Bool

    public init(
        shouldInhibitCharging: Bool,
        shouldInhibitAdapter: Bool,
        shouldClearTopUp: Bool,
        desiredMagSafeLED: MagSafeLEDMode = .auto,
        shouldPreventIdleSleep: Bool = false,
        statusSummary: String,
        isHeatPause: Bool = false
    ) {
        self.shouldInhibitCharging = shouldInhibitCharging
        self.shouldInhibitAdapter = shouldInhibitAdapter
        self.shouldClearTopUp = shouldClearTopUp
        self.desiredMagSafeLED = desiredMagSafeLED
        self.shouldPreventIdleSleep = shouldPreventIdleSleep
        self.statusSummary = statusSummary
        self.isHeatPause = isHeatPause
    }
}

public enum BatteryLimiterEngine {
    /// The battery has to cool down by this much before charging resumes.
    public static let heatHysteresisCelsius = 3.0
    /// A nearly empty battery is charged regardless of temperature: an unexpected shutdown is worse.
    public static let heatMinimumPercent = 10

    public static func evaluate(
        config rawConfig: BatteryLimitConfig,
        snapshot: BatterySnapshot,
        smcState: SMCChargingState,
        wasHeatPaused: Bool = false,
        supportsNativeOSChargeLimit: Bool = false
    ) -> BatteryControlAction {
        let config = rawConfig.clamped()
        if supportsNativeOSChargeLimit && config.controlMode == .appleNative {
            return BatteryControlAction(
                shouldInhibitCharging: false,
                shouldInhibitAdapter: false,
                shouldClearTopUp: config.topUpOnce,
                desiredMagSafeLED: .auto,
                shouldPreventIdleSleep: false,
                statusSummary: "Режим Apple Native (macOS 26.4+): управление лимитом делегировано системе"
            )
        }
        // While charging is paused by heat, the SMC flag says nothing about the limit's own hysteresis.
        let limitWasHolding = smcState.chargingInhibited && !wasHeatPaused
        let base = evaluateLimit(config: config, snapshot: snapshot, limitWasHolding: limitWasHolding, adapterInhibited: smcState.adapterInhibited)

        guard !base.shouldInhibitCharging,
              isTooHot(config: config, snapshot: snapshot, wasHeatPaused: wasHeatPaused) else {
            return base
        }
        let resumeAt = config.heatLimitCelsius - heatHysteresisCelsius
        return BatteryControlAction(
            shouldInhibitCharging: true,
            shouldInhibitAdapter: false,
            shouldClearTopUp: base.shouldClearTopUp,
            desiredMagSafeLED: .auto,
            shouldPreventIdleSleep: false,
            statusSummary: String(
                format: "Батарея нагрелась до %.1f °C — зарядка на паузе, продолжится при %.0f °C",
                snapshot.temperatureCelsius, resumeAt
            ),
            isHeatPause: true
        )
    }

    static func isTooHot(config: BatteryLimitConfig, snapshot: BatterySnapshot, wasHeatPaused: Bool) -> Bool {
        guard config.heatProtectionEnabled,
              snapshot.externalConnected,
              snapshot.currentCapacity > heatMinimumPercent,
              snapshot.temperatureCelsius > 0 else { return false }
        let threshold = wasHeatPaused
            ? config.heatLimitCelsius - heatHysteresisCelsius
            : config.heatLimitCelsius
        return snapshot.temperatureCelsius > threshold
    }

    private static func evaluateLimit(
        config: BatteryLimitConfig,
        snapshot: BatterySnapshot,
        limitWasHolding: Bool,
        adapterInhibited: Bool
    ) -> BatteryControlAction {
        // With the adapter switched off by us macOS reports "not connected", although the cable is still in.
        // Taken literally, that made discharging stop and start again on every tick.
        let hasAdapter = snapshot.externalConnected || adapterInhibited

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
            if snapshot.currentCapacity >= 100 || snapshot.fullyCharged || !hasAdapter {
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
        let hysteresisFloor = config.resumePercent

        if snapshot.currentCapacity >= limit {
            // Start 2% above the limit, but once started go all the way down to it.
            let dischargeFloor = adapterInhibited ? limit : limit + 1
            let canForceDischarge = config.allowDischargeToLimit
                && hasAdapter
                && snapshot.currentCapacity > dischargeFloor
                && SMCSafetyPolicy.mayInhibitAdapter(percent: snapshot.currentCapacity)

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
        let keepInhibited = limitWasHolding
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
