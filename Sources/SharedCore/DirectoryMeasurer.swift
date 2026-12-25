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

/// Size of a file tree measured in one pass across three honest dimensions:
/// 1) `logicalBytes`: apparent file length sum (`st_size`),
/// 2) `allocatedBytes`: real allocated disk blocks (`st_blocks * 512`, hard links deduplicated),
/// 3) `estimatedReclaimableBytes`: immediate reclaim estimate via APFS `ATTR_CMNEXT_PRIVATESIZE`
///    (honest fallback to `allocatedBytes` on non-APFS volumes; never a 100% guarantee when snapshots/clones overlap).
public struct DirectoryMeasure: Equatable, Sendable {
    /// Bytes really occupied on disk (`st_blocks * 512`).
    public var allocatedBytes: Int64
    /// Sum of file lengths. Much larger than `allocatedBytes` for sparse files such as `Docker.raw`.
    public var logicalBytes: Int64
    /// Estimated immediately reclaimable bytes (lower than `allocatedBytes` for APFS clones/snapshot-shared blocks).
    public var estimatedReclaimableBytes: Int64
    public var fileCount: Int

    public static let zero = DirectoryMeasure(allocatedBytes: 0, logicalBytes: 0, fileCount: 0, estimatedReclaimableBytes: 0)

    public init(
        allocatedBytes: Int64,
        logicalBytes: Int64,
        fileCount: Int,
        estimatedReclaimableBytes: Int64? = nil
    ) {
        self.allocatedBytes = allocatedBytes
        self.logicalBytes = logicalBytes
        self.estimatedReclaimableBytes = estimatedReclaimableBytes ?? allocatedBytes
        self.fileCount = fileCount
    }

    public static func += (lhs: inout DirectoryMeasure, rhs: DirectoryMeasure) {
        lhs.allocatedBytes += rhs.allocatedBytes
        lhs.logicalBytes += rhs.logicalBytes
        lhs.estimatedReclaimableBytes += rhs.estimatedReclaimableBytes
        lhs.fileCount += rhs.fileCount
    }

    /// True when the logical size overstates the real footprint enough to be worth showing to the user.
    public var isNoticeablySparse: Bool {
        logicalBytes - allocatedBytes >= 100_000_000
            && Double(logicalBytes) >= Double(max(1, allocatedBytes)) * 1.2
    }
}

/// Fast directory measuring built on POSIX `fts`, one `lstat` per entry and no per-file objects.
///
/// Subtotals of every nested folder are stored in `DirectorySizeCache` during the same pass, so when the
/// scanners later ask for `…/Google/Chrome/Default` after `…/Google` was measured, no disk access happens.
public enum DirectoryMeasurer {
    /// `SF_DATALESS` from <sys/stat.h>: the content lives only in iCloud. Reading it would trigger a download.
    public static let datalessFlag: UInt32 = 0x4000_0000

    private struct FileKey: Hashable {
        let device: Int64
        let inode: UInt64
    }

    public static func measure(
        path: String,
        cache: DirectorySizeCache? = .shared,
        measurePrivateSize: Bool = false,
        isCancelled: (() -> Bool)? = nil
    ) -> DirectoryMeasure {
        if let cached = cache?.measure(for: path) { return cached }

        var root = stat()
        guard lstat(path, &root) == 0 else { return .zero }
        let kind = root.st_mode & S_IFMT
        if kind == S_IFLNK { return .zero }
        if kind != S_IFDIR {
            let single = fileMeasure(root, path: path, checkPrivateSize: true)
            cache?.store(single, for: path)
            return single
        }
        if (root.st_flags & datalessFlag) != 0 { return .zero }

        guard let cPath = strdup(path) else { return .zero }
        defer { free(cPath) }
        var argv: [UnsafeMutablePointer<CChar>?] = [cPath, nil]
        // FTS_NOCHDIR is required: the scanners run on several threads and chdir() is process-wide.
        // FTS_XDEV keeps us on one volume, so mounted disks and firmlinks are never counted twice.
        guard let tree = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return .zero }
        defer { fts_close(tree) }

        var stack: [DirectoryMeasure] = []
        var result = DirectoryMeasure.zero
        var seenHardLinks = Set<FileKey>()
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
                    stack.append(.zero)
                    fts_set(tree, entry, FTS_SKIP)
                    continue
                }
                if entry.pointee.fts_level > 0, let cache,
                   let known = cache.measure(for: String(cString: entry.pointee.fts_path)) {
                    stack.append(known)
                    fts_set(tree, entry, FTS_SKIP)
                } else {
                    stack.append(.zero)
                }
            case FTS_DP, FTS_DNR:
                // An unreadable folder ends with FTS_DNR instead of FTS_DP and must close its level too.
                guard let done = stack.popLast() else { continue }
                if stack.isEmpty {
                    result = done
                } else {
                    stack[stack.count - 1] += done
                    // Tiny folders are cheap to measure again; keeping them would only bloat the cache.
                    if let cache, done.allocatedBytes >= 512_000 || done.fileCount >= 256 {
                        cache.store(done, for: String(cString: entry.pointee.fts_path))
                    }
                }
            case FTS_F, FTS_DEFAULT:
                guard let st = entry.pointee.fts_statp, !stack.isEmpty else { continue }
                if st.pointee.st_nlink > 1 {
                    let key = FileKey(device: Int64(st.pointee.st_dev), inode: UInt64(st.pointee.st_ino))
                    // A hard link shares blocks with a file we have already counted.
                    guard seenHardLinks.insert(key).inserted else { continue }
                }
                let entryPath = measurePrivateSize ? String(cString: entry.pointee.fts_path) : nil
                stack[stack.count - 1] += fileMeasure(st.pointee, path: entryPath, checkPrivateSize: measurePrivateSize)
            default:
                // Symlinks, unreadable folders and errors contribute nothing.
                break
            }
        }

        if cancelled { return stack.reduce(into: .zero) { $0 += $1 } }
        cache?.store(result, for: path)
        return result
    }

    static func fileMeasure(_ st: stat, path: String? = nil, checkPrivateSize: Bool = false) -> DirectoryMeasure {
        let allocated = Int64(st.st_blocks) * 512
        let logical = Int64(st.st_size)
        let reclaimable: Int64
        if checkPrivateSize, let path, allocated > 0 {
            reclaimable = APFSInspector.estimatedReclaimableBytes(of: path, allocatedBytes: allocated)
        } else {
            reclaimable = allocated
        }
        return DirectoryMeasure(
            allocatedBytes: allocated,
            logicalBytes: logical,
            fileCount: 1,
            estimatedReclaimableBytes: reclaimable
        )
    }
}

/// Session or bounded-LRU cache of folder sizes.
/// `DirectorySizeCache.shared` is strictly session-scoped for bulk scans;
/// interactive views such as Disk Explorer must instantiate an isolated bounded LRU instance (`maxEntries` + `alwaysActive: true`).
public final class DirectorySizeCache: @unchecked Sendable {
    public static let shared = DirectorySizeCache()

    private let lock = NSLock()
    private let maxEntries: Int?
    private let alwaysActive: Bool
    private var activeSessions = 0
    private var entries: [String: DirectoryMeasure] = [:]
    private var lruOrder: [String] = []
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

    public func measure(for path: String) -> DirectoryMeasure? {
        lock.lock()
        defer { lock.unlock() }
        guard isAccepting, let found = entries[path] else { return nil }
        hits += 1
        if maxEntries != nil {
            touchLRU(path)
        }
        return found
    }

    public func store(_ measure: DirectoryMeasure, for path: String) {
        lock.lock()
        if isAccepting {
            entries[path] = measure
            if let limit = maxEntries {
                touchLRU(path)
                while entries.count > limit, !lruOrder.isEmpty {
                    let evicted = lruOrder.removeFirst()
                    entries.removeValue(forKey: evicted)
                }
            }
        }
        lock.unlock()
    }

    public func get(_ standardizedPath: String) -> Int64? {
        measure(for: standardizedPath)?.allocatedBytes
    }

    public func set(_ standardizedPath: String, value: Int64) {
        store(DirectoryMeasure(allocatedBytes: value, logicalBytes: value, fileCount: 1), for: standardizedPath)
    }

    /// Drops the path itself, everything below it, and every parent whose total included it.
    public func invalidate(path: String) {
        let std = URL(fileURLWithPath: path).standardizedFileURL.path
        let below = std.hasSuffix("/") ? std : std + "/"
        lock.lock()
        entries = entries.filter { key, _ in
            key != std && !key.hasPrefix(below) && !std.hasPrefix(key.hasSuffix("/") ? key : key + "/")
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

    private func touchLRU(_ key: String) {
        if let idx = lruOrder.firstIndex(of: key) {
            lruOrder.remove(at: idx)
        }
        lruOrder.append(key)
    }
}
