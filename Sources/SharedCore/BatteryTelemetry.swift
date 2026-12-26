import Foundation
import IOKit

public struct BatterySnapshot: Codable, Equatable, Sendable {
    public let currentCapacity: Int
    public let rawStateOfCharge: Int
    public let nominalChargeCapacity: Int
    public let designCapacity: Int
    public let healthPercent: Int
    public let cycleCount: Int
    public let temperatureCelsius: Double
    public let voltageVolts: Double
    public let amperageMilliamps: Int64
    public let watts: Double
    public let externalConnected: Bool
    public let isCharging: Bool
    public let fullyCharged: Bool
    public let timeRemainingMinutes: Int?
    public let adapterWatts: Int?
    public let dailyMinSoc: Int?
    public let dailyMaxSoc: Int?
    public let deviceName: String
    public let timestamp: Date
    public let powerFlow: PowerFlow?

    public init(
        currentCapacity: Int,
        rawStateOfCharge: Int,
        nominalChargeCapacity: Int,
        designCapacity: Int,
        healthPercent: Int,
        cycleCount: Int,
        temperatureCelsius: Double,
        voltageVolts: Double,
        amperageMilliamps: Int64,
        watts: Double,
        externalConnected: Bool,
        isCharging: Bool,
        fullyCharged: Bool,
        timeRemainingMinutes: Int?,
        adapterWatts: Int?,
        dailyMinSoc: Int?,
        dailyMaxSoc: Int?,
        deviceName: String,
        timestamp: Date = Date(),
        powerFlow: PowerFlow? = nil
    ) {
        self.currentCapacity = currentCapacity
        self.rawStateOfCharge = rawStateOfCharge
        self.nominalChargeCapacity = nominalChargeCapacity
        self.designCapacity = designCapacity
        self.healthPercent = healthPercent
        self.cycleCount = cycleCount
        self.temperatureCelsius = temperatureCelsius
        self.voltageVolts = voltageVolts
        self.amperageMilliamps = amperageMilliamps
        self.watts = watts
        self.externalConnected = externalConnected
        self.isCharging = isCharging
        self.fullyCharged = fullyCharged
        self.timeRemainingMinutes = timeRemainingMinutes
        self.adapterWatts = adapterWatts
        self.dailyMinSoc = dailyMinSoc
        self.dailyMaxSoc = dailyMaxSoc
        self.deviceName = deviceName
        self.timestamp = timestamp
        self.powerFlow = powerFlow
    }

    /// True when a difference is large enough to redraw the UI. Compares everything the screens display.
    public func isVisiblyDifferent(from other: BatterySnapshot) -> Bool {
        currentCapacity != other.currentCapacity
            || isCharging != other.isCharging
            || externalConnected != other.externalConnected
            || fullyCharged != other.fullyCharged
            || cycleCount != other.cycleCount
            || healthPercent != other.healthPercent
            || adapterWatts != other.adapterWatts
            || timeRemainingMinutes != other.timeRemainingMinutes
            || abs(amperageMilliamps - other.amperageMilliamps) >= 15
            || abs(temperatureCelsius - other.temperatureCelsius) >= 0.2
            || abs((powerFlow?.systemWatts ?? 0) - (other.powerFlow?.systemWatts ?? 0)) >= 0.5
            || abs((powerFlow?.adapterWatts ?? 0) - (other.powerFlow?.adapterWatts ?? 0)) >= 0.5
    }
}

public enum BatteryTelemetry {
    /// Returns true if an `AppleSmartBattery` IOKit service is physically present on this Mac
    /// (separates desktops without a battery from a transient property read failure, `#20`).
    public static func hasInternalBattery() -> Bool {
        guard let matching = IOServiceMatching("AppleSmartBattery") else { return false }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else { return false }
        IOObjectRelease(service)
        return true
    }

    /// Cheap check of a single property, without copying the whole battery dictionary.
    public static func isExternalPowerConnected() -> Bool {
        guard let matching = IOServiceMatching("AppleSmartBattery") else { return false }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else { return false }
        defer { IOObjectRelease(service) }
        let value = IORegistryEntryCreateCFProperty(service, "ExternalConnected" as CFString, kCFAllocatorDefault, 0)
        return boolValue(value?.takeRetainedValue())
    }

    public static func read() -> BatterySnapshot? {
        guard let matching = IOServiceMatching("AppleSmartBattery") else {
            return nil
        }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else {
            return nil
        }
        defer { IOObjectRelease(service) }

        var propsRef: Unmanaged<CFMutableDictionary>?
        let kr = IORegistryEntryCreateCFProperties(service, &propsRef, kCFAllocatorDefault, 0)
        guard kr == KERN_SUCCESS, let props = propsRef?.takeRetainedValue() as? [String: Any] else {
            return nil
        }

        let currentCapacity = intValue(props["CurrentCapacity"]) ?? 0
        let batteryData = props["BatteryData"] as? [String: Any]
        let rawSoc = intValue(batteryData?["StateOfCharge"]) ?? currentCapacity

        let designCapacity = max(1, intValue(props["DesignCapacity"]) ?? intValue(batteryData?["DesignCapacity"]) ?? 1)
        let nominalCapacity = intValue(props["NominalChargeCapacity"])
            ?? intValue(props["AppleRawMaxCapacity"])
            ?? designCapacity

        let healthPct = min(100, max(1, Int(round(Double(nominalCapacity) / Double(designCapacity) * 100.0))))
        let cycleCount = intValue(props["CycleCount"]) ?? intValue(batteryData?["CycleCount"]) ?? 0

        let rawTemp = intValue(props["Temperature"]) ?? 0
        let temperatureC = Double(rawTemp) / 100.0

        let rawVoltage = intValue(props["Voltage"]) ?? intValue(props["AppleRawBatteryVoltage"]) ?? 0
        let voltageV = Double(rawVoltage) / 1000.0

        // Properly decode signed two's complement 64-bit integer for Amperage.
        let amperageMA = signedInt64Value(props["Amperage"]) ?? 0
        let watts = abs(voltageV * Double(amperageMA) / 1000.0)

        let externalConnected = boolValue(props["ExternalConnected"])
        let isCharging = boolValue(props["IsCharging"])
        let fullyCharged = boolValue(props["FullyCharged"])

        let rawTime: Int?
        if isCharging {
            rawTime = intValue(props["AvgTimeToFull"]) ?? intValue(props["TimeRemaining"])
        } else {
            rawTime = intValue(props["AvgTimeToEmpty"]) ?? intValue(props["TimeRemaining"])
        }
        let timeRemaining: Int? = (rawTime != nil && rawTime! > 0 && rawTime! < 65535) ? rawTime : nil

        let adapterDetails = props["AdapterDetails"] as? [String: Any]
        let adapterWatts = intValue(adapterDetails?["Watts"])

        let dailyMinSoc = intValue(batteryData?["DailyMinSoc"])
        let dailyMaxSoc = intValue(batteryData?["DailyMaxSoc"])
        let deviceName = (props["DeviceName"] as? String) ?? "AppleSmartBattery"

        let telemetry = props["PowerTelemetryData"] as? [String: Any]
        let flow = PowerFlow.compute(
            voltageVolts: voltageV,
            amperageMilliamps: amperageMA,
            externalConnected: externalConnected,
            inputMilliwatts: signedInt64Value(telemetry?["SystemPowerIn"]),
            loadMilliwatts: signedInt64Value(telemetry?["SystemLoad"])
        )

        return BatterySnapshot(
            currentCapacity: currentCapacity,
            rawStateOfCharge: rawSoc,
            nominalChargeCapacity: nominalCapacity,
            designCapacity: designCapacity,
            healthPercent: healthPct,
            cycleCount: cycleCount,
            temperatureCelsius: temperatureC,
            voltageVolts: voltageV,
            amperageMilliamps: amperageMA,
            watts: watts,
            externalConnected: externalConnected,
            isCharging: isCharging,
            fullyCharged: fullyCharged,
            timeRemainingMinutes: timeRemaining,
            adapterWatts: adapterWatts,
            dailyMinSoc: dailyMinSoc,
            dailyMaxSoc: dailyMaxSoc,
            deviceName: deviceName,
            timestamp: Date(),
            powerFlow: flow
        )
    }

    private static func intValue(_ any: Any?) -> Int? {
        if let n = any as? NSNumber {
            return n.intValue
        }
        if let i = any as? Int {
            return i
        }
        return nil
    }

    private static func signedInt64Value(_ any: Any?) -> Int64? {
        if let n = any as? NSNumber {
            // Convert via bitPattern so unsigned 64-bit representations like 18446744073709551249 become -367.
            return Int64(bitPattern: n.uint64Value)
        }
        if let i = any as? Int64 {
            return i
        }
        if let u = any as? UInt64 {
            return Int64(bitPattern: u)
        }
        return nil
    }

    private static func boolValue(_ any: Any?) -> Bool {
        if let b = any as? Bool { return b }
        if let n = any as? NSNumber { return n.boolValue }
        return false
    }
}
