import Foundation
import CoreServices
import Darwin

public final class DirectorySizeCache: @unchecked Sendable {
    public static let shared = DirectorySizeCache()

    private let lock = NSLock()
    private var sessionActive = false
    private var entries: [String: Int64] = [:]

    private init() {}

    public func beginSession() {
        lock.lock()
        entries.removeAll(keepingCapacity: true)
        sessionActive = true
        lock.unlock()
    }

    public func endSession() {
        lock.lock()
        sessionActive = false
        entries.removeAll(keepingCapacity: false)
        lock.unlock()
    }

    public func get(_ standardizedPath: String) -> Int64? {
        lock.lock()
        defer { lock.unlock() }
        guard sessionActive else { return nil }
        return entries[standardizedPath]
    }

    public func set(_ standardizedPath: String, value: Int64) {
        lock.lock()
        if sessionActive {
            entries[standardizedPath] = value
        }
        lock.unlock()
    }

    public func invalidate(path: String) {
        let std = URL(fileURLWithPath: path).standardizedFileURL.path
        lock.lock()
        entries.removeValue(forKey: std)
        lock.unlock()
    }

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }
}

public struct FileMetadataInfo: Sendable {
    public let lastUsedDate: Date?
    public let dateAdded: Date?
    public let useCount: Int?
    public let unusedDays: Int?
    public let ageDays: Int?
}

public enum MetadataHelper {
    public static func readMetadata(url: URL) -> FileMetadataInfo {
        let now = Date()
        var lastUsed: Date?
        var dateAdded: Date?
        var useCount: Int?

        if let mdItem = MDItemCreateWithURL(kCFAllocatorDefault, url as CFURL) {
            if let d = MDItemCopyAttribute(mdItem, kMDItemLastUsedDate) as? Date {
                lastUsed = d
            }
            if let d = MDItemCopyAttribute(mdItem, kMDItemDateAdded) as? Date {
                dateAdded = d
            }
            if let n = MDItemCopyAttribute(mdItem, "kMDItemUseCount" as CFString) as? NSNumber {
                useCount = n.intValue
            }
        }

        let vals = try? url.resourceValues(forKeys: [
            .addedToDirectoryDateKey,
            .creationDateKey,
            .contentModificationDateKey,
            .contentAccessDateKey
        ])

        if dateAdded == nil {
            dateAdded = vals?.addedToDirectoryDate ?? vals?.creationDate ?? vals?.contentModificationDate
        }

        let effectiveLastUsed = lastUsed
        let unusedDays: Int? = effectiveLastUsed.map { max(0, Calendar.current.dateComponents([.day], from: $0, to: now).day ?? 0) }
        let ageDays: Int? = dateAdded.map { max(0, Calendar.current.dateComponents([.day], from: $0, to: now).day ?? 0) }

        return FileMetadataInfo(
            lastUsedDate: effectiveLastUsed,
            dateAdded: dateAdded,
            useCount: useCount,
            unusedDays: unusedDays,
            ageDays: ageDays
        )
    }

    public static func detectArchitecture(appURL: URL) -> AppArchitecture {
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let execName = plist["CFBundleExecutable"] as? String else {
            return .unknown
        }
        let execURL = appURL.appendingPathComponent("Contents/MacOS").appendingPathComponent(execName)
        guard let handle = try? FileHandle(forReadingFrom: execURL) else {
            return .unknown
        }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 4096), header.count >= 8 else {
            return .unknown
        }

        let magicLE = header.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self) }
        let magicBE = UInt32(bigEndian: magicLE)

        // Thin 64-bit Mach-O
        if magicLE == 0xFEEDFACF {
            let cpuType = header.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self) }
            if cpuType == 0x0100000C { return .appleSilicon }
            if cpuType == 0x01000007 { return .intelRosetta }
            return .unknown
        }

        // Universal Fat Mach-O
        if magicBE == 0xCAFEBABE || magicBE == 0xCAFEBABF {
            let nfat = Int(UInt32(bigEndian: header.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self) }))
            let isFat64 = (magicBE == 0xCAFEBABF)
            let archSize = isFat64 ? 32 : 20
            var hasArm64 = false
            var hasX86 = false
            let maxCount = min(nfat, 8)
            for i in 0..<maxCount {
                let offset = 8 + i * archSize
                guard offset + 4 <= header.count else { break }
                let cpu = UInt32(bigEndian: header.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) })
                if cpu == 0x0100000C { hasArm64 = true }
                if cpu == 0x01000007 { hasX86 = true }
            }
            if hasArm64 && hasX86 { return .universal }
            if hasArm64 { return .appleSilicon }
            if hasX86 { return .intelRosetta }
        }

        return .unknown
    }

    public static func fileOrDirectorySize(at url: URL) -> Int64 {
        let fm = FileManager.default
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileSizeKey]) else {
            return 0
        }
        if values.isSymbolicLink == true {
            return 0
        }
        if values.isDirectory != true {
            return Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
        }

        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileSizeKey]
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles],
            errorHandler: { _, _ in true }
        ) else {
            return 0
        }

        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let rv = try? fileURL.resourceValues(forKeys: Set(keys)) else { continue }
            if rv.isSymbolicLink == true { continue }
            if rv.isRegularFile == true {
                total += Int64(rv.totalFileAllocatedSize ?? rv.fileSize ?? 0)
            }
        }
        return total
    }

    public static func fastDirectorySizeIncludingHidden(at url: URL) -> Int64 {
        let stdPath = url.standardizedFileURL.path
        if let cached = DirectorySizeCache.shared.get(stdPath) {
            return cached
        }
        let fm = FileManager.default
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileSizeKey]) else {
            return 0
        }
        if values.isSymbolicLink == true {
            return 0
        }
        if values.isDirectory != true {
            let sz = Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
            DirectorySizeCache.shared.set(stdPath, value: sz)
            return sz
        }

        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileSizeKey]
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: keys,
            options: [],
            errorHandler: { _, _ in true }
        ) else {
            return 0
        }

        var total: Int64 = 0
        var count = 0
        let maxEntries = 120_000
        for case let fileURL as URL in enumerator {
            count += 1
            if count > maxEntries { break }
            guard let rv = try? fileURL.resourceValues(forKeys: Set(keys)) else { continue }
            if rv.isSymbolicLink == true { continue }
            if rv.isRegularFile == true {
                total += Int64(rv.totalFileAllocatedSize ?? rv.fileSize ?? 0)
            }
        }
        DirectorySizeCache.shared.set(stdPath, value: total)
        return total
    }

    private static let sfRestrictedFlag: UInt32 = 0x00080000 // SF_RESTRICTED from <sys/stat.h>

    /// Returns true ONLY for paths truly protected by macOS SIP or residing in OS-immutable locations.
    /// User-installed Apple apps in /Applications (like Final Cut Pro, GarageBand, Pages) return false.
    public static func isSIPProtected(url: URL) -> Bool {
        let stdPath = url.standardizedFileURL.path
        let resolvedPath = url.resolvingSymlinksInPath().standardizedFileURL.path

        let osPrefixes = ["/System/", "/usr/", "/bin/", "/sbin/", "/dev/", "/Library/Apple/System/"]
        for prefix in osPrefixes {
            if stdPath.hasPrefix(prefix) || resolvedPath.hasPrefix(prefix) {
                return true
            }
        }
        let exactOS = ["/System", "/usr", "/bin", "/sbin", "/dev"]
        if exactOS.contains(stdPath) || exactOS.contains(resolvedPath) {
            return true
        }

        var st = stat()
        if Darwin.lstat(stdPath, &st) == 0, (st.st_flags & sfRestrictedFlag) != 0 {
            return true
        }
        if resolvedPath != stdPath {
            var st2 = stat()
            if Darwin.lstat(resolvedPath, &st2) == 0, (st2.st_flags & sfRestrictedFlag) != 0 {
                return true
            }
        }
        return false
    }

    public static func isSymbolicLink(at url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
    }
}
