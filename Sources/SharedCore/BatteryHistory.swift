import Foundation

public struct BatteryHistorySample: Codable, Equatable, Identifiable, Sendable {
    public var id: Date { date }
    public let date: Date
    public let healthPercent: Int
    public let nominalChargeCapacity: Int
    public let designCapacity: Int
    public let cycleCount: Int
    public let temperatureCelsius: Double
    public let stateOfCharge: Int

    public init(
        date: Date,
        healthPercent: Int,
        nominalChargeCapacity: Int,
        designCapacity: Int,
        cycleCount: Int,
        temperatureCelsius: Double,
        stateOfCharge: Int
    ) {
        self.date = date
        self.healthPercent = healthPercent
        self.nominalChargeCapacity = nominalChargeCapacity
        self.designCapacity = designCapacity
        self.cycleCount = cycleCount
        self.temperatureCelsius = temperatureCelsius
        self.stateOfCharge = stateOfCharge
    }

    public init(snapshot: BatterySnapshot) {
        self.init(
            date: snapshot.timestamp,
            healthPercent: snapshot.healthPercent,
            nominalChargeCapacity: snapshot.nominalChargeCapacity,
            designCapacity: snapshot.designCapacity,
            cycleCount: snapshot.cycleCount,
            temperatureCelsius: snapshot.temperatureCelsius,
            stateOfCharge: snapshot.currentCapacity
        )
    }

    /// Health with one decimal. The whole-percent value moves too rarely for a 90-day chart.
    public var preciseHealth: Double {
        guard designCapacity > 1 else { return Double(healthPercent) }
        return min(100, Double(nominalChargeCapacity) / Double(designCapacity) * 100)
    }
}

/// 90-day ring buffer with at most one sample every six hours.
public enum BatteryHistory {
    public static let retentionDays = 90
    public static let minimumSpacing: TimeInterval = 6 * 3600

    /// Returns the updated list, or `nil` when the new sample comes too early and nothing has to be saved.
    public static func appending(
        _ sample: BatteryHistorySample,
        to history: [BatteryHistorySample]
    ) -> [BatteryHistorySample]? {
        // A clock that was ahead for a while must not block new samples until that date arrives.
        let valid = history.filter { $0.date <= sample.date }
        if let last = valid.map(\.date).max(), sample.date.timeIntervalSince(last) < minimumSpacing {
            return nil
        }
        let cutoff = sample.date.addingTimeInterval(-Double(retentionDays) * 86_400)
        return (valid.filter { $0.date >= cutoff } + [sample]).sorted { $0.date < $1.date }
    }

    /// Combines the daemon's file with the one the app keeps while no daemon is installed.
    public static func merged(_ lists: [BatteryHistorySample]...) -> [BatteryHistorySample] {
        var result: [BatteryHistorySample] = []
        for sample in lists.flatMap({ $0 }).sorted(by: { $0.date < $1.date }) {
            if let last = result.last, sample.date.timeIntervalSince(last.date) < minimumSpacing / 2 { continue }
            result.append(sample)
        }
        return result
    }

    public static func load(from url: URL) -> [BatteryHistorySample] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? decoder.decode([BatteryHistorySample].self, from: data)) ?? []
    }

    /// Records a sample if enough time has passed. Returns true when the file was written.
    @discardableResult
    public static func record(_ snapshot: BatterySnapshot, to url: URL) -> Bool {
        guard snapshot.designCapacity > 1,
              let updated = appending(BatteryHistorySample(snapshot: snapshot), to: load(from: url)) else { return false }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(updated) else { return false }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return (try? data.write(to: url, options: .atomic)) != nil
    }
}
