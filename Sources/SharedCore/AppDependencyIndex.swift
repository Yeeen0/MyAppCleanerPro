import Foundation

/// Single entry inside an App X-Ray read-only removal simulation (`P1.3`).
public struct AppXRayEntry: Identifiable, Equatable, Sendable {
    public var id: String { url.standardizedFileURL.path }
    public let url: URL
    public let title: String
    public let kindLabel: String
    public let sizeBytes: Int64
    public let note: String

    public init(url: URL, title: String, kindLabel: String, sizeBytes: Int64, note: String) {
        self.url = url
        self.title = title
        self.kindLabel = kindLabel
        self.sizeBytes = sizeBytes
        self.note = note
    }
}

/// Shared resource entry showing every other installed application instance that depends on the same container/group/bundleID.
public struct AppXRaySharedEntry: Identifiable, Equatable, Sendable {
    public var id: String { url.standardizedFileURL.path }
    public let url: URL
    public let title: String
    public let sizeBytes: Int64
    public let otherOwners: [String]
    public let reason: String

    public init(url: URL, title: String, sizeBytes: Int64, otherOwners: [String], reason: String) {
        self.url = url
        self.title = title
        self.sizeBytes = sizeBytes
        self.otherOwners = otherOwners
        self.reason = reason
    }
}

/// Read-only simulation result answering "What stays working if I remove this app?".
/// Strictly never modifies files, launchd items, or running processes.
public struct AppRemovalSimulation: Equatable, Sendable {
    public let targetAppName: String
    public let targetBundlePath: String
    public let leavingWithApp: [AppXRayEntry]
    public let mayStayInLaunchd: [AppXRayEntry]
    public let neededByOtherApps: [AppXRaySharedEntry]
    public let siblingAppCopies: [String]
    public let partialInspectionNote: String?

    public init(
        targetAppName: String,
        targetBundlePath: String,
        leavingWithApp: [AppXRayEntry],
        mayStayInLaunchd: [AppXRayEntry],
        neededByOtherApps: [AppXRaySharedEntry],
        siblingAppCopies: [String],
        partialInspectionNote: String? = nil
    ) {
        self.targetAppName = targetAppName
        self.targetBundlePath = targetBundlePath
        self.leavingWithApp = leavingWithApp
        self.mayStayInLaunchd = mayStayInLaunchd
        self.neededByOtherApps = neededByOtherApps
        self.siblingAppCopies = siblingAppCopies
        self.partialInspectionNote = partialInspectionNote
    }

    public var totalLeavingBytes: Int64 { leavingWithApp.reduce(0) { $0 + $1.sizeBytes } }
    public var totalSharedBytes: Int64 { neededByOtherApps.reduce(0) { $0 + $1.sizeBytes } }
}

/// Unified reverse ownership & dependency index across all scanned application instances (`P1.3` & `#09`).
/// Shared by `AppScanner` auto-selection, `AppDetailSheet` / `EvidenceRow`, `AppRelationsView` (X-Ray),
/// and `DeletionPlan` so X-Ray, preview, and execution ALWAYS agree on shared owners.
///
/// Only PROVEN ownership (signed App Groups, proven related files, or live sibling copies with the same `bundleID`)
/// counts as a confirmed co-owner — name heuristics and unverified legacy items never claim ownership.
public struct AppDependencyIndex: Sendable {
    public struct InstanceKey: Hashable, Sendable {
        public let bundlePath: String
        public let bundleID: String
        public let appName: String

        public init(bundlePath: String, bundleID: String, appName: String) {
            self.bundlePath = URL(fileURLWithPath: bundlePath).standardizedFileURL.path
            self.bundleID = bundleID
            self.appName = appName
        }
    }

    private let instancesByPath: [String: InstanceKey]
    private let groupToOwners: [String: [InstanceKey]]
    private let pathToOwners: [String: [InstanceKey]]
    private let bundleIDToInstances: [String: [InstanceKey]]

    public init(
        apps: [InstalledAppItem],
        appGroupsProvider: (String) -> Set<String> = { CodeSignatureInspector.appGroups(ofAppAt: $0) }
    ) {
        var byPath: [String: InstanceKey] = [:]
        var groups: [String: [InstanceKey]] = [:]
        var paths: [String: [InstanceKey]] = [:]
        var byBundleID: [String: [InstanceKey]] = [:]

        for app in apps {
            let stdAppPath = app.url.standardizedFileURL.path
            let inst = InstanceKey(bundlePath: stdAppPath, bundleID: app.bundleID, appName: app.name)
            byPath[stdAppPath] = inst
            if !app.bundleID.isEmpty && !app.isAlreadyInTrash {
                byBundleID[app.bundleID.lowercased(), default: []].append(inst)
            }

            let signedGroups = appGroupsProvider(stdAppPath)
            for g in signedGroups {
                groups[g.lowercased(), default: []].append(inst)
            }

            for file in app.relatedFiles where file.kind != .appBundle && file.provenance.isProven {
                let fPath = file.url.standardizedFileURL.path
                paths[fPath, default: []].append(inst)
                if file.kind == .groupContainer {
                    let gName = file.url.lastPathComponent.lowercased()
                    groups[gName, default: []].append(inst)
                }
            }
        }

        self.instancesByPath = byPath
        self.groupToOwners = groups
        self.pathToOwners = paths
        self.bundleIDToInstances = byBundleID
    }

    /// Returns surviving live sibling copies of the same `bundleID` excluding `removedPaths`.
    public func survivingSiblings(
        for target: InstalledAppItem,
        alsoRemovingBundlePaths: Set<String> = []
    ) -> [InstanceKey] {
        guard !target.bundleID.isEmpty else { return [] }
        let targetPath = target.url.standardizedFileURL.path
        var removedSet = Set(alsoRemovingBundlePaths.map { URL(fileURLWithPath: $0).standardizedFileURL.path })
        removedSet.insert(targetPath)
        return (bundleIDToInstances[target.bundleID.lowercased()] ?? [])
            .filter { !removedSet.contains($0.bundlePath) }
    }

    /// Single source of truth for other live owners of `file` when `target` is removed.
    /// Used identically by `simulateRemoval`, `DeletionPlan`, `AppScanner`, and `EvidenceRow`.
    public func otherOwnerNames(
        for file: RelatedFileItem,
        of target: InstalledAppItem,
        alsoRemovingBundlePaths: Set<String> = []
    ) -> [String] {
        guard file.kind != .appBundle else { return [] }
        let targetPath = target.url.standardizedFileURL.path
        var removedSet = Set(alsoRemovingBundlePaths.map { URL(fileURLWithPath: $0).standardizedFileURL.path })
        removedSet.insert(targetPath)

        var ownerNames = Set(file.sharedOtherOwners)
        let fPath = file.url.standardizedFileURL.path
        for owner in (pathToOwners[fPath] ?? []) where !removedSet.contains(owner.bundlePath) {
            ownerNames.insert(owner.appName)
        }
        if file.kind == .groupContainer {
            let gKey = file.url.lastPathComponent.lowercased()
            for owner in (groupToOwners[gKey] ?? []) where !removedSet.contains(owner.bundlePath) {
                ownerNames.insert(owner.appName)
            }
        }
        for sibling in survivingSiblings(for: target, alsoRemovingBundlePaths: alsoRemovingBundlePaths) {
            ownerNames.insert("\(sibling.appName) (другая копия)")
        }
        return ownerNames.sorted()
    }

    public func hasOtherLiveOwners(
        for file: RelatedFileItem,
        of target: InstalledAppItem,
        alsoRemovingBundlePaths: Set<String> = []
    ) -> Bool {
        !otherOwnerNames(for: file, of: target, alsoRemovingBundlePaths: alsoRemovingBundlePaths).isEmpty
    }

    /// Annotates every app's `relatedFiles` with `sharedOtherOwners` and forces `isSelected = false`
    /// on any container/group/file needed by another live installed application.
    public static func annotateSharedOwners(
        on apps: [InstalledAppItem],
        appGroupsProvider: (String) -> Set<String> = { CodeSignatureInspector.appGroups(ofAppAt: $0) }
    ) -> [InstalledAppItem] {
        let index = AppDependencyIndex(apps: apps, appGroupsProvider: appGroupsProvider)
        return apps.map { app in
            var changed = false
            let updatedFiles = app.relatedFiles.map { file -> RelatedFileItem in
                let owners = index.otherOwnerNames(for: file, of: app)
                guard !owners.isEmpty else { return file }
                changed = true
                return RelatedFileItem(
                    url: file.url,
                    kind: file.kind,
                    sizeBytes: file.sizeBytes,
                    isSelected: false,
                    isProtected: file.isProtected,
                    provenance: file.provenance,
                    riskCategory: file.riskCategory,
                    sharedOtherOwners: owners
                )
            }
            return changed ? app.replacingFiles(updatedFiles) : app
        }
    }

    /// Simulates removing `target` (and optionally any additional `alsoRemovingPaths` instances)
    /// without touching the filesystem. Guaranteed to agree with `DeletionPlan.forAppSelectedFiles(..., dependencyIndex: self)`.
    public func simulateRemoval(
        of target: InstalledAppItem,
        alsoRemovingBundlePaths: Set<String> = [],
        hasFullDiskAccess: Bool = true
    ) -> AppRemovalSimulation {
        let targetPath = target.url.standardizedFileURL.path
        let surviving = survivingSiblings(for: target, alsoRemovingBundlePaths: alsoRemovingBundlePaths)

        var leaving: [AppXRayEntry] = []
        var launchdTrack: [AppXRayEntry] = []
        var sharedTrack: [AppXRaySharedEntry] = []
        var seenShared = Set<String>()

        // Compute the actual executable deletion plan using THIS exact ownership snapshot!
        let actualPlan = DeletionPlan.forAppSelectedFiles(
            target,
            mode: .trash,
            dependencyIndex: self,
            alsoRemovingBundlePaths: alsoRemovingBundlePaths
        )
        let plannedPaths = Set(actualPlan.items.map { $0.url.standardizedFileURL.path })

        for file in target.relatedFiles {
            let fPath = file.url.standardizedFileURL.path

            // 1. Launchd / persistence / plugins track
            if file.kind == .launchAgent || file.kind == .launchDaemon || file.kind == .privilegedHelper || file.kind == .plugin || file.kind == .widget {
                let willBeRemoved = plannedPaths.contains(fPath)
                let statusNote = willBeRemoved
                    ? "Объявлено в системе (войдёт в план удаления)"
                    : "Объявлено в системе — останется после удаления, если не отметить"
                launchdTrack.append(AppXRayEntry(
                    url: file.url,
                    title: file.url.lastPathComponent,
                    kindLabel: file.kind.rawValue,
                    sizeBytes: file.sizeBytes,
                    note: statusNote
                ))
            }

            // 2. Shared containers / App Groups / sibling bundleID copies
            let otherOwners = otherOwnerNames(for: file, of: target, alsoRemovingBundlePaths: alsoRemovingBundlePaths)
            if !otherOwners.isEmpty && seenShared.insert(fPath).inserted {
                let reason = !surviving.isEmpty
                    ? "Есть другая установленная копия с тем же bundle ID"
                    : "Общий App Group / контейнер используется другими программами"
                sharedTrack.append(AppXRaySharedEntry(
                    url: file.url,
                    title: file.url.lastPathComponent,
                    sizeBytes: file.sizeBytes,
                    otherOwners: otherOwners,
                    reason: reason
                ))
                continue
            }

            // 3. Exclusive items leaving with the app (matches `actualPlan.items` 1:1!)
            if plannedPaths.contains(fPath) {
                leaving.append(AppXRayEntry(
                    url: file.url,
                    title: file.url.lastPathComponent,
                    kindLabel: file.kind.rawValue,
                    sizeBytes: file.sizeBytes,
                    note: file.provenance.detail
                ))
            }
        }

        let partialNote = hasFullDiskAccess
            ? nil
            : "Владельцы контейнеров проверены частично: без «Доступа к диску» (FDA) часть ~/Library/Group Containers скрыта."

        return AppRemovalSimulation(
            targetAppName: target.name,
            targetBundlePath: targetPath,
            leavingWithApp: leaving,
            mayStayInLaunchd: launchdTrack,
            neededByOtherApps: sharedTrack,
            siblingAppCopies: surviving.map(\.bundlePath).sorted(),
            partialInspectionNote: partialNote
        )
    }

    /// Quick helper for `AppDetailSheet` rows: returns how many *other* installed apps share a container/group path.
    public func otherOwnerCount(for file: RelatedFileItem, excludingBundlePath: String) -> Int {
        guard file.kind != .appBundle else { return 0 }
        let excluded = URL(fileURLWithPath: excludingBundlePath).standardizedFileURL.path
        let fPath = file.url.standardizedFileURL.path
        var owners = Set(file.sharedOtherOwners)
        for o in (pathToOwners[fPath] ?? []) where o.bundlePath != excluded {
            owners.insert(o.appName)
        }
        if file.kind == .groupContainer {
            let gKey = file.url.lastPathComponent.lowercased()
            for o in (groupToOwners[gKey] ?? []) where o.bundlePath != excluded {
                owners.insert(o.appName)
            }
        }
        return owners.count
    }
}
