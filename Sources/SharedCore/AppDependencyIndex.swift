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

/// Reverse dependency index across all scanned application instances (`P1.3`).
/// Maps every app instance uniquely by its standardized bundle path (not just `bundleID`),
/// signed App Groups, and shared file/container paths.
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
            if !app.bundleID.isEmpty {
                byBundleID[app.bundleID.lowercased(), default: []].append(inst)
            }

            let signedGroups = appGroupsProvider(stdAppPath)
            for g in signedGroups {
                groups[g.lowercased(), default: []].append(inst)
            }

            for file in app.relatedFiles where file.kind != .appBundle {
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

    /// Simulates removing `target` (and optionally any additional `alsoRemovingPaths` instances)
    /// without touching the filesystem.
    public func simulateRemoval(
        of target: InstalledAppItem,
        alsoRemovingBundlePaths: Set<String> = [],
        hasFullDiskAccess: Bool = true
    ) -> AppRemovalSimulation {
        let targetPath = target.url.standardizedFileURL.path
        var removedSet = Set(alsoRemovingBundlePaths.map { URL(fileURLWithPath: $0).standardizedFileURL.path })
        removedSet.insert(targetPath)

        // Check for other surviving copies of the exact same bundleID (e.g. second copy in /Applications vs ~/Applications)
        let survivingSiblings: [InstanceKey] = {
            guard !target.bundleID.isEmpty else { return [] }
            return (bundleIDToInstances[target.bundleID.lowercased()] ?? [])
                .filter { !removedSet.contains($0.bundlePath) }
        }()

        var leaving: [AppXRayEntry] = []
        var launchdTrack: [AppXRayEntry] = []
        var sharedTrack: [AppXRaySharedEntry] = []
        var seenShared = Set<String>()

        for file in target.relatedFiles {
            let fPath = file.url.standardizedFileURL.path

            // 1. Launchd / persistence / plugins track
            if file.kind == .launchAgent || file.kind == .launchDaemon || file.kind == .privilegedHelper || file.kind == .plugin || file.kind == .widget {
                let statusNote = file.isSelected
                    ? "Объявлено в системе (отмечено к удалению)"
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
            if file.kind != .appBundle {
                var otherOwnerNames = Set<String>()
                for owner in (pathToOwners[fPath] ?? []) where !removedSet.contains(owner.bundlePath) {
                    otherOwnerNames.insert(owner.appName)
                }
                if file.kind == .groupContainer {
                    let gKey = file.url.lastPathComponent.lowercased()
                    for owner in (groupToOwners[gKey] ?? []) where !removedSet.contains(owner.bundlePath) {
                        otherOwnerNames.insert(owner.appName)
                    }
                }
                for sibling in survivingSiblings {
                    otherOwnerNames.insert("\(sibling.appName) (другая копия)")
                }

                if !otherOwnerNames.isEmpty && seenShared.insert(fPath).inserted {
                    let sortedOwners = otherOwnerNames.sorted()
                    let reason = !survivingSiblings.isEmpty
                        ? "Есть другая установленная копия с тем же bundle ID"
                        : "Общий App Group / контейнер используется другими программами"
                    sharedTrack.append(AppXRaySharedEntry(
                        url: file.url,
                        title: file.url.lastPathComponent,
                        sizeBytes: file.sizeBytes,
                        otherOwners: sortedOwners,
                        reason: reason
                    ))
                    continue
                }
            }

            // 3. Exclusive items leaving with the app (only if selected and not protected)
            if file.isSelected && !file.isProtected && !VerdictEngine.isHardCriticalPath(fPath) {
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
            siblingAppCopies: survivingSiblings.map(\.bundlePath).sorted(),
            partialInspectionNote: partialNote
        )
    }

    /// Quick helper for `AppDetailSheet` rows: returns how many *other* installed apps share a container/group path.
    public func otherOwnerCount(for file: RelatedFileItem, excludingBundlePath: String) -> Int {
        guard file.kind != .appBundle else { return 0 }
        let excluded = URL(fileURLWithPath: excludingBundlePath).standardizedFileURL.path
        let fPath = file.url.standardizedFileURL.path
        var owners = Set<String>()
        for o in (pathToOwners[fPath] ?? []) where o.bundlePath != excluded {
            owners.insert(o.bundlePath)
        }
        if file.kind == .groupContainer {
            let gKey = file.url.lastPathComponent.lowercased()
            for o in (groupToOwners[gKey] ?? []) where o.bundlePath != excluded {
                owners.insert(o.bundlePath)
            }
        }
        return owners.count
    }
}
