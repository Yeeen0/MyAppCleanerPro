import Foundation

/// One read-only telemetry observation captured during a paired Power Comparison pass (`P2.1`).
/// Zero SMC writes are ever performed by this subsystem.
public struct PowerSample: Codable, Equatable, Sendable {
    public let timestamp: Date
    public let adapterWatts: Double
    public let systemWatts: Double
    public let batteryWatts: Double
    public let negotiatedAdapterWatts: Int?
    public let externalConnected: Bool
    public let adapterInhibited: Bool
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
        self.chargingInhibited = chargingInhibited
        self.isMeasured = isMeasured
    }

    public static func from(
        snapshot: BatterySnapshot,
        adapterInhibited: Bool,
        chargingInhibited: Bool
    ) -> PowerSample {
        let flow = snapshot.powerFlow
        let adapterW = flow?.adapterWatts ?? 0
        let systemW = flow?.systemWatts ?? abs(snapshot.watts)
        let batteryW = flow?.batteryWatts ?? snapshot.watts
        return PowerSample(
            timestamp: snapshot.timestamp,
            adapterWatts: adapterW,
            systemWatts: systemW,
            batteryWatts: batteryW,
            negotiatedAdapterWatts: snapshot.adapterWatts,
            externalConnected: snapshot.externalConnected,
            adapterInhibited: adapterInhibited,
            chargingInhibited: chargingInhibited,
            isMeasured: flow?.isMeasured ?? false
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

    public let label: String
    public let durationSeconds: TimeInterval
    public let sampleCount: Int
    public let measuredShare: Double
    public let adapter: PowerMetricSummary
    public let system: PowerMetricSummary
    public let battery: PowerMetricSummary
    public let negotiatedAdapterWatts: Int?
    public let hadAutoDischarge: Bool
    public let hadChargingPause: Bool
    public let externalConnectedShare: Double

    public var isValid: Bool {
        sampleCount >= Self.minimumValidSamples && durationSeconds >= Self.minimumValidDurationSeconds
    }

    /// True when the Mac was plugged into AC (without Auto-Discharge) and still drew power from the battery.
    public var isDrainingOnAC: Bool {
        externalConnectedShare >= 0.8 && !hadAutoDischarge && battery.median <= -1.0
    }

    public var telemetryNote: String {
        if measuredShare >= 0.8 {
            return "Прямая телеметрия IOKit (\(sampleCount) замеров)"
        } else if measuredShare > 0 {
            return "Частично оценочная телеметрия (\(Int((measuredShare * 100).rounded())) % прямых замеров)"
        } else {
            return "Расчёт по балансу мощности (без прямого датчика SystemPowerIn)"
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

/// Pure, read-only paired 2×60s power-source analyzer ("Почему Mac разряжается от сети?").
/// Works identically in Advanced SMC and read-only Observation modes.
public enum PowerComparisonAnalyzer {
    public static func summarize(label: String, samples: [PowerSample]) -> PowerPassResult {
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
                hadChargingPause: false,
                externalConnectedShare: 0
            )
        }
        let duration = max(0, last.timestamp.timeIntervalSince(first.timestamp))
        let count = samples.count
        let measured = Double(samples.filter(\.isMeasured).count) / Double(count)
        let extShare = Double(samples.filter(\.externalConnected).count) / Double(count)
        let negotiated = samples.compactMap(\.negotiatedAdapterWatts).max()

        return PowerPassResult(
            label: label,
            durationSeconds: duration,
            sampleCount: count,
            measuredShare: measured,
            adapter: PowerMetricSummary.compute(samples.map(\.adapterWatts)),
            system: PowerMetricSummary.compute(samples.map(\.systemWatts)),
            battery: PowerMetricSummary.compute(samples.map(\.batteryWatts)),
            negotiatedAdapterWatts: negotiated,
            hadAutoDischarge: samples.contains(where: \.adapterInhibited),
            hadChargingPause: samples.contains(where: \.chargingInhibited),
            externalConnectedShare: extShare
        )
    }

    public static func compare(passA: PowerPassResult, passB: PowerPassResult) -> PowerComparisonReport {
        let loadDelta = abs(passA.system.median - passB.system.median)
        let maxLoad = max(passA.system.median, passB.system.median)
        let adapterDelta = passB.adapter.median - passA.adapter.median

        if !passA.isValid || !passB.isValid {
            let badLabel = !passA.isValid ? passA.label : passB.label
            return PowerComparisonReport(
                passA: passA,
                passB: passB,
                kind: .insufficientData,
                headline: "Недостаточно замеров для сравнения",
                explanation: "Для «\(badLabel)» собрано менее \(PowerPassResult.minimumValidSamples) замеров или меньше \(Int(PowerPassResult.minimumValidDurationSeconds)) с. Повторите оба прохода по 60 секунд при стабильной нагрузке.",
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

        let mismatchThreshold = max(3.0, maxLoad * 0.15)
        if loadDelta > mismatchThreshold {
            return PowerComparisonReport(
                passA: passA,
                passB: passB,
                kind: .loadMismatch,
                headline: "Нагрузка Mac различалась — сравнение некорректно",
                explanation: String(
                    format: "Потребление системы отличалось на %.1f Вт («%@»: %.1f Вт vs «%@»: %.1f Вт). Повторите тест при одинаковой задаче, чтобы честно сравнить блоки питания.",
                    loadDelta, passA.label, passA.system.median, passB.label, passB.system.median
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
                    format: "От «%@» адаптер выдаёт %.1f Вт при нагрузке Mac %.1f Вт — батарея добирает %.1f Вт. «%@» подаёт %.1f Вт и удерживает питание (баланс батареи %+.1f Вт).",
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
                    format: "Нагрузка Mac составляет %.1f–%.1f Вт, тогда как источники отдают %.1f Вт и %.1f Вт. Батарея компенсирует разницу на обоих блоках.",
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
