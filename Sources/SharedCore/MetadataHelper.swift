import Foundation
import CoreServices
import Darwin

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
        return MachOInspector.architecture(of: MachOInspector.slices(at: execURL))
    }

    /// Bytes occupied on disk by a file or folder, hidden files included.
    public static func fileOrDirectorySize(at url: URL) -> Int64 {
        fastDirectorySizeIncludingHidden(at: url)
    }

    public static func fastDirectorySizeIncludingHidden(at url: URL) -> Int64 {
        measure(at: url).allocatedBytes
    }

    /// Physical and logical size of a file or folder measured in one pass.
    public static func measure(
        at url: URL,
        cache: DirectorySizeCache? = .shared,
        isCancelled: (() -> Bool)? = nil
    ) -> DirectoryMeasure {
        DirectoryMeasurer.measure(path: url.standardizedFileURL.path, cache: cache, isCancelled: isCancelled)
    }

    /// True when an entry exists at `path`, including a symlink whose target is gone.
    /// `FileManager.fileExists` follows links and reports such leftovers as missing.
    public static func entryExists(atPath path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0
    }

    /// True when the file is an iCloud placeholder whose content is not on this Mac.
    public static func isDataless(path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && (st.st_flags & DirectoryMeasurer.datalessFlag) != 0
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
        let exactOS = ["/System", "/usr", "/bin", "/sbin", "/dev", "/Applications/Safari.app"]
        if exactOS.contains(stdPath) || exactOS.contains(resolvedPath) {
            return true
        }

        var st = stat()
        if lstat(stdPath, &st) == 0, (st.st_flags & sfRestrictedFlag) != 0 {
            return true
        }
        if resolvedPath != stdPath {
            var st2 = stat()
            if lstat(resolvedPath, &st2) == 0, (st2.st_flags & sfRestrictedFlag) != 0 {
                return true
            }
        }
        return false
    }

    public static func isSymbolicLink(at url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
    }
}
