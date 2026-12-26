import Foundation
import Darwin

/// Signed available-space observation for a single mounted volume across one operation (`P1.1`, `#16`).
/// Initial `before`/`after` values are immutable once sampled and bound strictly to verified `volumeUUID`.
/// Any later resample is stored separately in `lateAfter`/`lateMeasuredAt` so external activity never overwrites the original measurement.
public struct VolumeObservation: Codable, Equatable, Identifiable, Sendable {
    public var id: String { volumeID }
    public let volumeID: String
    /// Verified kernel volume UUID (`URLResourceKey.volumeUUIDStringKey`). `nil` means UUID could not be verified.
    public let volumeUUID: String?
    public let volumeName: String
    public let mountPath: String
    public let before: Int64?
    public let after: Int64?
    public let measuredAt: Date
    public let lateAfter: Int64?
    public let lateMeasuredAt: Date?

    public var delta: Int64? {
        guard let before, let after, before >= 0, after >= 0 else { return nil }
        return after - before
    }

    public var lateDelta: Int64? {
        guard let before, let lateAfter, before >= 0, lateAfter >= 0 else { return nil }
        return lateAfter - before
    }

    public init(
        volumeID: String,
        volumeUUID: String? = nil,
        volumeName: String,
        mountPath: String = "/",
        before: Int64?,
        after: Int64?,
        measuredAt: Date = Date(),
        lateAfter: Int64? = nil,
        lateMeasuredAt: Date? = nil
    ) {
        self.volumeID = volumeID
        self.volumeUUID = volumeUUID
        self.volumeName = volumeName
        self.mountPath = mountPath
        self.before = before
        self.after = after
        self.measuredAt = measuredAt
        self.lateAfter = lateAfter
        self.lateMeasuredAt = lateMeasuredAt
    }

    private enum CodingKeys: String, CodingKey {
        case volumeID, volumeUUID, volumeName, mountPath, before, after, measuredAt, lateAfter, lateMeasuredAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        volumeID = try c.decode(String.self, forKey: .volumeID)
        volumeUUID = try c.decodeIfPresent(String.self, forKey: .volumeUUID)
        volumeName = try c.decodeIfPresent(String.self, forKey: .volumeName) ?? "Том"
        mountPath = try c.decodeIfPresent(String.self, forKey: .mountPath) ?? "/"
        before = try c.decodeIfPresent(Int64.self, forKey: .before)
        after = try c.decodeIfPresent(Int64.self, forKey: .after)
        measuredAt = try c.decodeIfPresent(Date.self, forKey: .measuredAt) ?? Date()
        lateAfter = try c.decodeIfPresent(Int64.self, forKey: .lateAfter)
        lateMeasuredAt = try c.decodeIfPresent(Date.self, forKey: .lateMeasuredAt)
    }

    public func withLateSample(_ newAfter: Int64?, at date: Date) -> VolumeObservation {
        VolumeObservation(
            volumeID: volumeID,
            volumeUUID: volumeUUID,
            volumeName: volumeName,
            mountPath: mountPath,
            before: before,
            after: after,
            measuredAt: measuredAt,
            lateAfter: newAfter,
            lateMeasuredAt: newAfter != nil ? date : nil
        )
    }
}

/// Samples fresh, uncached `volumeAvailableCapacityKey` per affected volume before and after an operation,
/// verifying `volumeUUIDStringKey` across both samples so a swapped/unmounted volume NEVER produces a bogus delta (`#16`).
public enum VolumeSampler {
    public struct Baseline: Sendable {
        public let volumeID: String
        public let volumeUUID: String?
        public let volumeName: String
        public let mountPath: String
        public let freeBefore: Int64?

        public init(volumeID: String, volumeUUID: String?, volumeName: String, mountPath: String, freeBefore: Int64?) {
            self.volumeID = volumeID
            self.volumeUUID = volumeUUID
            self.volumeName = volumeName
            self.mountPath = mountPath
            self.freeBefore = freeBefore
        }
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
                volumeID: info.volumeUUID ?? (stdMount == "/" ? "root-volume" : "vol-\(stdMount.hashValue)"),
                volumeUUID: info.volumeUUID,
                volumeName: info.volumeName,
                mountPath: stdMount,
                freeBefore: info.freeBytes
            ))
        }
        return baselines
    }

    public static func sampleAfter(
        baselines: [Baseline],
        reader: (String) -> (volumeUUID: String?, volumeName: String, freeBytes: Int64?) = readFreshVolumeInfo(atMountPath:)
    ) -> [VolumeObservation] {
        let now = Date()
        return baselines.map { base in
            let current = reader(base.mountPath)
            // Verify UUID identity matches! If volume vanished, UUID is unreliable, or a different volume mounted -> nil!
            let uuidMatches: Bool = {
                guard let bUUID = base.volumeUUID, let cUUID = current.volumeUUID, !bUUID.isEmpty else { return false }
                return bUUID == cUUID
            }()
            return VolumeObservation(
                volumeID: base.volumeID,
                volumeUUID: base.volumeUUID,
                volumeName: base.volumeName,
                mountPath: base.mountPath,
                before: base.freeBefore,
                after: uuidMatches ? current.freeBytes : nil,
                measuredAt: now
            )
        }
    }

    /// Takes a separate late measurement WITHOUT overwriting initial `after` (`#16`), enforcing UUID identity match.
    public static func resample(
        observations: [VolumeObservation],
        reader: (String) -> (volumeUUID: String?, volumeName: String, freeBytes: Int64?) = readFreshVolumeInfo(atMountPath:)
    ) -> [VolumeObservation] {
        let now = Date()
        return observations.map { obs in
            guard let expectedUUID = obs.volumeUUID, !expectedUUID.isEmpty else {
                return obs.withLateSample(nil, at: now)
            }
            let current = reader(obs.mountPath)
            guard current.volumeUUID == expectedUUID else {
                return obs.withLateSample(nil, at: now)
            }
            return obs.withLateSample(current.freeBytes, at: now)
        }
    }

    public static func readFreshVolumeInfo(atMountPath mountPath: String) -> (volumeUUID: String?, volumeName: String, freeBytes: Int64?) {
        let url = URL(fileURLWithPath: mountPath)
        let values = try? url.resourceValues(forKeys: [
            .volumeUUIDStringKey,
            .volumeNameKey,
            .volumeAvailableCapacityKey
        ])
        let uuid = values?.volumeUUIDString
        let name = values?.volumeName ?? (mountPath == "/" ? "Macintosh HD" : url.lastPathComponent)
        let free = values?.volumeAvailableCapacity.map { Int64($0) }
        return (uuid, name, free)
    }
}

/// Immutable honest receipt of a single deletion execution (`P1.1`, `#16`, `#17`).
/// Separates processed allocated bytes from signed APFS volume free-space delta, enforces mutually exclusive target outcomes,
/// and links strictly to `undoEntryID`.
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
    /// Targets that had already disappeared before execution — never counted as deleted or freed (`#17`).
    public let absentCount: Int
    public let failed: Int
    public let skipped: Int
    public let remaining: Int
    public let processedAllocatedBytes: Int64
    public let observations: [VolumeObservation]
    public let cancelled: Bool
    public let needsFDA: Bool
    public let operationError: String?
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
        absentCount: Int = 0,
        failed: Int = 0,
        skipped: Int = 0,
        remaining: Int = 0,
        processedAllocatedBytes: Int64 = 0,
        observations: [VolumeObservation] = [],
        cancelled: Bool = false,
        needsFDA: Bool = false,
        operationError: String? = nil,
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
        self.absentCount = absentCount
        self.failed = failed
        self.skipped = skipped
        self.remaining = remaining
        self.processedAllocatedBytes = processedAllocatedBytes
        self.observations = observations
        self.cancelled = cancelled
        self.needsFDA = needsFDA
        self.operationError = operationError
        self.itemNames = itemNames
        self.errorSamples = errorSamples
    }

    private enum CodingKeys: String, CodingKey {
        case id, planID, undoEntryID, date, summary, mode
        case movedToTrash, quarantined, permanentlyDeleted, absentCount, failed, skipped, remaining
        case processedAllocatedBytes, observations, cancelled, needsFDA, operationError, itemNames, errorSamples
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        planID = try c.decode(UUID.self, forKey: .planID)
        undoEntryID = try c.decodeIfPresent(UUID.self, forKey: .undoEntryID)
        date = try c.decode(Date.self, forKey: .date)
        summary = try c.decode(String.self, forKey: .summary)
        mode = try c.decode(DeletionMode.self, forKey: .mode)
        movedToTrash = try c.decodeIfPresent(Int.self, forKey: .movedToTrash) ?? 0
        quarantined = try c.decodeIfPresent(Int.self, forKey: .quarantined) ?? 0
        permanentlyDeleted = try c.decodeIfPresent(Int.self, forKey: .permanentlyDeleted) ?? 0
        absentCount = try c.decodeIfPresent(Int.self, forKey: .absentCount) ?? 0
        failed = try c.decodeIfPresent(Int.self, forKey: .failed) ?? 0
        skipped = try c.decodeIfPresent(Int.self, forKey: .skipped) ?? 0
        remaining = try c.decodeIfPresent(Int.self, forKey: .remaining) ?? 0
        processedAllocatedBytes = try c.decodeIfPresent(Int64.self, forKey: .processedAllocatedBytes) ?? 0
        observations = try c.decodeIfPresent([VolumeObservation].self, forKey: .observations) ?? []
        cancelled = try c.decodeIfPresent(Bool.self, forKey: .cancelled) ?? false
        needsFDA = try c.decodeIfPresent(Bool.self, forKey: .needsFDA) ?? false
        operationError = try c.decodeIfPresent(String.self, forKey: .operationError)
        itemNames = try c.decodeIfPresent([String].self, forKey: .itemNames) ?? []
        errorSamples = try c.decodeIfPresent([String].self, forKey: .errorSamples) ?? []
    }

    public var totalSucceeded: Int { movedToTrash + quarantined + permanentlyDeleted }
    public var totalAccountedTargets: Int {
        movedToTrash + quarantined + permanentlyDeleted + absentCount + skipped + failed + remaining
    }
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
        if absentCount > 0 && failed == 0 {
            return "Объекты уже отсутствовали (\(RUFormat.items(absentCount)))"
        }
        return failed > 0 ? "Не удалось обработать \(RUFormat.items(failed))" : "Изменений нет"
    }

    public var subtitleMetrics: String {
        var parts: [String] = []
        if totalSucceeded > 0 {
            parts.append("\(RUFormat.items(totalSucceeded)) · \(RUFormat.bytes(processedAllocatedBytes)) на диске")
        }
        if absentCount > 0 { parts.append("уже отсутствовало: \(absentCount)") }
        if skipped > 0 { parts.append("пропущено: \(skipped)") }
        if failed > 0 { parts.append("ошибок: \(failed)") }
        return parts.isEmpty ? summary : parts.joined(separator: " · ")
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
            return "Изменение свободного места характеризует весь том за время операции (снимки APFS и общие блоки могут удерживать часть пространства)."
        }
        if quarantined > 0 {
            return "Файлы перенесены в приватный системный карантин root и могут быть восстановлены через ⌘Z."
        }
        if absentCount > 0 && totalSucceeded == 0 {
            return "Выбранные объекты уже исчезли с диска до начала операции."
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
            absentCount: absentCount,
            failed: failed,
            skipped: skipped,
            remaining: remaining,
            processedAllocatedBytes: processedAllocatedBytes,
            observations: updated,
            cancelled: cancelled,
            needsFDA: needsFDA,
            operationError: operationError,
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

/// Serialized, monotonic-version local receipt store (`0600`, `#25`).
public enum OperationReceiptStore {
    private static let serialQueue = DispatchQueue(label: "com.appcleanerpro.receipts", qos: .utility)
    private static let versionLock = NSLock()
    private static var latestVersion: Int = 0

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

    public static func saveSerialized(_ receipts: [OperationReceipt], to url: URL = defaultURL) {
        versionLock.lock()
        latestVersion += 1
        let myVersion = latestVersion
        versionLock.unlock()

        serialQueue.async {
            versionLock.lock()
            let isCurrent = (myVersion == latestVersion)
            versionLock.unlock()
            guard isCurrent else { return }
            save(receipts, to: url)
        }
    }
}
