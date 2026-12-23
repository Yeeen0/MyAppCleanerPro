import Foundation

/// Totals shown in the sidebar and on the dashboard, computed once per change of the scan results.
/// They used to be recalculated from scratch for every row on every redraw.
public struct ScanSummary: Equatable, Sendable {
    public struct Bucket: Equatable, Sendable {
        public var count = 0
        public var bytes: Int64 = 0

        mutating func add(_ size: Int64) {
            count += 1
            bytes += size
        }
    }

    public private(set) var categories: [SafetyCategory: Bucket] = [:]
    /// What can be freed: protected items are not included.
    public private(set) var reclaimable: [SafetyCategory: Int64] = [:]
    public private(set) var sectionCounts: [ClutterSection: Int] = [:]
    public private(set) var sectionBytes: [ClutterSection: Int64] = [:]
    public private(set) var internalBytes: [AppInternalSafety: Bucket] = [:]

    public init() {}

    public init(apps: [InstalledAppItem], clutter: [ClutterItem], audits: [AppInternalAuditGroup]) {
        for app in apps {
            categories[app.category, default: Bucket()].add(app.totalBytes)
            if !app.isProtected { reclaimable[app.category, default: 0] += app.totalBytes }
        }
        for item in clutter {
            categories[item.category, default: Bucket()].add(item.sizeBytes)
            sectionCounts[item.section, default: 0] += 1
            guard !item.isProtected else { continue }
            reclaimable[item.category, default: 0] += item.sizeBytes
            if !item.isOriginalCopy { sectionBytes[item.section, default: 0] += item.sizeBytes }
        }
        for item in audits.flatMap(\.items) {
            internalBytes[item.safety, default: Bucket()].add(item.sizeBytes)
        }
    }
}
