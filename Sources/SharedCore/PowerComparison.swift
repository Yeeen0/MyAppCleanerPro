import Foundation

/// One read-only telemetry observation captured during a paired Power Comparison pass (`P2.1`, `#28`).
/// Zero SMC writes are ever performed by this subsystem.
public struct PowerSample: Codable, Equatable, Sendable {
    public let timestamp: Date
    public let adapterWatts: Double
    public let systemWatts: Double
    public let batteryWatts: Double
    public let negotiatedAdapterWatts: Int?
    public let externalConnected: Bool
    public let adapterInhibited: Bool
    /// Explicitly distinguishes configured Auto-Discharge from an unexplained/external adapter hold (`#28`).
    public let autoDischargeConfigured: Bool?
    public let chargingInhibited: Bool
    public let isMeasured: Bool

    public init(
        timestamp: Date = Date(),
        adapterWatts: Double,
        systemWatts: Double,
        batteryWatts: Double,
        negotiatedAdapterWatts: Int? = nil,
        externalConnected: Bool,
        adapterInhibited: Bool = false,
        autoDischargeConfigured: Bool? = nil,
        chargingInhibited: Bool = false,
        isMeasured: Bool = true
    ) {
        self.timestamp = timestamp
        self.adapterWatts = adapterWatts
        self.systemWatts = systemWatts
        self.batteryWatts = batteryWatts
        self.negotiatedAdapterWatts = negotiatedAdapterWatts
        self.externalConnected = externalConnected
        self.adapterInhibited = adapterInhibited
        self.autoDischargeConfigured = autoDischargeConfigured
        self.chargingInhibited = chargingInhibited
        self.isMeasured = isMeasured
    }

    public static func from(
        snapshot: BatterySnapshot,
        adapterInhibited: Bool,
        chargingInhibited: Bool,
        autoDischargeConfigured: Bool? = nil
    ) -> PowerSample {
        // When `snapshot.powerFlow` is unavailable, mark `isMeasured = false` so we NEVER diagnose from invented estimates (`#28`).
        if let flow = snapshot.powerFlow {
            return PowerSample(
                timestamp: snapshot.timestamp,
                adapterWatts: flow.adapterWatts,
                systemWatts: flow.systemWatts,
                batteryWatts: flow.batteryWatts,
                negotiatedAdapterWatts: snapshot.adapterWatts,
                externalConnected: snapshot.externalConnected,
                adapterInhibited: adapterInhibited,
                autoDischargeConfigured: autoDischargeConfigured,
                chargingInhibited: chargingInhibited,
                isMeasured: flow.isMeasured
            )
        }
        return PowerSample(
            timestamp: snapshot.timestamp,
            adapterWatts: 0,
            systemWatts: 0,
            batteryWatts: snapshot.watts,
            negotiatedAdapterWatts: snapshot.adapterWatts,
            externalConnected: snapshot.externalConnected,
            adapterInhibited: adapterInhibited,
            autoDischargeConfigured: autoDischargeConfigured,
            chargingInhibited: chargingInhibited,
            isMeasured: false
        )
    }
}

public struct PowerMetricSummary: Codable, Equatable, Sendable {
    public let median: Double
    public let q25: Double
    public let q75: Double

    public var iqr: Double { max(0, q75 - q25) }

    public init(median: Double, q25: Double, q75: Double) {
        self.median = median
        self.q25 = q25
        self.q75 = q75
    }

    public static func compute(_ values: [Double]) -> PowerMetricSummary {
        guard !values.isEmpty else { return PowerMetricSummary(median: 0, q25: 0, q75: 0) }
        let sorted = values.sorted()
        return PowerMetricSummary(
            median: percentile(sorted, 0.50),
            q25: percentile(sorted, 0.25),
            q75: percentile(sorted, 0.75)
        )
    }

    private static func percentile(_ sorted: [Double], _ p: Double) -> Double {
        guard sorted.count > 1 else { return sorted[0] }
        let pos = p * Double(sorted.count - 1)
        let lo = Int(floor(pos))
        let hi = Int(ceil(pos))
        if lo == hi { return sorted[lo] }
        let frac = pos - Double(lo)
        return sorted[lo] + (sorted[hi] - sorted[lo]) * frac
    }
}

public struct PowerPassResult: Codable, Equatable, Sendable {
    public static let minimumValidSamples = 20
    public static let minimumValidDurationSeconds: TimeInterval = 45.0
    public static let recommendedDurationSeconds: TimeInterval = 60.0
    /// Strict threshold for diagnosing battery drain on AC (`#28`): >= 80% of valid samples below -2.0 W.
    public static let drainThresholdWatts: Double = -2.0
    public static let minimumDrainShare: Double = 0.80

    public let label: String
    public let durationSeconds: TimeInterval
    public let sampleCount: Int
    public let measuredShare: Double
    public let adapter: PowerMetricSummary
    public let system: PowerMetricSummary
    public let battery: PowerMetricSummary
    public let negotiatedAdapterWatts: Int?
    public let hadAutoDischarge: Bool
    public let hadUnknownAdapterHold: Bool
    public let hadChargingPause: Bool
    public let externalConnectedShare: Double
    /// Share of samples where AC was connected AND battery drew at least 2 W (`batteryWatts <= -2.0`, `#28`).
    public let drainingOnACShare: Double

    public var isValid: Bool {
        sampleCount >= Self.minimumValidSamples
            && durationSeconds >= Self.minimumValidDurationSeconds
            && measuredShare >= 0.5
    }

    public var isPoweredByAC: Bool {
        externalConnectedShare >= 0.8
    }

    /// True ONLY when AC was connected (>=80%), no adapter hold/Auto-Discharge was active,
    /// AND >=80% of samples showed battery draining <= -2.0 W (`#28`).
    public var isDrainingOnAC: Bool {
        isPoweredByAC
            && !hadAutoDischarge
            && !hadUnknownAdapterHold
            && drainingOnACShare >= Self.minimumDrainShare
    }

    public var telemetryNote: String {
        if measuredShare >= 0.8 {
            return "Прямая телеметрия IOKit (\(sampleCount) замеров)"
        } else if measuredShare > 0 {
            return "Частично оценочная телеметрия (\(Int((measuredShare * 100).rounded())) % прямых замеров)"
        } else {
            return "Прямая телеметрия SystemPowerIn недоступна — недостаточно данных для диагностики"
        }
    }
}

public enum PowerComparisonKind: String, Codable, Equatable, Sendable {
    case insufficientData
    case autoDischargeActive
    case loadMismatch
    case underpoweredAdapter
    case comparable
}

public struct PowerComparisonReport: Codable, Equatable, Sendable {
    public let passA: PowerPassResult
    public let passB: PowerPassResult
    public let kind: PowerComparisonKind
    public let headline: String
    public let explanation: String
    public let loadDeltaWatts: Double
    public let adapterDeltaWatts: Double
}

/// Pure, read-only paired 2×60s power-source analyzer ("Почему Mac разряжается от сети?", `#28`).
/// Works identically in Advanced SMC and read-only Observation modes.
public enum PowerComparisonAnalyzer {
    public static func summarize(
        label: String,
        samples: [PowerSample],
        monotonicDurationSeconds: TimeInterval? = nil
    ) -> PowerPassResult {
        guard let first = samples.first, let last = samples.last else {
            let zero = PowerMetricSummary(median: 0, q25: 0, q75: 0)
            return PowerPassResult(
                label: label,
                durationSeconds: 0,
                sampleCount: 0,
                measuredShare: 0,
                adapter: zero,
                system: zero,
                battery: zero,
                negotiatedAdapterWatts: nil,
                hadAutoDischarge: false,
                hadUnknownAdapterHold: false,
                hadChargingPause: false,
                externalConnectedShare: 0,
                drainingOnACShare: 0
            )
        }
        let duration = max(0, monotonicDurationSeconds ?? last.timestamp.timeIntervalSince(first.timestamp))
        let count = samples.count
        let measuredSamples = samples.filter(\.isMeasured)
        let measured = Double(measuredSamples.count) / Double(count)
        let extShare = Double(samples.filter(\.externalConnected).count) / Double(count)
        let negotiated = samples.compactMap(\.negotiatedAdapterWatts).max()

        let statSamples = measuredSamples.isEmpty ? samples : measuredSamples
        let drainingCount = statSamples.filter { $0.externalConnected && $0.batteryWatts <= PowerPassResult.drainThresholdWatts }.count
        let drainingShare = Double(drainingCount) / Double(statSamples.count)

        let hadConfiguredAutoDischarge = samples.contains { $0.adapterInhibited && ($0.autoDischargeConfigured ?? true) }
        let hadUnknownHold = samples.contains { $0.adapterInhibited && $0.autoDischargeConfigured == false }

        return PowerPassResult(
            label: label,
            durationSeconds: duration,
            sampleCount: count,
            measuredShare: measured,
            adapter: PowerMetricSummary.compute(statSamples.map(\.adapterWatts)),
            system: PowerMetricSummary.compute(statSamples.map(\.systemWatts)),
            battery: PowerMetricSummary.compute(statSamples.map(\.batteryWatts)),
            negotiatedAdapterWatts: negotiated,
            hadAutoDischarge: hadConfiguredAutoDischarge,
            hadUnknownAdapterHold: hadUnknownHold,
            hadChargingPause: samples.contains(where: \.chargingInhibited),
            externalConnectedShare: extShare,
            drainingOnACShare: drainingShare
        )
    }

    public static func compare(passA: PowerPassResult, passB: PowerPassResult) -> PowerComparisonReport {
        let loadDelta = abs(passA.system.median - passB.system.median)
        let minLoad = min(passA.system.median, passB.system.median)
        let adapterDelta = passB.adapter.median - passA.adapter.median

        if !passA.isValid || !passB.isValid {
            let badLabel = !passA.isValid ? passA.label : passB.label
            return PowerComparisonReport(
                passA: passA,
                passB: passB,
                kind: .insufficientData,
                headline: "Недостаточно достоверных замеров для сравнения",
                explanation: "Для «\(badLabel)» собрано менее \(PowerPassResult.minimumValidSamples) замеров, меньше \(Int(PowerPassResult.minimumValidDurationSeconds)) с или отсутствует прямая телеметрия мощности. Повторите оба прохода по 60 секунд при стабильной нагрузке.",
                loadDeltaWatts: loadDelta,
                adapterDeltaWatts: adapterDelta
            )
        }

        if passA.hadAutoDischarge || passB.hadAutoDischarge {
            let activeLabel = passA.hadAutoDischarge && passB.hadAutoDischarge
                ? "обоих проходов"
                : (passA.hadAutoDischarge ? "«\(passA.label)»" : "«\(passB.label)»")
            return PowerComparisonReport(
                passA: passA,
                passB: passB,
                kind: .autoDischargeActive,
                headline: "Разрядка вызвана включённым Auto-Discharge",
                explanation: "Во время \(activeLabel) был активен режим принудительной разрядки до лимита (CHIE/CH0I). Это ожидаемое поведение лимитера, а не нехватка мощности блока питания.",
                loadDeltaWatts: loadDelta,
                adapterDeltaWatts: adapterDelta
            )
        }

        if passA.hadUnknownAdapterHold || passB.hadUnknownAdapterHold {
            return PowerComparisonReport(
                passA: passA,
                passB: passB,
                kind: .insufficientData,
                headline: "Обнаружено внешнее ограничение адаптера (CHIE/CH0I)",
                explanation: "Во время замера адаптер был отключён через SMC без активного Auto-Discharge. Диагностика мощности блока питания в таком состоянии недостоверна.",
                loadDeltaWatts: loadDelta,
                adapterDeltaWatts: adapterDelta
            )
        }

        // Both passes must actually be connected to AC power (`#28` — two battery-only passes cannot be "comparable adapters"!).
        if !passA.isPoweredByAC || !passB.isPoweredByAC {
            let unplugged = !passA.isPoweredByAC && !passB.isPoweredByAC
                ? "обоих проходов"
                : (!passA.isPoweredByAC ? "«\(passA.label)»" : "«\(passB.label)»")
            return PowerComparisonReport(
                passA: passA,
                passB: passB,
                kind: .insufficientData,
                headline: "Недостаточно данных: нет стабильного подключения к сети",
                explanation: "Во время \(unplugged) Mac работал от аккумулятора (подключение AC менее 80 % времени). Подключите адаптер питания и повторите сравнение.",
                loadDeltaWatts: loadDelta,
                adapterDeltaWatts: adapterDelta
            )
        }

        // Exact specification formula (`#28`): max(3.0, 0.15 * min(passA, passB)).
        let mismatchThreshold = max(3.0, minLoad * 0.15)
        if loadDelta > mismatchThreshold {
            return PowerComparisonReport(
                passA: passA,
                passB: passB,
                kind: .loadMismatch,
                headline: "Нагрузка Mac различалась — сравнение некорректно",
                explanation: String(
                    format: "Потребление системы отличалось на %.1f Вт («%@»: %.1f Вт vs «%@»: %.1f Вт, допуск %.1f Вт). Повторите тест при одинаковой задаче, чтобы честно сравнить блоки питания.",
                    loadDelta, passA.label, passA.system.median, passB.label, passB.system.median, mismatchThreshold
                ),
                loadDeltaWatts: loadDelta,
                adapterDeltaWatts: adapterDelta
            )
        }

        if passA.isDrainingOnAC != passB.isDrainingOnAC {
            let draining = passA.isDrainingOnAC ? passA : passB
            let holding = passA.isDrainingOnAC ? passB : passA
            return PowerComparisonReport(
                passA: passA,
                passB: passB,
                kind: .underpoweredAdapter,
                headline: "«\(draining.label)» не покрывает текущую нагрузку",
                explanation: String(
                    format: "От «%@» адаптер выдаёт %.1f Вт при нагрузке Mac %.1f Вт — батарея устойчиво добирает %.1f Вт (≥80 %% замеров ниже −2 Вт). «%@» подаёт %.1f Вт и удерживает питание (баланс батареи %+.1f Вт).",
                    draining.label, draining.adapter.median, draining.system.median, abs(draining.battery.median),
                    holding.label, holding.adapter.median, holding.battery.median
                ),
                loadDeltaWatts: loadDelta,
                adapterDeltaWatts: adapterDelta
            )
        }

        if passA.isDrainingOnAC && passB.isDrainingOnAC {
            return PowerComparisonReport(
                passA: passA,
                passB: passB,
                kind: .underpoweredAdapter,
                headline: "Оба источника не покрывают пиковую нагрузку",
                explanation: String(
                    format: "Нагрузка Mac составляет %.1f–%.1f Вт, тогда как источники отдают %.1f Вт и %.1f Вт. Батарея устойчиво компенсирует разницу на обоих блоках.",
                    min(passA.system.median, passB.system.median), max(passA.system.median, passB.system.median),
                    passA.adapter.median, passB.adapter.median
                ),
                loadDeltaWatts: loadDelta,
                adapterDeltaWatts: adapterDelta
            )
        }

        let summary: String
        if abs(adapterDelta) < 1.5 {
            summary = String(
                format: "Оба источника отдают сопоставимую мощность: «%@» %.1f Вт, «%@» %.1f Вт при нагрузке системы %.1f Вт.",
                passA.label, passA.adapter.median, passB.label, passB.adapter.median, (passA.system.median + passB.system.median) / 2.0
            )
        } else {
            let stronger = adapterDelta > 0 ? passB : passA
            let weaker = adapterDelta > 0 ? passA : passB
            summary = String(
                format: "«%@» отдаёт на %.1f Вт больше (%.1f Вт против %.1f Вт при нагрузке %.1f Вт). Баланс батареи: %+.1f Вт vs %+.1f Вт.",
                stronger.label, abs(adapterDelta), stronger.adapter.median, weaker.adapter.median,
                (passA.system.median + passB.system.median) / 2.0, stronger.battery.median, weaker.battery.median
            )
        }

        return PowerComparisonReport(
            passA: passA,
            passB: passB,
            kind: .comparable,
            headline: "Сравнение завершено при равной нагрузке",
            explanation: summary,
            loadDeltaWatts: loadDelta,
            adapterDeltaWatts: adapterDelta
        )
    }
}
