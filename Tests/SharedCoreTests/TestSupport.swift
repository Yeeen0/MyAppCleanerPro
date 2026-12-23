import Foundation
@testable import SharedCore

/// A temporary folder that removes itself. Tests never touch the user's files.
final class Sandbox {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("acpro_\(UUID().uuidString)")
            .standardizedFileURL
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    @discardableResult
    func write(_ relative: String, _ data: Data) throws -> URL {
        let file = url.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file)
        return file
    }

    @discardableResult
    func write(_ relative: String, bytes: Int, fill: UInt8 = 7) throws -> URL {
        try write(relative, Data(repeating: fill, count: bytes))
    }

    @discardableResult
    func folder(_ relative: String) throws -> URL {
        let folder = url.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    func path(_ relative: String) -> String { url.appendingPathComponent(relative).path }
}

func battery(
    _ percent: Int, celsius: Double = 30, external: Bool = true, full: Bool = false, at date: Date = Date()
) -> BatterySnapshot {
    BatterySnapshot(
        currentCapacity: percent, rawStateOfCharge: percent, nominalChargeCapacity: 8160, designCapacity: 8694,
        healthPercent: 94, cycleCount: 106, temperatureCelsius: celsius, voltageVolts: 12, amperageMilliamps: -200,
        watts: 2.4, externalConnected: external, isCharging: false, fullyCharged: full, timeRemainingMinutes: 300,
        adapterWatts: 96, dailyMinSoc: 50, dailyMaxSoc: 90, deviceName: "bq40z651", timestamp: date
    )
}

func smc(charging inhibited: Bool = false, adapter: Bool = false) -> SMCChargingState {
    SMCChargingState(keys: [], chargingInhibited: inhibited, adapterInhibited: adapter, supportedMethods: ["CHTE", "CHIE"])
}

func clutter(
    _ path: String, section: ClutterSection = .duplicates, group: String? = nil, original: Bool = false, selected: Bool = false
) -> ClutterItem {
    ClutterItem(
        title: (path as NSString).lastPathComponent, subtitle: "", url: URL(fileURLWithPath: path), section: section,
        sizeBytes: 1_000_000, ageDays: 1, unusedDays: nil, category: original ? .keep : .mustDelete,
        verdictReason: "", tags: [], isProtected: original, isSelected: selected,
        duplicateGroupID: group, isOriginalCopy: original
    )
}
