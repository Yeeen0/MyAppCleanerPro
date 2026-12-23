import Foundation
import Darwin

/// Size of a file tree measured in one pass.
public struct DirectoryMeasure: Equatable, Sendable {
    /// Bytes really occupied on disk (`st_blocks * 512`). This is what deletion can free.
    public var allocatedBytes: Int64
    /// Sum of file lengths. Much larger than `allocatedBytes` for sparse files such as `Docker.raw`.
    public var logicalBytes: Int64
    public var fileCount: Int

    public static let zero = DirectoryMeasure(allocatedBytes: 0, logicalBytes: 0, fileCount: 0)

    public init(allocatedBytes: Int64, logicalBytes: Int64, fileCount: Int) {
        self.allocatedBytes = allocatedBytes
        self.logicalBytes = logicalBytes
        self.fileCount = fileCount
    }

    public static func += (lhs: inout DirectoryMeasure, rhs: DirectoryMeasure) {
        lhs.allocatedBytes += rhs.allocatedBytes
        lhs.logicalBytes += rhs.logicalBytes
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
        isCancelled: (() -> Bool)? = nil
    ) -> DirectoryMeasure {
        if let cached = cache?.measure(for: path) { return cached }

        var root = stat()
        guard lstat(path, &root) == 0 else { return .zero }
        let kind = root.st_mode & S_IFMT
        if kind == S_IFLNK { return .zero }
        if kind != S_IFDIR {
            let single = fileMeasure(root)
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
                stack[stack.count - 1] += fileMeasure(st.pointee)
            default:
                // Symlinks, unreadable folders and errors contribute nothing.
                break
            }
        }

        if cancelled { return stack.reduce(into: .zero) { $0 += $1 } }
        cache?.store(result, for: path)
        return result
    }

    static func fileMeasure(_ st: stat) -> DirectoryMeasure {
        DirectoryMeasure(
            allocatedBytes: Int64(st.st_blocks) * 512,
            logicalBytes: Int64(st.st_size),
            fileCount: 1
        )
    }
}

/// Session cache of folder sizes shared by all scanners.
public final class DirectorySizeCache: @unchecked Sendable {
    public static let shared = DirectorySizeCache()

    private let lock = NSLock()
    private var activeSessions = 0
    private var entries: [String: DirectoryMeasure] = [:]
    private var hits = 0

    init() {}

    /// Sessions nest: a refresh that starts during a full scan reuses its cache, and finishing one of them
    /// no longer wipes the entries that the other is still using.
    public func beginSession() {
        lock.lock()
        if activeSessions == 0 {
            entries.removeAll(keepingCapacity: true)
            hits = 0
        }
        activeSessions += 1
        lock.unlock()
    }

    public func endSession() {
        lock.lock()
        activeSessions = max(0, activeSessions - 1)
        if activeSessions == 0 {
            entries.removeAll(keepingCapacity: false)
        }
        lock.unlock()
    }

    public func measure(for path: String) -> DirectoryMeasure? {
        lock.lock()
        defer { lock.unlock() }
        guard activeSessions > 0, let found = entries[path] else { return nil }
        hits += 1
        return found
    }

    public func store(_ measure: DirectoryMeasure, for path: String) {
        lock.lock()
        if activeSessions > 0 { entries[path] = measure }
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
}
