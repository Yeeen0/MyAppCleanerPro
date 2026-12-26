import Foundation
import Darwin

/// Compares folder sizes of two scans and answers "what grew since last time?".
public struct ScanGrowthItem: Identifiable, Equatable, Sendable {
    public var id: String { path }
    public let path: String
    public let title: String
    public let previousBytes: Int64
    public let currentBytes: Int64

    public var deltaBytes: Int64 { currentBytes - previousBytes }
}

public struct ScanSizeIndex: Codable, Equatable, Sendable {
    public let date: Date
    public let sizes: [String: Int64]
    public let scopeFDA: Bool?
    public let volumeAlias: String?

    public init(date: Date, sizes: [String: Int64], scopeFDA: Bool? = nil, volumeAlias: String? = nil) {
        self.date = date
        self.sizes = sizes
        self.scopeFDA = scopeFDA
        self.volumeAlias = volumeAlias
    }

    private enum CodingKeys: String, CodingKey {
        case date, sizes, scopeFDA, volumeAlias
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        date = try c.decode(Date.self, forKey: .date)
        sizes = try c.decodeIfPresent([String: Int64].self, forKey: .sizes) ?? [:]
        scopeFDA = try c.decodeIfPresent(Bool.self, forKey: .scopeFDA)
        volumeAlias = try c.decodeIfPresent(String.self, forKey: .volumeAlias)
    }

    /// Keeps only what is big enough to matter, so the file stays small.
    public init(
        snapshot: SavedScanSnapshot,
        minimumBytes: Int64 = 20_000_000,
        scopeFDA: Bool? = nil,
        volumeAlias: String? = nil
    ) {
        var sizes: [String: Int64] = [:]
        func add(_ url: URL, _ bytes: Int64) {
            guard bytes >= minimumBytes else { return }
            sizes[url.standardizedFileURL.path] = bytes
        }
        for app in snapshot.apps { for file in app.relatedFiles { add(file.url, file.sizeBytes) } }
        for item in snapshot.clutter where item.section == .cachesAndDev || item.section == .orphans { add(item.url, item.sizeBytes) }
        for item in snapshot.hiddenHeavyItems { add(item.url, item.sizeBytes) }
        self.init(date: snapshot.savedAt, sizes: sizes, scopeFDA: scopeFDA, volumeAlias: volumeAlias)
    }
}

public enum ScanGrowth {
    /// Scope-aware comparison enforcing matching FDA and volume alias (`#26`) so enabling Full Disk Access
    /// or switching volumes NEVER fabricates growth on "Прошлый скан".
    public static func compareWithScope(
        previous: ScanSizeIndex,
        current: ScanSizeIndex,
        minimumDelta: Int64 = 100_000_000,
        limit: Int = 6
    ) -> (items: [ScanGrowthItem], scopeMismatchNote: String?) {
        if let prevFDA = previous.scopeFDA, let currFDA = current.scopeFDA, prevFDA != currFDA {
            return (
                [],
                "Охват доступа (Full Disk Access) изменился с прошлого скана — сравнение отключено, чтобы не искажать рост."
            )
        }
        if previous.scopeFDA == nil && current.scopeFDA != nil {
            return (
                [],
                "Прошлый скан не содержит сведений об охвате FDA — сравнение появится после следующей проверки."
            )
        }
        if let prevVol = previous.volumeAlias, let currVol = current.volumeAlias, !prevVol.isEmpty, !currVol.isEmpty, prevVol != currVol {
            return (
                [],
                "Сменился системный том с прошлого скана — сравнение отключено."
            )
        }
        return (compare(previous: previous, current: current, minimumDelta: minimumDelta, limit: limit), nil)
    }

    public static func compare(
        previous: ScanSizeIndex,
        current: ScanSizeIndex,
        minimumDelta: Int64 = 100_000_000,
        limit: Int = 6
    ) -> [ScanGrowthItem] {
        let grown = current.sizes.compactMap { path, bytes -> ScanGrowthItem? in
            // A path missing from the old index is "new or was small": without its old size the growth is unknown,
            // and a new installation is not growth.
            guard let before = previous.sizes[path], bytes - before >= minimumDelta else { return nil }
            return ScanGrowthItem(
                path: path, title: (path as NSString).lastPathComponent, previousBytes: before, currentBytes: bytes
            )
        }
        .sorted { $0.deltaBytes != $1.deltaBytes ? $0.deltaBytes > $1.deltaBytes : $0.path < $1.path }

        // Show the folder that grew, not also every parent above it.
        var kept: [ScanGrowthItem] = []
        for item in grown.sorted(by: { $0.path.count > $1.path.count }) {
            let nested = kept.filter { $0.path.hasPrefix(item.path + "/") }.reduce(Int64(0)) { $0 + $1.deltaBytes }
            if nested * 10 >= item.deltaBytes * 8 { continue }
            kept.append(item)
        }
        let paths = Set(kept.map(\.path))
        return Array(grown.filter { paths.contains($0.path) }.prefix(limit))
    }

    public static func load(from url: URL = AppPaths.scanSizesURL) -> ScanSizeIndex? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder.decode(ScanSizeIndex.self, from: data)
    }

    public static func save(_ index: ScanSizeIndex, to url: URL = AppPaths.scanSizesURL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(index) else { return }
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        chmod(dir.path, 0o700)
        try? data.write(to: url, options: .atomic)
        chmod(url.path, 0o600)
    }
}
