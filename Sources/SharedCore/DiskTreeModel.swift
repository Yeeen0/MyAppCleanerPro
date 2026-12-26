import Foundation
import Darwin

/// Unified, versioned node model shared by Treemap, Sunburst, and Inspector views in Disk Explorer.
public struct DiskTreeNode: Identifiable, Equatable, Sendable {
    public var id: String { url.standardizedFileURL.path }
    public let url: URL
    public let name: String
    public let allocatedBytes: Int64
    public let logicalBytes: Int64
    public let estimatedReclaimableBytes: Int64
    public let isDirectory: Bool
    public let isHidden: Bool
    public let isHardProtected: Bool
    /// True when the folder could not be opened due to permissions (distinct from a genuinely empty 0 B folder).
    public let isUnreadable: Bool
    /// True when `SF_DATALESS` is set (iCloud-only stub, never downloaded).
    public let isDataless: Bool
    public let ageDays: Int?
    public let percentOfParent: Double
    /// Optional second-level children for Sunburst outer ring.
    public let children: [DiskTreeNode]

    public var isNoticeablySparse: Bool {
        DirectoryMeasure(
            allocatedBytes: allocatedBytes,
            logicalBytes: logicalBytes,
            fileCount: 1,
            estimatedReclaimableBytes: estimatedReclaimableBytes
        ).isNoticeablySparse
    }

    public init(
        url: URL,
        name: String,
        allocatedBytes: Int64,
        logicalBytes: Int64,
        estimatedReclaimableBytes: Int64? = nil,
        isDirectory: Bool,
        isHidden: Bool,
        isHardProtected: Bool,
        isUnreadable: Bool = false,
        isDataless: Bool = false,
        ageDays: Int? = nil,
        percentOfParent: Double = 0,
        children: [DiskTreeNode] = []
    ) {
        self.url = url
        self.name = name
        self.allocatedBytes = allocatedBytes
        self.logicalBytes = logicalBytes
        self.estimatedReclaimableBytes = estimatedReclaimableBytes ?? allocatedBytes
        self.isDirectory = isDirectory
        self.isHidden = isHidden
        self.isHardProtected = isHardProtected
        self.isUnreadable = isUnreadable
        self.isDataless = isDataless
        self.ageDays = ageDays
        self.percentOfParent = percentOfParent
        self.children = children
    }

    public func toFolderChildItem() -> FolderChildItem {
        FolderChildItem(
            url: url,
            name: name,
            sizeBytes: allocatedBytes,
            isDirectory: isDirectory,
            isHidden: isHidden,
            ageDays: ageDays,
            isHardProtected: isHardProtected,
            percentOfParent: percentOfParent,
            logicalBytes: isNoticeablySparse ? logicalBytes : nil
        )
    }
}

/// Accuracy provenance of a directory or file measurement (`P1.2`).
public enum MeasureQuality: String, Codable, Equatable, Sendable {
    case privateComplete
    case partial
    case allocatedFallback
    case unknown

    public var label: String {
        switch self {
        case .privateComplete: return "Точно (APFS private)"
        case .partial: return "Часть файлов без оценки"
        case .allocatedFallback: return "По занятым блокам"
        case .unknown: return "Не уточнено"
        }
    }
}

/// Complete scan output for a single directory, preserving full totals even when visible nodes are truncated to `maxChildren`.
public struct DiskTreeScanResult: Sendable {
    public let nodes: [DiskTreeNode]
    public let totalFolderBytes: Int64
    public let tailCount: Int
    public let tailBytes: Int64
    public let unreadableCount: Int
    public let isRootUnreadable: Bool

    public init(
        nodes: [DiskTreeNode],
        totalFolderBytes: Int64,
        tailCount: Int,
        tailBytes: Int64,
        unreadableCount: Int,
        isRootUnreadable: Bool
    ) {
        self.nodes = nodes
        self.totalFolderBytes = totalFolderBytes
        self.tailCount = tailCount
        self.tailBytes = tailBytes
        self.unreadableCount = unreadableCount
        self.isRootUnreadable = isRootUnreadable
    }

    public static let empty = DiskTreeScanResult(
        nodes: [], totalFolderBytes: 0, tailCount: 0, tailBytes: 0, unreadableCount: 0, isRootUnreadable: false
    )
}

/// Signature v4.0 "Срез" comparison data for one directory node between a baseline date and now.
public struct DiskSliceComparison: Equatable, Sendable {
    public let path: String
    public let beforeBytes: Int64
    public let afterBytes: Int64
    public let baselineLabel: String

    public init(path: String, beforeBytes: Int64, afterBytes: Int64, baselineLabel: String) {
        self.path = path
        self.beforeBytes = beforeBytes
        self.afterBytes = afterBytes
        self.baselineLabel = baselineLabel
    }

    public var deltaBytes: Int64 { afterBytes - beforeBytes }
    public var isGrowth: Bool { afterBytes > beforeBytes && beforeBytes > 0 }
    /// Exact un-clamped ratio `before / after` in `(0, 1)` where the cut line sits when the folder grew.
    /// Visual minimum stroke clamping happens ONLY inside the UI renderer, never inside the data model (`#24`).
    public var cutRatio: Double? {
        guard isGrowth, afterBytes > 0 else { return nil }
        return Double(beforeBytes) / Double(afterBytes)
    }
}

/// Scans a directory into `DiskTreeNode`s using an isolated bounded `DirectorySizeCache`,
/// respecting symlink safety, volume boundaries (`FTS_XDEV`), `SF_DATALESS`, and unreadable directories.
public enum DiskTreeScanner {
    private static let rootVirtualEntries: Set<String> = [
        ".vol", ".file", ".nofollow", ".resolve", "dev", "net", "home"
    ]

    public static func scan(
        at dirURL: URL,
        includeHidden: Bool = true,
        maxChildren: Int = 120,
        populateSubchildren: Bool = true,
        cache: DirectorySizeCache? = nil,
        isCancelled: (@Sendable () -> Bool)? = nil
    ) -> (nodes: [DiskTreeNode], isRootUnreadable: Bool) {
        let detailed = scanDetailed(
            at: dirURL,
            includeHidden: includeHidden,
            maxChildren: maxChildren,
            populateSubchildren: populateSubchildren,
            cache: cache,
            isCancelled: isCancelled
        )
        return (detailed.nodes, detailed.isRootUnreadable)
    }

    /// Scans all immediate children and returns BOTH top `maxChildren` nodes AND exact overflow totals (`tailCount`, `tailBytes`)
    /// so headers and "Прочее" never silently omit entries past item #120.
    public static func scanDetailed(
        at dirURL: URL,
        includeHidden: Bool = true,
        maxChildren: Int = 120,
        populateSubchildren: Bool = true,
        cache: DirectorySizeCache? = nil,
        isCancelled: (@Sendable () -> Bool)? = nil
    ) -> DiskTreeScanResult {
        let fm = FileManager.default
        let stdDir = dirURL.standardizedFileURL
        var opts: FileManager.DirectoryEnumerationOptions = []
        if !includeHidden { opts.insert(.skipsHiddenFiles) }

        guard let rawChildren = try? fm.contentsOfDirectory(
            at: stdDir,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isHiddenKey],
            options: opts
        ) else {
            let unreadable = access(stdDir.path, R_OK) != 0
            return DiskTreeScanResult(
                nodes: [], totalFolderBytes: 0, tailCount: 0, tailBytes: 0, unreadableCount: 0, isRootUnreadable: unreadable
            )
        }

        let isRootDir = stdDir.path == "/"
        struct MeasuredChild: Sendable {
            let node: DiskTreeNode
            let hardLinks: [HardLinkContribution]
        }
        let entries = rawChildren.concurrentMap { child -> MeasuredChild? in
            if isCancelled?() == true { return nil }
            let name = child.lastPathComponent
            guard name != ".DS_Store", name != ".localized",
                  !(isRootDir && rootVirtualEntries.contains(name)),
                  !MetadataHelper.isSymbolicLink(at: child) else { return nil }

            let stdPath = child.standardizedFileURL.path
            var st = stat()
            guard lstat(stdPath, &st) == 0 else { return nil }
            let kind = st.st_mode & S_IFMT
            if kind == S_IFLNK { return nil }
            let isDir = (kind == S_IFDIR)
            let isDataless = (st.st_flags & DirectoryMeasurer.datalessFlag) != 0
            let isUnreadable = isDir && (access(stdPath, R_OK | X_OK) != 0)
            let values = try? child.resourceValues(forKeys: [.isHiddenKey])
            let isHidden = name.hasPrefix(".") || values?.isHidden == true

            let measure: DirectoryMeasure
            let links: [HardLinkContribution]
            if isDataless || isUnreadable {
                measure = .zero
                links = []
            } else {
                let detailed = DirectoryMeasurer.measureDetailed(
                    path: stdPath,
                    cache: cache,
                    measurePrivateSize: false,
                    collectHardLinks: true,
                    isCancelled: isCancelled
                )
                measure = detailed.measure
                links = detailed.hardLinks
            }

            let node = DiskTreeNode(
                url: child.standardizedFileURL,
                name: name,
                allocatedBytes: measure.allocatedBytes,
                logicalBytes: measure.logicalBytes,
                estimatedReclaimableBytes: measure.estimatedReclaimableBytes,
                isDirectory: isDir,
                isHidden: isHidden,
                isHardProtected: VerdictEngine.isHardCriticalPath(stdPath),
                isUnreadable: isUnreadable,
                isDataless: isDataless,
                ageDays: nil,
                percentOfParent: 0
            )
            return MeasuredChild(node: node, hardLinks: links)
        }.compactMap { $0 }

        if isCancelled?() == true { return .empty }

        // Sort deterministically first, then deduplicate hard links (`st_nlink > 1`) across sibling entries
        // so `totalFolderBytes` and `tailBytes` count each physical inode's allocated blocks ONCE (`#23`).
        let allSortedRaw = entries.sorted {
            if $0.node.allocatedBytes != $1.node.allocatedBytes { return $0.node.allocatedBytes > $1.node.allocatedBytes }
            if $0.node.isUnreadable != $1.node.isUnreadable { return $0.node.isUnreadable }
            return $0.node.name.localizedCaseInsensitiveCompare($1.node.name) == .orderedAscending
        }

        var claimedHardLinks = Set<FileInodeKey>()
        var uniqueEntries: [(node: DiskTreeNode, uniqueBytes: Int64)] = []
        uniqueEntries.reserveCapacity(allSortedRaw.count)
        for entry in allSortedRaw {
            var dupBytes: Int64 = 0
            for hl in entry.hardLinks {
                if !claimedHardLinks.insert(hl.key).inserted {
                    dupBytes += hl.allocatedBytes
                }
            }
            let uniqueBytes = max(0, entry.node.allocatedBytes - dupBytes)
            uniqueEntries.append((entry.node, uniqueBytes))
        }

        let totalBytes = uniqueEntries.reduce(Int64(0)) { $0 + $1.uniqueBytes }
        let unreadableCount = uniqueEntries.filter { $0.node.isUnreadable }.count
        let denom = max(1.0, Double(totalBytes))
        let visibleSlice = Array(uniqueEntries.prefix(maxChildren))
        let overflowSlice = uniqueEntries.count > maxChildren ? Array(uniqueEntries.dropFirst(maxChildren)) : []
        let tailBytes = overflowSlice.reduce(Int64(0)) { $0 + $1.uniqueBytes }

        // Populate Spotlight age and 2nd-level Sunburst children ONLY for top entries using cached subtotals.
        let enriched = visibleSlice.enumerated().map { idx, pair -> DiskTreeNode in
            let node = pair.node
            let pct = (Double(pair.uniqueBytes) / denom) * 100.0
            let age = MetadataHelper.readMetadata(url: node.url).ageDays
            var subchildren: [DiskTreeNode] = []
            if populateSubchildren && idx < 12 && node.isDirectory && !node.isUnreadable && !node.isDataless && node.allocatedBytes > 0 {
                subchildren = fastCachedSubchildren(of: node, includeHidden: includeHidden, cache: cache)
            }
            return DiskTreeNode(
                url: node.url,
                name: node.name,
                allocatedBytes: node.allocatedBytes,
                logicalBytes: node.logicalBytes,
                estimatedReclaimableBytes: node.estimatedReclaimableBytes,
                isDirectory: node.isDirectory,
                isHidden: node.isHidden,
                isHardProtected: node.isHardProtected,
                isUnreadable: node.isUnreadable,
                isDataless: node.isDataless,
                ageDays: age,
                percentOfParent: pct,
                children: subchildren
            )
        }
        return DiskTreeScanResult(
            nodes: enriched,
            totalFolderBytes: totalBytes,
            tailCount: overflowSlice.count,
            tailBytes: tailBytes,
            unreadableCount: unreadableCount,
            isRootUnreadable: false
        )
    }

    /// Reads 2nd-level children for Sunburst outer ring without triggering deep re-walks:
    /// uses cached subtotals from `cache` (populated during the parent walk) or fast `lstat` for regular files.
    private static func fastCachedSubchildren(
        of parent: DiskTreeNode,
        includeHidden: Bool,
        cache: DirectorySizeCache?
    ) -> [DiskTreeNode] {
        let fm = FileManager.default
        var opts: FileManager.DirectoryEnumerationOptions = []
        if !includeHidden { opts.insert(.skipsHiddenFiles) }
        guard let kids = try? fm.contentsOfDirectory(
            at: parent.url,
            includingPropertiesForKeys: [.isHiddenKey],
            options: opts
        ) else { return [] }

        var raw: [DiskTreeNode] = []
        raw.reserveCapacity(min(kids.count, 32))
        for kid in kids {
            let name = kid.lastPathComponent
            if name == ".DS_Store" || name == ".localized" { continue }
            let stdPath = kid.standardizedFileURL.path
            var st = stat()
            guard lstat(stdPath, &st) == 0 else { continue }
            let kind = st.st_mode & S_IFMT
            if kind == S_IFLNK { continue }
            let isDir = (kind == S_IFDIR)
            let isDataless = (st.st_flags & DirectoryMeasurer.datalessFlag) != 0
            if isDataless { continue }

            let measure: DirectoryMeasure
            if isDir {
                guard let cached = cache?.measure(for: stdPath), cached.allocatedBytes > 0 else { continue }
                measure = cached
            } else {
                let alloc = Int64(st.st_blocks) * 512
                guard alloc > 0 else { continue }
                measure = DirectoryMeasure(allocatedBytes: alloc, logicalBytes: Int64(st.st_size), fileCount: 1)
            }
            raw.append(DiskTreeNode(
                url: kid.standardizedFileURL,
                name: name,
                allocatedBytes: measure.allocatedBytes,
                logicalBytes: measure.logicalBytes,
                estimatedReclaimableBytes: measure.estimatedReclaimableBytes,
                isDirectory: isDir,
                isHidden: name.hasPrefix("."),
                isHardProtected: VerdictEngine.isHardCriticalPath(stdPath),
                percentOfParent: (Double(measure.allocatedBytes) / max(1.0, Double(parent.allocatedBytes))) * 100.0
            ))
        }
        return Array(raw.sorted { $0.allocatedBytes > $1.allocatedBytes }.prefix(10))
    }
}

// MARK: - Treemap Tail Aggregation & Layout Memoization

/// Represents either a real `DiskTreeNode` tile or an aggregated "Прочее (N объектов)" bucket.
public enum TreemapTileKind: Equatable, Sendable {
    case node(DiskTreeNode)
    case other(nodes: [DiskTreeNode], totalBytes: Int64)

    public var id: String {
        switch self {
        case .node(let n): return n.id
        case .other: return "__other_bucket__"
        }
    }

    public var title: String {
        switch self {
        case .node(let n): return n.name
        case .other(let nodes, _): return "Прочее (\(nodes.count))"
        }
    }

    public var bytes: Int64 {
        switch self {
        case .node(let n): return n.allocatedBytes
        case .other(_, let total): return total
        }
    }
}

public struct MemoizedTreemapTile: Equatable, Sendable {
    public let kind: TreemapTileKind
    public let rect: TreemapLayout.Rect
    public let sharePercent: Double

    public init(kind: TreemapTileKind, rect: TreemapLayout.Rect, sharePercent: Double) {
        self.kind = kind
        self.rect = rect
        self.sharePercent = sharePercent
    }
}

public enum TreemapAggregator {
    /// Aggregates small tail items into one expandable "Прочее (N объектов)" tile so the treemap
    /// stays crisp without confetti-pixel dust or empty gaps.
    public static func aggregate(
        _ nodes: [DiskTreeNode],
        maxPrimaryTiles: Int = 24,
        minShareFraction: Double = 0.012
    ) -> [TreemapTileKind] {
        let positive = nodes.filter { $0.allocatedBytes > 0 }.sorted { $0.allocatedBytes > $1.allocatedBytes }
        let total = positive.reduce(Int64(0)) { $0 + $1.allocatedBytes }
        guard total > 0 else { return [] }

        var primary: [DiskTreeNode] = []
        var tail: [DiskTreeNode] = []
        for (idx, node) in positive.enumerated() {
            let frac = Double(node.allocatedBytes) / Double(total)
            if idx < maxPrimaryTiles && (idx < 6 || frac >= minShareFraction) {
                primary.append(node)
            } else {
                tail.append(node)
            }
        }

        // Only merge into "Прочее" when there are at least 2 tail items.
        if tail.count == 1 {
            primary.append(tail[0])
            tail.removeAll()
        }

        var result = primary.map { TreemapTileKind.node($0) }
        if !tail.isEmpty {
            let tailBytes = tail.reduce(Int64(0)) { $0 + $1.allocatedBytes }
            result.append(.other(nodes: tail, totalBytes: tailBytes))
        }
        return result.sorted { $0.bytes > $1.bytes }
    }

    public static func computeTiles(
        nodes: [DiskTreeNode],
        bounds: TreemapLayout.Rect,
        maxPrimaryTiles: Int = 24,
        minShareFraction: Double = 0.012
    ) -> [MemoizedTreemapTile] {
        let aggregated = aggregate(nodes, maxPrimaryTiles: maxPrimaryTiles, minShareFraction: minShareFraction)
        guard !aggregated.isEmpty, bounds.width > 0, bounds.height > 0 else { return [] }
        let total = max(1.0, Double(aggregated.reduce(Int64(0)) { $0 + $1.bytes }))
        let rects = TreemapLayout.squarify(aggregated.map { Double($0.bytes) }, in: bounds)
        return zip(aggregated, rects).compactMap { kind, rect in
            guard rect.width >= 4, rect.height >= 4 else { return nil }
            let pct = (Double(kind.bytes) / total) * 100.0
            return MemoizedTreemapTile(kind: kind, rect: rect, sharePercent: pct)
        }
    }
}

/// Memoizes squarified treemap geometry by `(treeVersion, filterKey, width, height)`
/// so 120Hz `onContinuousHover` never re-runs `squarify`. Thread-safe via `NSLock`.
public final class TreemapLayoutMemo: @unchecked Sendable {
    public struct Key: Hashable, Sendable {
        public let version: Int
        public let filterKey: String
        public let widthPx: Int
        public let heightPx: Int

        public init(version: Int, filterKey: String, width: Double, height: Double) {
            self.version = version
            self.filterKey = filterKey
            self.widthPx = Int(width.rounded())
            self.heightPx = Int(height.rounded())
        }
    }

    private let lock = NSLock()
    private var lastKey: Key?
    private var lastTiles: [MemoizedTreemapTile] = []
    private var _computeCount: Int = 0

    public var computeCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _computeCount
    }

    public init() {}

    public func tiles(
        version: Int,
        filterKey: String,
        width: Double,
        height: Double,
        nodes: [DiskTreeNode]
    ) -> [MemoizedTreemapTile] {
        let key = Key(version: version, filterKey: filterKey, width: width, height: height)
        lock.lock()
        if key == lastKey {
            let cached = lastTiles
            lock.unlock()
            return cached
        }
        lock.unlock()

        let computed = TreemapAggregator.computeTiles(
            nodes: nodes,
            bounds: TreemapLayout.Rect(x: 0, y: 0, width: width, height: height)
        )
        lock.lock()
        _computeCount += 1
        lastKey = key
        lastTiles = computed
        lock.unlock()
        return computed
    }
}

/// Thread-safe memoization for Sunburst segments by `(version, filterKey)` so hover never rebuilds rings.
public final class SunburstLayoutMemo: @unchecked Sendable {
    public struct Key: Hashable, Sendable {
        public let version: Int
        public let filterKey: String
    }

    private let lock = NSLock()
    private var lastKey: Key?
    private var lastSegments: [SunburstSegment] = []
    private var _computeCount: Int = 0

    public var computeCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _computeCount
    }

    public init() {}

    public func segments(version: Int, filterKey: String, nodes: [DiskTreeNode]) -> [SunburstSegment] {
        let key = Key(version: version, filterKey: filterKey)
        lock.lock()
        if key == lastKey {
            let cached = lastSegments
            lock.unlock()
            return cached
        }
        lock.unlock()

        let computed = SunburstLayout.buildSegments(nodes: nodes)
        lock.lock()
        _computeCount += 1
        lastKey = key
        lastSegments = computed
        lock.unlock()
        return computed
    }
}

// MARK: - Sunburst Geometry (DaisyDisk-style 2-ring radial layout)

public struct SunburstSegment: Identifiable, Equatable, Sendable {
    public let id: String
    public let kind: TreemapTileKind
    /// 0 = inner ring (direct children), 1 = outer ring (sub-children of an inner folder).
    public let ring: Int
    /// Start angle in radians (`0` = 12 o'clock / top, increasing clockwise).
    public let startAngle: Double
    public let endAngle: Double
    public let sharePercent: Double

    public var sweep: Double { endAngle - startAngle }

    public init(id: String, kind: TreemapTileKind, ring: Int, startAngle: Double, endAngle: Double, sharePercent: Double) {
        self.id = id
        self.kind = kind
        self.ring = ring
        self.startAngle = startAngle
        self.endAngle = endAngle
        self.sharePercent = sharePercent
    }
}

public enum SunburstLayout {
    public static func buildSegments(
        nodes: [DiskTreeNode],
        maxPrimary: Int = 18,
        minShareFraction: Double = 0.015
    ) -> [SunburstSegment] {
        let primary = TreemapAggregator.aggregate(
            nodes,
            maxPrimaryTiles: maxPrimary,
            minShareFraction: minShareFraction
        )
        let total = Double(primary.reduce(Int64(0)) { $0 + $1.bytes })
        guard total > 0 else { return [] }

        let twoPi = Double.pi * 2.0
        var segments: [SunburstSegment] = []
        var angle = 0.0

        for item in primary {
            let frac = Double(item.bytes) / total
            let sweep = frac * twoPi
            let endAngle = min(twoPi, angle + sweep)
            segments.append(SunburstSegment(
                id: "r0:\(item.id)",
                kind: item,
                ring: 0,
                startAngle: angle,
                endAngle: endAngle,
                sharePercent: frac * 100.0
            ))

            // Outer ring for folders whose inner slice is wide enough to display sub-segments cleanly.
            if case .node(let folder) = item, !folder.children.isEmpty, sweep >= 0.14 {
                let parentBytes = max(1.0, Double(folder.allocatedBytes))
                var subAngle = angle
                for child in folder.children where child.allocatedBytes > 0 {
                    let childFrac = min(1.0, Double(child.allocatedBytes) / parentBytes)
                    let childSweep = childFrac * sweep
                    guard childSweep >= 0.04 else { continue }
                    let childEnd = min(endAngle, subAngle + childSweep)
                    if childEnd <= subAngle { break }
                    segments.append(SunburstSegment(
                        id: "r1:\(child.id)",
                        kind: .node(child),
                        ring: 1,
                        startAngle: subAngle,
                        endAngle: childEnd,
                        sharePercent: (Double(child.allocatedBytes) / total) * 100.0
                    ))
                    subAngle = childEnd
                }
            }
            angle = endAngle
        }
        return segments
    }

    /// Resolves which Sunburst segment contains `(dx, dy)` relative to chart center.
    /// `0` rad is 12 o'clock (negative Y axis), increasing clockwise.
    public static func hitTest(
        dx: Double,
        dy: Double,
        centerRadius: Double,
        ringWidth: Double,
        segments: [SunburstSegment]
    ) -> SunburstSegment? {
        let dist = hypot(dx, dy)
        guard dist >= centerRadius else { return nil }
        let ring = Int((dist - centerRadius) / max(1.0, ringWidth))
        guard ring == 0 || ring == 1 else { return nil }

        // Angle clockwise from 12 o'clock (`(0, -1)`).
        var angle = atan2(dx, -dy)
        if angle < 0 { angle += Double.pi * 2.0 }

        return segments.first { seg in
            seg.ring == ring && angle >= seg.startAngle && angle < seg.endAngle
        }
    }
}
