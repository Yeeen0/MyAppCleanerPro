import Foundation

/// A set of removed paths that also covers everything below them.
/// Each lookup walks up the parents of one path instead of comparing it with every removed path.
public struct RemovedPathSet: Sendable {
    private let paths: Set<String>

    public init(_ paths: Set<String>) { self.paths = paths }

    public var isEmpty: Bool { paths.isEmpty }

    public func contains(_ url: URL) -> Bool {
        var path = url.standardizedFileURL.path
        while !path.isEmpty {
            if paths.contains(path) { return true }
            guard let slash = path.lastIndex(of: "/"), slash > path.startIndex else { return false }
            path = String(path[..<slash])
        }
        return false
    }

    /// True when at least one deleted path lives strictly inside `url` (a descendant subfolder or file).
    public func containsDescendant(of url: URL) -> Bool {
        let std = url.standardizedFileURL.path
        let prefix = std.hasSuffix("/") ? std : std + "/"
        return paths.contains { $0.hasPrefix(prefix) }
    }
}

public struct DeletionJob: Sendable {
    public typealias Target = (url: URL, sizeBytes: Int64, isProtected: Bool)

    public let targets: [Target]
    public let permanent: Bool
    public let quitRunning: Bool
    public let summary: String
    public let helperPath: String?
    public let plan: DeletionPlan?

    public init(
        targets: [Target],
        permanent: Bool,
        quitRunning: Bool,
        summary: String,
        helperPath: String?,
        plan: DeletionPlan? = nil
    ) {
        self.targets = targets
        self.permanent = permanent
        self.quitRunning = quitRunning
        self.summary = summary
        self.helperPath = helperPath
        self.plan = plan
    }
}

public struct DeletionReport: Sendable {
    public fileprivate(set) var removedPaths = Set<String>()
    public fileprivate(set) var trashed: [TrashedFileRecord] = []
    public fileprivate(set) var quarantineBatchID: UUID? = nil
    public fileprivate(set) var quarantinedCount: Int = 0
    public fileprivate(set) var permanentlyDeletedCount: Int = 0
    public fileprivate(set) var errors: [String] = []
    public fileprivate(set) var stubCount = 0
    public fileprivate(set) var stubBytes: Int64 = 0
    public fileprivate(set) var freedBytes: Int64 = 0
    /// Measured increase in available volume space for permanent deletions (legacy field).
    public fileprivate(set) var volumeDeltaBytes: Int64? = nil
    /// Signed per-volume available capacity observations across the operation (`P1.1`).
    public fileprivate(set) var volumeObservations: [VolumeObservation] = []
    public fileprivate(set) var needsFDA = false
    public fileprivate(set) var wasCancelled = false
}

/// Runs one deletion from start to finish: first inside the app, which has Full Disk Access, and then a
/// single administrator request for whatever belongs to root. Both modes, Trash and permanent, share it.
public enum DeletionRunner {
    public static func run(
        _ job: DeletionJob,
        isCancelled: @escaping @Sendable () -> Bool,
        onPhase: @escaping @Sendable (_ label: String, _ total: Int) -> Void,
        onProgress: @escaping @Sendable (PrivilegedDeleteProgress) -> Void
    ) -> DeletionReport {
        var report = DeletionReport()
        let baselines = VolumeSampler.sampleBefore(urls: job.targets.map(\.url))
        var expectedIdentities: [String: TargetFileIdentity] = [:]
        if let planItems = job.plan?.items {
            for item in planItems {
                if let id = item.expectedIdentity {
                    expectedIdentities[item.url.standardizedFileURL.path] = id
                }
            }
        }
        let local = job.permanent
            ? CleanupService.shredLocally(
                items: job.targets,
                quitRunning: job.quitRunning,
                expectedIdentities: expectedIdentities,
                isCancelled: isCancelled
            )
            : CleanupService.moveToTrash(
                items: job.targets,
                summaryTitle: job.summary,
                recordHistory: false,
                quitRunning: job.quitRunning,
                expectedIdentities: expectedIdentities,
                isCancelled: isCancelled
            )

        report.removedPaths = Set(local.movedURLs.map { $0.standardizedFileURL.path })
        report.trashed = local.batch?.records ?? []
        if job.permanent {
            report.permanentlyDeletedCount = local.movedURLs.count
        }
        report.freedBytes = local.freedBytes
        report.stubCount = local.benignStubURLs.count
        report.stubBytes = local.benignStubBytes
        report.needsFDA = local.needsFDA
        report.errors = local.failed.map { "\($0.url.lastPathComponent): \($0.reason)" }

        if !local.needsElevation.isEmpty && !isCancelled() {
            if let helper = job.helperPath {
                onPhase("Запрос прав администратора (\(RUFormat.items(local.needsElevation.count)))...", local.needsElevation.count)
                elevate(
                    local.needsElevation.map(\.url.path),
                    expectedIdentities: expectedIdentities,
                    job: job,
                    helper: helper,
                    isCancelled: isCancelled,
                    onProgress: onProgress,
                    into: &report
                )
            } else {
                report.errors.append("Нет прав доступа, а helper-модуль macguard-smc не найден.")
            }
        }
        report.wasCancelled = isCancelled()
        report.volumeObservations = VolumeSampler.sampleAfter(baselines: baselines)

        if !report.removedPaths.isEmpty {
            let signedDelta = report.volumeObservations.first?.delta
            let delta: Int64? = job.permanent ? signedDelta.map { max(0, $0) } : nil
            report.volumeDeltaBytes = delta
            CleanupService.appendHistory(CleanupHistoryEntry(
                itemCount: report.removedPaths.count,
                freedBytes: report.freedBytes,
                summary: job.summary,
                actionKind: job.permanent ? .permanentlyDeleted : .movedToTrash,
                volumeDeltaBytes: delta
            ))
        }
        return report
    }

    private static func elevate(
        _ paths: [String],
        expectedIdentities: [String: TargetFileIdentity],
        job: DeletionJob,
        helper: String,
        isCancelled: @escaping @Sendable () -> Bool,
        onProgress: @escaping @Sendable (PrivilegedDeleteProgress) -> Void,
        into report: inout DeletionReport
    ) {
        let operation: PrivilegedOperationKind = job.permanent ? .permanentDelete : .quarantine
        let filteredIDs = expectedIdentities.filter { paths.contains($0.key) }
        let manifest = PrivilegedManifest(
            operation: operation,
            paths: paths,
            summary: job.summary,
            quitRunningApps: job.quitRunning,
            expectedIdentities: filteredIDs.isEmpty ? nil : filteredIDs
        )
        let response = CleanupService.runPrivilegedOperation(
            helperPath: helper, manifest: manifest, isCancelled: isCancelled, onProgress: onProgress
        )
        // Stopping on request is not an error worth an alert.
        if let fatal = response.fatalError, !isCancelled() { report.errors.append(fatal) }
        if let batchID = response.quarantineBatchID {
            report.quarantineBatchID = batchID
        }
        for result in response.results {
            let original = URL(fileURLWithPath: result.originalPath)
            if result.success {
                report.removedPaths.insert(original.standardizedFileURL.path)
                report.freedBytes += result.sizeBytes
                if job.permanent {
                    report.permanentlyDeletedCount += 1
                } else {
                    report.quarantinedCount += 1
                }
            } else if let error = result.error {
                report.errors.append("\(original.lastPathComponent): \(error)")
            }
        }
    }
}
