import Foundation

/// Totals shown in the sidebar and on the dashboard, computed once per change of the scan results.
/// Reclaimable bytes are strictly path-deduplicated (both exact matches and parent/child overlaps)
/// across `apps`, `clutter`, and `localGames` so numbers are never double- or triple-counted.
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
    /// Path-deduplicated bytes that can be freed per category (protected items and original duplicate copies excluded).
    public private(set) var reclaimable: [SafetyCategory: Int64] = [:]
    public private(set) var sectionCounts: [ClutterSection: Int] = [:]
    public private(set) var sectionBytes: [ClutterSection: Int64] = [:]
    public private(set) var internalBytes: [AppInternalSafety: Bucket] = [:]

    public var totalReclaimableBytes: Int64 {
        (reclaimable[.mustDelete] ?? 0) + (reclaimable[.recommended] ?? 0)
    }

    public init() {}

    public init(
        apps: [InstalledAppItem],
        clutter: [ClutterItem],
        audits: [AppInternalAuditGroup],
        localGames: [LocalGameItem] = []
    ) {
        var reclaimableContributions: [PathContribution] = []
        var protectedContributions: [PathContribution] = []

        for app in apps {
            categories[app.category, default: Bucket()].count += 1
            if app.isProtected {
                protectedContributions.append(
                    PathContribution(path: app.url.standardizedFileURL.path, sizeBytes: app.totalBytes, category: app.category)
                )
            } else if !app.relatedFiles.isEmpty {
                for file in app.relatedFiles where !file.isProtected && file.sizeBytes > 0 {
                    // #18: For safe/recommended reclaimable totals, count ONLY actually eligible proven, selected,
                    // non-shared, non-project files so Dashboard never overstates safe cleanup!
                    let isEligibleForSafeTier = file.isSelected
                        && file.provenance.isProven
                        && file.sharedOtherOwners.isEmpty
                        && !file.riskCategory.isUserProjectOrLibrary
                    let effectiveCategory: SafetyCategory = {
                        if (app.category == .mustDelete || app.category == .recommended) && !isEligibleForSafeTier {
                            return .review
                        }
                        return app.category
                    }()
                    reclaimableContributions.append(
                        PathContribution(path: file.url.standardizedFileURL.path, sizeBytes: file.sizeBytes, category: effectiveCategory)
                    )
                }
            } else if app.totalBytes > 0 {
                reclaimableContributions.append(
                    PathContribution(path: app.url.standardizedFileURL.path, sizeBytes: app.totalBytes, category: app.category)
                )
            }
        }

        for item in clutter {
            categories[item.category, default: Bucket()].count += 1
            sectionCounts[item.section, default: 0] += 1
            let stdPath = item.url.standardizedFileURL.path
            if item.isProtected {
                protectedContributions.append(
                    PathContribution(path: stdPath, sizeBytes: item.sizeBytes, category: item.category)
                )
                continue
            }
            if !item.isOriginalCopy {
                sectionBytes[item.section, default: 0] += item.sizeBytes
                reclaimableContributions.append(
                    PathContribution(path: stdPath, sizeBytes: item.sizeBytes, category: item.category)
                )
            }
        }

        for game in localGames where game.sizeBytes > 0 {
            let stdPath = game.url.standardizedFileURL.path
            if !VerdictEngine.isHardCriticalPath(stdPath) {
                reclaimableContributions.append(
                    PathContribution(path: stdPath, sizeBytes: game.sizeBytes, category: .review)
                )
            }
        }

        let deduplicatedReclaimable = Self.deduplicateByPath(reclaimableContributions)
        self.reclaimable = deduplicatedReclaimable

        // Populate category byte totals using the same deduplicated numbers so sidebar/dashboard never disagree.
        for (cat, bytes) in deduplicatedReclaimable {
            categories[cat, default: Bucket()].bytes += bytes
        }
        let deduplicatedProtected = Self.deduplicateByPath(protectedContributions)
        for (cat, bytes) in deduplicatedProtected {
            categories[cat, default: Bucket()].bytes += bytes
        }

        for item in audits.flatMap(\.items) {
            internalBytes[item.safety, default: Bucket()].add(item.sizeBytes)
        }
    }

    private struct PathContribution {
        let path: String
        let sizeBytes: Int64
        let category: SafetyCategory
    }

    /// Deduplicates exact path collisions and parent/child path overlaps.
    /// - Exact collisions take the highest-urgency category (lowest `sortRank`) and `max(sizeBytes)`.
    /// - If a surviving ancestor is equally or more urgent than a descendant, the descendant is subsumed.
    /// - If a descendant is more urgent than its nearest surviving ancestor (e.g., `.recommended` Render Files
    ///   inside a `.review` `.fcpbundle`), the descendant keeps its size in its more urgent category and the
    ///   ancestor's remaining net size is reduced by the descendant's gross size (clamped at 0).
    private static func deduplicateByPath(_ inputs: [PathContribution]) -> [SafetyCategory: Int64] {
        var unique: [String: (sizeBytes: Int64, category: SafetyCategory)] = [:]
        for item in inputs where item.sizeBytes > 0 && !item.path.isEmpty {
            if let existing = unique[item.path] {
                let bestCategory = item.category.sortRank < existing.category.sortRank ? item.category : existing.category
                unique[item.path] = (max(existing.sizeBytes, item.sizeBytes), bestCategory)
            } else {
                unique[item.path] = (item.sizeBytes, item.category)
            }
        }

        // Parents strictly precede descendants when sorted by path length ascending.
        let sorted = unique.sorted {
            if $0.key.count != $1.key.count { return $0.key.count < $1.key.count }
            return $0.key < $1.key
        }

        struct SurvivingNode {
            let path: String
            let grossBytes: Int64
            var netBytes: Int64
            let category: SafetyCategory
        }

        var nodes: [SurvivingNode] = []
        var indexByPath: [String: Int] = [:]
        nodes.reserveCapacity(sorted.count)

        for (path, info) in sorted {
            // Walk up path components to find the nearest surviving ancestor.
            var ancestorIdx: Int?
            var cursor = path
            while let slash = cursor.lastIndex(of: "/"), slash > cursor.startIndex {
                cursor = String(cursor[..<slash])
                if let idx = indexByPath[cursor] {
                    ancestorIdx = idx
                    break
                }
            }

            if let ancIdx = ancestorIdx {
                let ancestor = nodes[ancIdx]
                if ancestor.category.sortRank <= info.category.sortRank {
                    // Ancestor already covers this path at equal or higher urgency.
                    continue
                }
                // Child has higher urgency: carve its gross size out of the ancestor's net bytes.
                nodes[ancIdx].netBytes = max(0, nodes[ancIdx].netBytes - info.sizeBytes)
            }

            let newIndex = nodes.count
            nodes.append(SurvivingNode(
                path: path,
                grossBytes: info.sizeBytes,
                netBytes: info.sizeBytes,
                category: info.category
            ))
            indexByPath[path] = newIndex
        }

        var totals: [SafetyCategory: Int64] = [:]
        for node in nodes where node.netBytes > 0 {
            totals[node.category, default: 0] += node.netBytes
        }
        return totals
    }
}
