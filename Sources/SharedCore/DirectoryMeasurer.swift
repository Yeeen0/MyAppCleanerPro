import Foundation
import Darwin

/// Read-only APFS extent inspection using `getattrlist(2)` + `ATTR_CMNEXT_PRIVATESIZE`
/// with explicit `ATTR_CMN_RETURNED_ATTRS` verification.
/// Never uses `F_LOG2PHYS` to estimate reclaimable disk space.
public enum APFSInspector {
    #if os(macOS)
    private struct PrivateSizeAttrBuf {
        var length: UInt32 = 0
        var returned: attribute_set_t = attribute_set_t()
        var privateSize: off_t = 0
    }
    #endif

    /// Returns bytes exclusively owned by the regular file at `path` (immediately reclaimable if unlinked),
    /// or `nil` when the filesystem does not support `ATTR_CMNEXT_PRIVATESIZE` or the call fails.
    public static func privateSize(of path: String) -> Int64? {
        #if os(macOS)
        var attrList = attrlist()
        attrList.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attrList.commonattr = UInt32(ATTR_CMN_RETURNED_ATTRS)
        attrList.forkattr = UInt32(ATTR_CMNEXT_PRIVATESIZE)

        var buf = PrivateSizeAttrBuf()
        let rc = getattrlist(
            path,
            &attrList,
            &buf,
            MemoryLayout<PrivateSizeAttrBuf>.size,
            UInt32(FSOPT_NOFOLLOW | FSOPT_ATTR_CMN_EXTENDED)
        )
        guard rc == 0 else { return nil }
        guard (buf.returned.forkattr & UInt32(ATTR_CMNEXT_PRIVATESIZE)) != 0 else { return nil }
        return max(0, Int64(buf.privateSize))
        #else
        return nil
        #endif
    }

    /// Honest estimate of immediately reclaimable bytes for a file.
    /// Falls back to `allocatedBytes` (never `0`) when `ATTR_CMNEXT_PRIVATESIZE` is unavailable.
    public static func estimatedReclaimableBytes(of path: String, allocatedBytes: Int64) -> Int64 {
        guard allocatedBytes > 0 else { return 0 }
        guard let priv = privateSize(of: path) else { return allocatedBytes }
        return min(allocatedBytes, max(0, priv))
    }

    /// True when the file shares physical blocks with an APFS clone or local snapshot
    /// (`privateSize < allocatedBytes`). Returns `false` if unsupported or unreadable.
    public static func hasSharedBlocks(at path: String, allocatedBytes: Int64) -> Bool {
        guard allocatedBytes > 0, let priv = privateSize(of: path) else { return false }
        return priv < allocatedBytes
    }
}

/// Measurement precision separating fast `st_blocks` traversal from exact per-file APFS `ATTR_CMNEXT_PRIVATESIZE` inspection.
/// Cache lookups for `.privateSize` NEVER reuse a `.fastAllocated` approximation (prevents clone overestimation).
public enum DirectoryMeasurePrecision: UInt8, Hashable, Codable, Sendable {
    case fastAllocated = 0
    case privateSize = 1
}

/// Unique `(device, inode)` identity for hard-link deduplication within a volume traversal.
public struct FileInodeKey: Hashable, Sendable {
    public let device: Int64
    public let inode: UInt64

    public init(device: Int64, inode: UInt64) {
        self.device = device
        self.inode = inode
    }
}

/// Hard-link contribution record (`st_nlink > 1`) used by `DiskTreeScanner` to avoid double-counting
/// hard links across sibling files/folders within the same parent scan.
public struct HardLinkContribution: Equatable, Sendable {
    public let key: FileInodeKey
    public let allocatedBytes: Int64

    public init(key: FileInodeKey, allocatedBytes: Int64) {
        self.key = key
        self.allocatedBytes = allocatedBytes
    }
}

/// Size of a file tree measured in one pass across three honest dimensions:
/// 1) `logicalBytes`: apparent file length sum (`st_size`),
/// 2) `allocatedBytes`: real allocated disk blocks (`st_blocks * 512`, hard links deduplicated),
/// 3) `estimatedReclaimableBytes`: immediate reclaim estimate via APFS `ATTR_CMNEXT_PRIVATESIZE`
///    when `precision == .privateSize` (or `allocatedBytes` approximation in `.fastAllocated`).
public struct DirectoryMeasure: Equatable, Sendable {
    /// Bytes really occupied on disk (`st_blocks * 512`).
    public var allocatedBytes: Int64
    /// Sum of file lengths. Much larger than `allocatedBytes` for sparse files such as `Docker.raw`.
    public var logicalBytes: Int64
    /// Estimated immediately reclaimable bytes (lower than `allocatedBytes` for APFS clones/snapshot-shared blocks).
    public var estimatedReclaimableBytes: Int64
    public var fileCount: Int
    /// Precision level at which `estimatedReclaimableBytes` was computed.
    public var precision: DirectoryMeasurePrecision
    /// True if every measured file returned a valid `ATTR_CMNEXT_PRIVATESIZE` (false if any fell back to allocated).
    public var privateSizeComplete: Bool

    public static let zero = DirectoryMeasure(
        allocatedBytes: 0,
        logicalBytes: 0,
        fileCount: 0,
        estimatedReclaimableBytes: 0,
        precision: .privateSize,
        privateSizeComplete: true
    )

    public init(
        allocatedBytes: Int64,
        logicalBytes: Int64,
        fileCount: Int,
        estimatedReclaimableBytes: Int64? = nil,
        precision: DirectoryMeasurePrecision = .fastAllocated,
        privateSizeComplete: Bool = false
    ) {
        self.allocatedBytes = allocatedBytes
        self.logicalBytes = logicalBytes
        self.estimatedReclaimableBytes = estimatedReclaimableBytes ?? allocatedBytes
        self.fileCount = fileCount
        self.precision = precision
        self.privateSizeComplete = privateSizeComplete
    }

    public static func += (lhs: inout DirectoryMeasure, rhs: DirectoryMeasure) {
        lhs.allocatedBytes += rhs.allocatedBytes
        lhs.logicalBytes += rhs.logicalBytes
        lhs.estimatedReclaimableBytes += rhs.estimatedReclaimableBytes
        lhs.fileCount += rhs.fileCount
        if rhs.precision == .fastAllocated { lhs.precision = .fastAllocated }
        if !rhs.privateSizeComplete { lhs.privateSizeComplete = false }
    }

    /// True when the logical size overstates the real footprint enough to be worth showing to the user.
    public var isNoticeablySparse: Bool {
        logicalBytes - allocatedBytes >= 100_000_000
            && Double(logicalBytes) >= Double(max(1, allocatedBytes)) * 1.2
    }
}

/// Fast directory measuring built on POSIX `fts`, one `lstat` per entry and no per-file objects.
///
/// Subtotals of every nested folder are stored in `DirectorySizeCache` keyed by `(path, precision)` so a
/// fast `st_blocks` traversal can NEVER poison a subsequent `measurePrivateSize: true` APFS clone query.
public enum DirectoryMeasurer {
    /// `SF_DATALESS` from <sys/stat.h>: the content lives only in iCloud. Reading it would trigger a download.
    public static let datalessFlag: UInt32 = 0x4000_0000

    public static func measure(
        path: String,
        cache: DirectorySizeCache? = .shared,
        measurePrivateSize: Bool = false,
        isCancelled: (() -> Bool)? = nil
    ) -> DirectoryMeasure {
        measureDetailed(
            path: path,
            cache: cache,
            measurePrivateSize: measurePrivateSize,
            collectHardLinks: false,
            isCancelled: isCancelled
        ).measure
    }

    /// Measures `path` and optionally returns hard-linked inodes (`st_nlink > 1`) encountered so sibling scans
    /// (such as `DiskTreeScanner.scanDetailed`) can deduplicate shared hard links deterministically.
    public static func measureDetailed(
        path: String,
        cache: DirectorySizeCache? = .shared,
        measurePrivateSize: Bool = false,
        collectHardLinks: Bool = false,
        isCancelled: (() -> Bool)? = nil
    ) -> (measure: DirectoryMeasure, hardLinks: [HardLinkContribution]) {
        let precision: DirectoryMeasurePrecision = measurePrivateSize ? .privateSize : .fastAllocated
        if !collectHardLinks, let cached = cache?.measure(for: path, precision: precision) {
            return (cached, [])
        }

        var root = stat()
        guard lstat(path, &root) == 0 else { return (.zero, []) }
        let kind = root.st_mode & S_IFMT
        if kind == S_IFLNK { return (.zero, []) }
        if kind != S_IFDIR {
            let single = fileMeasure(root, path: path, checkPrivateSize: true)
            cache?.store(single, for: path, precision: .privateSize)
            var links: [HardLinkContribution] = []
            if collectHardLinks && root.st_nlink > 1 && single.allocatedBytes > 0 {
                links.append(HardLinkContribution(
                    key: FileInodeKey(device: Int64(root.st_dev), inode: UInt64(root.st_ino)),
                    allocatedBytes: single.allocatedBytes
                ))
            }
            return (single, links)
        }
        if (root.st_flags & datalessFlag) != 0 { return (.zero, []) }

        if !collectHardLinks, let cached = cache?.measure(for: path, precision: precision) {
            return (cached, [])
        }

        guard let cPath = strdup(path) else { return (.zero, []) }
        defer { free(cPath) }
        var argv: [UnsafeMutablePointer<CChar>?] = [cPath, nil]
        // FTS_NOCHDIR is required: the scanners run on several threads and chdir() is process-wide.
        // FTS_XDEV keeps us on one volume, so mounted disks and firmlinks are never counted twice.
        guard let tree = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return (.zero, []) }
        defer { fts_close(tree) }

        let emptyDirMeasure = DirectoryMeasure(
            allocatedBytes: 0,
            logicalBytes: 0,
            fileCount: 0,
            estimatedReclaimableBytes: 0,
            precision: precision,
            privateSizeComplete: measurePrivateSize
        )
        var stack: [DirectoryMeasure] = []
        var result = emptyDirMeasure
        var seenHardLinks = Set<FileInodeKey>()
        var collectedLinks: [HardLinkContribution] = []
        var visited = 0
        var cancelled = false

        while let entry = fts_read(tree) {
            visited += 1
            if visited % 1024 == 0, isCancelled?() == true {
                cancelled = true
                break
            }
            let info = Int32(entry.pointee.fts_info)
            switch info {
            case FTS_D:
                if let st = entry.pointee.fts_statp, (st.pointee.st_flags & datalessFlag) != 0 {
                    stack.append(emptyDirMeasure)
                    fts_set(tree, entry, FTS_SKIP)
                    continue
                }
                // Avoid wedging `fts_build -> open$NOCANCEL` on nested CloudStorage / FileProvider / iCloud mounts (`#42`).
                if entry.pointee.fts_level > 0 {
                    let currentPath = String(cString: entry.pointee.fts_path)
                    if currentPath.hasSuffix("/Library/CloudStorage")
                        || currentPath.hasSuffix("/Library/Mobile Documents")
                        || currentPath == "/Volumes"
                        || currentPath == "/System/Volumes" {
                        stack.append(emptyDirMeasure)
                        fts_set(tree, entry, FTS_SKIP)
                        continue
                    }
                    // Only reuse cached subtotals when NOT collecting hard links AND when cached precision satisfies `precision`.
                    if !collectHardLinks, let cache,
                       let known = cache.measure(for: currentPath, precision: precision) {
                        stack.append(known)
                        fts_set(tree, entry, FTS_SKIP)
                        continue
                    }
                }
                stack.append(emptyDirMeasure)
            case FTS_DP, FTS_DNR:
                // An unreadable folder ends with FTS_DNR instead of FTS_DP and must close its level too.
                guard let done = stack.popLast() else { continue }
                if stack.isEmpty {
                    result = done
                } else {
                    stack[stack.count - 1] += done
                    // Tiny folders are cheap to measure again; keeping them would only bloat the cache.
                    if let cache, done.allocatedBytes >= 512_000 || done.fileCount >= 256 {
                        cache.store(done, for: String(cString: entry.pointee.fts_path), precision: precision)
                    }
                }
            case FTS_F, FTS_DEFAULT:
                guard let st = entry.pointee.fts_statp, !stack.isEmpty else { continue }
                let entryPath = measurePrivateSize ? String(cString: entry.pointee.fts_path) : nil
                if st.pointee.st_nlink > 1 {
                    let key = FileInodeKey(device: Int64(st.pointee.st_dev), inode: UInt64(st.pointee.st_ino))
                    // A hard link shares blocks with a file we have already counted.
                    guard seenHardLinks.insert(key).inserted else { continue }
                    let m = fileMeasure(st.pointee, path: entryPath, checkPrivateSize: measurePrivateSize)
                    stack[stack.count - 1] += m
                    if collectHardLinks && m.allocatedBytes > 0 {
                        collectedLinks.append(HardLinkContribution(key: key, allocatedBytes: m.allocatedBytes))
                    }
                } else {
                    stack[stack.count - 1] += fileMeasure(st.pointee, path: entryPath, checkPrivateSize: measurePrivateSize)
                }
            default:
                // Symlinks, unreadable folders and errors contribute nothing.
                break
            }
        }

        if cancelled {
            return (stack.reduce(into: emptyDirMeasure) { $0 += $1 }, collectedLinks)
        }
        cache?.store(result, for: path, precision: precision)
        return (result, collectedLinks)
    }

    static func fileMeasure(_ st: stat, path: String? = nil, checkPrivateSize: Bool = false) -> DirectoryMeasure {
        let allocated = Int64(st.st_blocks) * 512
        let logical = Int64(st.st_size)
        if checkPrivateSize, let path {
            if allocated == 0 {
                return DirectoryMeasure(
                    allocatedBytes: 0,
                    logicalBytes: logical,
                    fileCount: 1,
                    estimatedReclaimableBytes: 0,
                    precision: .privateSize,
                    privateSizeComplete: true
                )
            }
            if let priv = APFSInspector.privateSize(of: path) {
                return DirectoryMeasure(
                    allocatedBytes: allocated,
                    logicalBytes: logical,
                    fileCount: 1,
                    estimatedReclaimableBytes: min(allocated, max(0, priv)),
                    precision: .privateSize,
                    privateSizeComplete: true
                )
            }
            return DirectoryMeasure(
                allocatedBytes: allocated,
                logicalBytes: logical,
                fileCount: 1,
                estimatedReclaimableBytes: allocated,
                precision: .privateSize,
                privateSizeComplete: false
            )
        }
        return DirectoryMeasure(
            allocatedBytes: allocated,
            logicalBytes: logical,
            fileCount: 1,
            estimatedReclaimableBytes: allocated,
            precision: .fastAllocated,
            privateSizeComplete: false
        )
    }
}

/// Session or bounded-LRU cache of folder sizes keyed by `(path, precision)`.
/// `DirectorySizeCache.shared` is strictly session-scoped for bulk scans;
/// interactive views such as Disk Explorer must instantiate an isolated bounded LRU instance (`maxEntries` + `alwaysActive: true`).
public final class DirectorySizeCache: @unchecked Sendable {
    public static let shared = DirectorySizeCache()

    private struct CacheKey: Hashable {
        let path: String
        let precision: DirectoryMeasurePrecision
    }

    private let lock = NSLock()
    private let maxEntries: Int?
    private let alwaysActive: Bool
    private var activeSessions = 0
    private var entries: [CacheKey: DirectoryMeasure] = [:]
    private var lruOrder: [CacheKey] = []
    private var hits = 0

    public init(maxEntries: Int? = nil, alwaysActive: Bool = false) {
        self.maxEntries = maxEntries.map { max(1, $0) }
        self.alwaysActive = alwaysActive
    }

    private var isAccepting: Bool {
        alwaysActive || activeSessions > 0
    }

    /// Sessions nest: a refresh that starts during a full scan reuses its cache, and finishing one of them
    /// no longer wipes the entries that the other is still using.
    public func beginSession() {
        lock.lock()
        if !alwaysActive && activeSessions == 0 {
            entries.removeAll(keepingCapacity: true)
            lruOrder.removeAll(keepingCapacity: true)
            hits = 0
        }
        activeSessions += 1
        lock.unlock()
    }

    public func endSession() {
        lock.lock()
        activeSessions = max(0, activeSessions - 1)
        if !alwaysActive && activeSessions == 0 {
            entries.removeAll(keepingCapacity: false)
            lruOrder.removeAll(keepingCapacity: false)
        }
        lock.unlock()
    }

    /// Looks up a cached measurement satisfying `precision`.
    /// - `.privateSize` requests NEVER return a `.fastAllocated` approximation.
    /// - `.fastAllocated` requests may reuse either `.privateSize` (strictly richer) or `.fastAllocated`.
    public func measure(for path: String, precision: DirectoryMeasurePrecision = .fastAllocated) -> DirectoryMeasure? {
        lock.lock()
        defer { lock.unlock() }
        guard isAccepting else { return nil }
        let privKey = CacheKey(path: path, precision: .privateSize)
        if let exactPriv = entries[privKey] {
            hits += 1
            if maxEntries != nil { touchLRU(privKey) }
            return exactPriv
        }
        if precision == .fastAllocated {
            let fastKey = CacheKey(path: path, precision: .fastAllocated)
            if let fast = entries[fastKey] {
                hits += 1
                if maxEntries != nil { touchLRU(fastKey) }
                return fast
            }
        }
        return nil
    }

    public func store(
        _ measure: DirectoryMeasure,
        for path: String,
        precision: DirectoryMeasurePrecision? = nil
    ) {
        let effectivePrecision = precision ?? measure.precision
        let key = CacheKey(path: path, precision: effectivePrecision)
        lock.lock()
        if isAccepting {
            entries[key] = measure
            if let limit = maxEntries {
                touchLRU(key)
                while entries.count > limit, !lruOrder.isEmpty {
                    let evicted = lruOrder.removeFirst()
                    entries.removeValue(forKey: evicted)
                }
            }
        }
        lock.unlock()
    }

    public func get(_ standardizedPath: String) -> Int64? {
        measure(for: standardizedPath, precision: .fastAllocated)?.allocatedBytes
    }

    public func set(_ standardizedPath: String, value: Int64) {
        store(
            DirectoryMeasure(allocatedBytes: value, logicalBytes: value, fileCount: 1, precision: .fastAllocated),
            for: standardizedPath,
            precision: .fastAllocated
        )
    }

    /// Drops the path itself, everything below it, and every parent whose total included it across ALL precisions.
    public func invalidate(path: String) {
        let std = URL(fileURLWithPath: path).standardizedFileURL.path
        let below = std.hasSuffix("/") ? std : std + "/"
        lock.lock()
        entries = entries.filter { key, _ in
            let p = key.path
            return p != std && !p.hasPrefix(below) && !std.hasPrefix(p.hasSuffix("/") ? p : p + "/")
        }
        if maxEntries != nil {
            lruOrder.removeAll { entries[$0] == nil }
        }
        lock.unlock()
    }

    public func clearAll() {
        lock.lock()
        entries.removeAll(keepingCapacity: false)
        lruOrder.removeAll(keepingCapacity: false)
        lock.unlock()
    }

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    public var hitCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return hits
    }

    private func touchLRU(_ key: CacheKey) {
        if let idx = lruOrder.firstIndex(of: key) {
            lruOrder.remove(at: idx)
        }
        lruOrder.append(key)
    }
}
