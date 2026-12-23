import Foundation

public struct CloudFile: Identifiable, Equatable, Sendable {
    public var id: String { url.path }
    public let url: URL
    public let sizeBytes: Int64
    public let lastUsedDays: Int?
}

/// Large iCloud Drive files that have a local copy. Evicting one frees the SSD and keeps the file in iCloud.
public enum CloudFileScanner {
    public static func scan(minimumBytes: Int64 = 50_000_000, isCancelled: (() -> Bool)? = nil) -> [CloudFile] {
        #if os(macOS)
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        // Desktop and Documents stay in place when they are synced with iCloud.
        let roots = ["\(home)/Library/Mobile Documents", "\(home)/Desktop", "\(home)/Documents"]
        var seen = Set<String>()
        return PersonalFileIndex.scan(roots: roots, isCancelled: isCancelled)
            .filter { !$0.isDataless && $0.allocatedBytes >= minimumBytes && seen.insert("\($0.device):\($0.inode)").inserted }
            .filter { isSafelyInCloud($0.url) }
            .map { CloudFile(url: $0.url, sizeBytes: $0.allocatedBytes, lastUsedDays: MetadataHelper.readMetadata(url: $0.url).unusedDays) }
            .sorted { $0.sizeBytes > $1.sizeBytes }
        #else
        return []
        #endif
    }

    /// Removes the local copy only. Checked again here, because the file may have been edited since the scan.
    public static func evict(_ file: CloudFile) throws {
        guard isSafelyInCloud(file.url) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [
                NSLocalizedDescriptionKey: "Файл ещё не полностью загружен в iCloud, поэтому локальная копия сохранена."
            ])
        }
        try FileManager.default.evictUbiquitousItem(at: file.url)
    }

    static func isSafelyInCloud(_ url: URL) -> Bool {
        #if os(macOS)
        let keys: Set<URLResourceKey> = [
            .isUbiquitousItemKey, .ubiquitousItemIsUploadedKey, .ubiquitousItemIsUploadingKey,
            .ubiquitousItemHasUnresolvedConflictsKey
        ]
        guard let values = try? url.resourceValues(forKeys: keys) else { return false }
        return values.isUbiquitousItem == true
            && values.ubiquitousItemIsUploaded == true
            && values.ubiquitousItemIsUploading != true
            && values.ubiquitousItemHasUnresolvedConflicts != true
        #else
        return false
        #endif
    }
}
