import Foundation

/// Where power comes from and where it goes, in watts.
public struct PowerFlow: Codable, Equatable, Sendable {
    /// Drawn from the adapter. Zero on battery.
    public let adapterWatts: Double
    /// Consumed by the Mac itself.
    public let systemWatts: Double
    /// Positive while the battery charges, negative while it discharges.
    public let batteryWatts: Double
    /// False when the Mac has no power telemetry and the system load had to be derived.
    public let isMeasured: Bool

    public init(adapterWatts: Double, systemWatts: Double, batteryWatts: Double, isMeasured: Bool) {
        self.adapterWatts = adapterWatts
        self.systemWatts = systemWatts
        self.batteryWatts = batteryWatts
        self.isMeasured = isMeasured
    }

    /// - Parameters:
    ///   - inputMilliwatts: `PowerTelemetryData.SystemPowerIn`, if the Mac reports it.
    ///   - loadMilliwatts: `PowerTelemetryData.SystemLoad`, if the Mac reports it.
    /// Returns `nil` when plugged in without telemetry: the adapter's *rated* power is not its actual draw,
    /// so there is nothing honest to show.
    public static func compute(
        voltageVolts: Double,
        amperageMilliamps: Int64,
        externalConnected: Bool,
        inputMilliwatts: Int64?,
        loadMilliwatts: Int64?
    ) -> PowerFlow? {
        let battery = voltageVolts * Double(amperageMilliamps) / 1000.0
        guard externalConnected else {
            return PowerFlow(adapterWatts: 0, systemWatts: max(0, -battery), batteryWatts: min(0, battery), isMeasured: true)
        }
        let plausible: (Int64?) -> Double? = { raw in
            guard let raw, (1...400_000).contains(raw) else { return nil }
            return Double(raw) / 1000.0
        }
        if let input = plausible(inputMilliwatts) {
            let derived = max(0, input - battery)
            let tolerance = max(3.0, input * 0.12)
            // On some Apple Silicon Macs during fast charging, SystemLoad includes charging current
            // and exceeds SystemPowerIn. Fall back to the energy balance when the pair contradicts itself.
            if let load = plausible(loadMilliwatts),
               (battery <= 0 || load <= input),
               load + battery <= input + tolerance {
                return PowerFlow(
                    adapterWatts: input,
                    systemWatts: load,
                    batteryWatts: battery,
                    isMeasured: true
                )
            }
            return PowerFlow(
                adapterWatts: input,
                systemWatts: derived,
                batteryWatts: battery,
                isMeasured: false
            )
        }
        if let load = plausible(loadMilliwatts) {
            return PowerFlow(adapterWatts: max(0, load + battery), systemWatts: load, batteryWatts: battery, isMeasured: false)
        }
        return nil
    }
}
