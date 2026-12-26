import Foundation
import Darwin

/// Signed available-space observation for a single mounted volume across one operation.
/// Uses an opaque volume identifier (UUID or mount name) rather than user-identifying paths.
public struct VolumeObservation: Codable, Equatable, Identifiable, Sendable {
    public var id: String { volumeID }
    public let volumeID: String
    public let volumeName: String
    public let mountPath: String
    public let before: Int64?
    public let after: Int64?
    public let measuredAt: Date

    public var delta: Int64? {
        guard let before, let after, before >= 0, after >= 0 else { return nil }
        return after - before
    }

    public init(
        volumeID: String,
        volumeName: String,
        mountPath: String = "/",
        before: Int64?,
        after: Int64?,
        measuredAt: Date = Date()
    ) {
        self.volumeID = volumeID
        self.volumeName = volumeName
        self.mountPath = mountPath
        self.before = before
        self.after = after
        self.measuredAt = measuredAt
    }

    private enum CodingKeys: String, CodingKey {
        case volumeID, volumeName, mountPath, before, after, measuredAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        volumeID = try c.decode(String.self, forKey: .volumeID)
        volumeName = try c.decodeIfPresent(String.self, forKey: .volumeName) ?? "Том"
        mountPath = try c.decodeIfPresent(String.self, forKey: .mountPath) ?? "/"
        before = try c.decodeIfPresent(Int64.self, forKey: .before)
        after = try c.decodeIfPresent(Int64.self, forKey: .after)
        measuredAt = try c.decodeIfPresent(Date.self, forKey: .measuredAt) ?? Date()
    }
}

/// Samples fresh, uncached `volumeAvailableCapacityKey` per affected volume before and after an operation.
public enum VolumeSampler {
    public struct Baseline: Sendable {
        public let volumeID: String
        public let volumeName: String
        public let mountPath: String
        public let freeBefore: Int64?
    }

    public static func sampleBefore(urls: [URL]) -> [Baseline] {
        var seenMounts = Set<String>()
        var baselines: [Baseline] = []

        let mounts: [String] = urls.isEmpty ? ["/"] : urls.map { DeletionPlanItem.detectVolumePath(for: $0) }
        for mount in mounts {
            let stdMount = URL(fileURLWithPath: mount).standardizedFileURL.path
            guard seenMounts.insert(stdMount).inserted else { continue }
            let info = readFreshVolumeInfo(atMountPath: stdMount)
            baselines.append(Baseline(
                volumeID: info.volumeID,
                volumeName: info.volumeName,
                mountPath: stdMount,
                freeBefore: info.freeBytes
            ))
        }
        return baselines
    }

    public static func sampleAfter(baselines: [Baseline]) -> [VolumeObservation] {
        let now = Date()
        return baselines.map { base in
            let after = readFreshVolumeInfo(atMountPath: base.mountPath).freeBytes
            return VolumeObservation(
                volumeID: base.volumeID,
                volumeName: base.volumeName,
                mountPath: base.mountPath,
                before: base.freeBefore,
                after: after,
                measuredAt: now
            )
        }
    }

    public static func resample(observations: [VolumeObservation]) -> [VolumeObservation] {
        let now = Date()
        return observations.map { obs in
            let freshAfter = readFreshVolumeInfo(atMountPath: obs.mountPath).freeBytes
            return VolumeObservation(
                volumeID: obs.volumeID,
                volumeName: obs.volumeName,
                mountPath: obs.mountPath,
                before: obs.before,
                after: freshAfter,
                measuredAt: now
            )
        }
    }

    private static func readFreshVolumeInfo(atMountPath mountPath: String) -> (volumeID: String, volumeName: String, freeBytes: Int64?) {
        // Fresh URL guarantees URLResourceValues does not return a stale cached value.
        let url = URL(fileURLWithPath: mountPath)
        let values = try? url.resourceValues(forKeys: [
            .volumeUUIDStringKey,
            .volumeNameKey,
            .volumeAvailableCapacityKey
        ])
        let uuid = values?.volumeUUIDString ?? (mountPath == "/" ? "root-volume" : "vol-\(mountPath.hashValue)")
        let name = values?.volumeName ?? (mountPath == "/" ? "Macintosh HD" : url.lastPathComponent)
        let free = values?.volumeAvailableCapacity.map { Int64($0) }
        return (uuid, name, free)
    }
}

/// Immutable honest receipt of a single deletion execution (`P1.1`).
/// Separates processed allocated bytes from real signed APFS volume free-space delta and links strictly to `undoEntryID`.
public struct OperationReceipt: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let planID: UUID
    public let undoEntryID: UUID?
    public let date: Date
    public let summary: String
    public let mode: DeletionMode
    public let movedToTrash: Int
    public let quarantined: Int
    public let permanentlyDeleted: Int
    public let failed: Int
    public let skipped: Int
    public let remaining: Int
    public let processedAllocatedBytes: Int64
    public let observations: [VolumeObservation]
    public let cancelled: Bool
    public let needsFDA: Bool
    public let itemNames: [String]
    public let errorSamples: [String]

    public init(
        id: UUID = UUID(),
        planID: UUID,
        undoEntryID: UUID? = nil,
        date: Date = Date(),
        summary: String,
        mode: DeletionMode,
        movedToTrash: Int = 0,
        quarantined: Int = 0,
        permanentlyDeleted: Int = 0,
        failed: Int = 0,
        skipped: Int = 0,
        remaining: Int = 0,
        processedAllocatedBytes: Int64 = 0,
        observations: [VolumeObservation] = [],
        cancelled: Bool = false,
        needsFDA: Bool = false,
        itemNames: [String] = [],
        errorSamples: [String] = []
    ) {
        self.id = id
        self.planID = planID
        self.undoEntryID = undoEntryID
        self.date = date
        self.summary = summary
        self.mode = mode
        self.movedToTrash = movedToTrash
        self.quarantined = quarantined
        self.permanentlyDeleted = permanentlyDeleted
        self.failed = failed
        self.skipped = skipped
        self.remaining = remaining
        self.processedAllocatedBytes = processedAllocatedBytes
        self.observations = observations
        self.cancelled = cancelled
        self.needsFDA = needsFDA
        self.itemNames = itemNames
        self.errorSamples = errorSamples
    }

    public var totalSucceeded: Int { movedToTrash + quarantined + permanentlyDeleted }
    public var isFullyReversible: Bool {
        undoEntryID != nil && permanentlyDeleted == 0 && failed == 0 && !cancelled && (movedToTrash > 0 || quarantined > 0)
    }
    public var isMixedReversible: Bool { movedToTrash > 0 && quarantined > 0 }
    public var primaryObservation: VolumeObservation? { observations.first }

    public var headlineTitle: String {
        if cancelled {
            return totalSucceeded == 0 ? "Операция остановлена" : "Остановлено · обработано \(RUFormat.items(totalSucceeded))"
        }
        if isMixedReversible {
            return "В Корзину \(movedToTrash) · В карантин \(quarantined)"
        }
        if permanentlyDeleted > 0 {
            return "Удалено навсегда · \(RUFormat.items(permanentlyDeleted))"
        }
        if quarantined > 0 && movedToTrash == 0 {
            return "В системный карантин · \(RUFormat.items(quarantined))"
        }
        if movedToTrash > 0 {
            return "В Корзину macOS"
        }
        return failed > 0 ? "Не удалось обработать \(RUFormat.items(failed))" : "Изменений нет"
    }

    public var subtitleMetrics: String {
        if totalSucceeded > 0 {
            return "\(RUFormat.items(totalSucceeded)) · \(RUFormat.bytes(processedAllocatedBytes)) на диске"
        }
        return failed > 0 ? "Ошибок: \(failed)" : summary
    }

    public var honestyExplanation: String {
        if permanentlyDeleted == 0 && movedToTrash > 0 && quarantined == 0 {
            return "Пока файлы находятся в Корзине macOS, они продолжают занимать место на диске."
        }
        if isMixedReversible {
            return "Для возврата \(RUFormat.items(quarantined)) из системного карантина потребуется пароль администратора."
        }
        if permanentlyDeleted > 0 {
            if let delta = primaryObservation?.delta, delta < 0 {
                return "За время операции свободного места стало меньше на \(RUFormat.bytes(-delta)) — параллельно на диск записывали другие процессы или снимки APFS."
            }
            return "Изменение свободного места за время операции (снимки APFS и общие блоки могут удерживать часть пространства)."
        }
        if quarantined > 0 {
            return "Файлы перенесены в приватный системный карантин root и могут быть восстановлены через ⌘Z."
        }
        return "Операция завершена."
    }

    public func withUpdatedObservations(_ updated: [VolumeObservation]) -> OperationReceipt {
        OperationReceipt(
            id: id,
            planID: planID,
            undoEntryID: undoEntryID,
            date: date,
            summary: summary,
            mode: mode,
            movedToTrash: movedToTrash,
            quarantined: quarantined,
            permanentlyDeleted: permanentlyDeleted,
            failed: failed,
            skipped: skipped,
            remaining: remaining,
            processedAllocatedBytes: processedAllocatedBytes,
            observations: updated,
            cancelled: cancelled,
            needsFDA: needsFDA,
            itemNames: itemNames,
            errorSamples: errorSamples
        )
    }

    public static func formattedSignedDelta(_ delta: Int64?) -> String {
        guard let delta else { return "—" }
        if delta == 0 { return "0 Б" }
        if delta > 0 { return "+\(RUFormat.bytes(delta))" }
        return "−\(RUFormat.bytes(-delta))"
    }
}

/// Persists latest operation receipts locally (`0600`) separately from the mandatory Undo journal.
public enum OperationReceiptStore {
    public static var defaultURL: URL {
        AppPaths.userSupportDir.appendingPathComponent("operation-receipts.json")
    }

    public static func load(from url: URL = defaultURL) -> [OperationReceipt] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return (try? dec.decode([OperationReceipt].self, from: data)) ?? []
    }

    public static func save(_ receipts: [OperationReceipt], to url: URL = defaultURL) {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        chmod(dir.path, 0o700)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted]
        if let data = try? enc.encode(Array(receipts.prefix(40))) {
            try? data.write(to: url, options: .atomic)
            chmod(url.path, 0o600)
        }
    }
}
