import Foundation
import Darwin

/// One large file found in the user's personal folders.
public struct PersonalFile: Sendable, Equatable {
    public let path: String
    public let logicalBytes: Int64
    public let allocatedBytes: Int64
    public let modified: TimeInterval
    public let device: Int64
    public let inode: UInt64
    /// Content is only in iCloud. Such files are never opened: reading one would download it.
    public let isDataless: Bool
    /// The file belongs to a source checkout, where identical files are normal and must stay in place.
    public let isInsideProject: Bool
    /// True for whole macOS bundles/libraries (e.g. `.fcpbundle`, `.photoslibrary`) measured without descending inside.
    public let isPackage: Bool

    public var url: URL { URL(fileURLWithPath: path) }

    public init(
        path: String,
        logicalBytes: Int64,
        allocatedBytes: Int64,
        modified: TimeInterval,
        device: Int64,
        inode: UInt64,
        isDataless: Bool,
        isInsideProject: Bool,
        isPackage: Bool = false
    ) {
        self.path = path
        self.logicalBytes = logicalBytes
        self.allocatedBytes = allocatedBytes
        self.modified = modified
        self.device = device
        self.inode = inode
        self.isDataless = isDataless
        self.isInsideProject = isInsideProject
        self.isPackage = isPackage
    }
}

/// Walks Downloads, Desktop, Documents and Movies once and feeds both the "large files" and the
/// "duplicates" sections. They used to walk the same folders separately.
public enum PersonalFileIndex {
    public static let minimumBytes: Int64 = 512_000
    private static let maximumEntries = 400_000
    private static let hiddenFlag: UInt32 = 0x8000 // UF_HIDDEN

    /// Bundles look like one file in Finder; offering their insides for deletion would corrupt them.
    static let packageExtensions: Set<String> = [
        "app", "appbundle", "framework", "bundle", "plugin", "kext", "xpc", "appex", "pkg", "mpkg",
        "photoslibrary", "photolibrary", "aplibrary", "musiclibrary", "tvlibrary", "imovielibrary",
        "fcpbundle", "fcpproject", "band", "logicx", "rtfd", "pages", "numbers", "key", "sparsebundle",
        "xcodeproj", "xcworkspace", "xcarchive", "playground", "docset", "utm", "pvm", "vmwarevm", "vbox",
        "lrdata", "lrlibrary", "cocatalog", "scptd", "download"
    ]

    static let measurableLibraryPackages: Set<String> = [
        "fcpbundle", "imovielibrary", "photoslibrary", "photolibrary", "aplibrary",
        "musiclibrary", "tvlibrary", "logicx", "band", "utm", "pvm", "vmwarevm",
        "vbox", "sparsebundle", "lrlibrary", "lrdata", "cocatalog"
    ]

    static let dependencyFolders: Set<String> = [
        "node_modules", "site-packages", "venv", "pods", "carthage", "deriveddata", "__pycache__", "vendor"
    ]

    public static func scan(
        roots: [String],
        isCancelled: (() -> Bool)? = nil
    ) -> [PersonalFile] {
        var found: [PersonalFile] = []
        for root in roots {
            if isCancelled?() == true { break }
            scan(root: root, into: &found, isCancelled: isCancelled)
        }
        return found
    }

    private static func scan(root: String, into found: inout [PersonalFile], isCancelled: (() -> Bool)?) {
        guard let cPath = strdup(root) else { return }
        defer { free(cPath) }
        var argv: [UnsafeMutablePointer<CChar>?] = [cPath, nil]
        guard let tree = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return }
        defer { fts_close(tree) }

        var visited = 0
        var projectLevel: Int?
        while let entry = fts_read(tree) {
            visited += 1
            if visited > maximumEntries { return }
            if visited % 512 == 0, isCancelled?() == true { return }

            let level = Int(entry.pointee.fts_level)
            let info = Int32(entry.pointee.fts_info)
            if let open = projectLevel, level <= open, info != FTS_DP { projectLevel = nil }

            guard info == FTS_D || info == FTS_F, let st = entry.pointee.fts_statp else { continue }
            let path = String(cString: entry.pointee.fts_path)
            let name = (path as NSString).lastPathComponent
            let flags = st.pointee.st_flags
            let isHidden = name.hasPrefix(".") || (flags & hiddenFlag) != 0

            if info == FTS_D {
                guard level > 0 else { continue }
                let ext = (name as NSString).pathExtension.lowercased()
                let isPkg = packageExtensions.contains(ext)
                let isDataless = (flags & DirectoryMeasurer.datalessFlag) != 0
                if isHidden || isPkg || dependencyFolders.contains(name.lowercased()) || isDataless {
                    fts_set(tree, entry, FTS_SKIP)
                    if isPkg && !isHidden && !isDataless && measurableLibraryPackages.contains(ext) {
                        let measure = DirectoryMeasurer.measure(path: path, isCancelled: isCancelled)
                        if measure.allocatedBytes >= 100_000_000 {
                            found.append(PersonalFile(
                                path: path,
                                logicalBytes: measure.logicalBytes,
                                allocatedBytes: measure.allocatedBytes,
                                modified: TimeInterval(st.pointee.st_mtimespec.tv_sec),
                                device: Int64(st.pointee.st_dev),
                                inode: UInt64(st.pointee.st_ino),
                                isDataless: false,
                                isInsideProject: false,
                                isPackage: true
                            ))
                        }
                    }
                } else if projectLevel == nil, MetadataHelper.entryExists(atPath: path + "/.git") {
                    projectLevel = level
                }
                continue
            }

            guard !isHidden, Int64(st.pointee.st_size) >= minimumBytes else { continue }
            found.append(PersonalFile(
                path: path,
                logicalBytes: Int64(st.pointee.st_size),
                allocatedBytes: Int64(st.pointee.st_blocks) * 512,
                modified: TimeInterval(st.pointee.st_mtimespec.tv_sec),
                device: Int64(st.pointee.st_dev),
                inode: UInt64(st.pointee.st_ino),
                isDataless: (flags & DirectoryMeasurer.datalessFlag) != 0,
                isInsideProject: projectLevel != nil
            ))
        }
    }
}
