import Foundation
import CryptoKit
import Darwin

/// Finds byte-identical files. A file is reported only when its whole content was read successfully.
public enum DuplicateFinder {
    public struct Group: Sendable {
        public let hash: String
        public let sizeBytes: Int64
        /// The copy to keep comes first.
        public let files: [PersonalFile]
        /// Paths of APFS clones that already share their blocks with the kept copy.
        public let sharedWithOriginal: Set<String>
    }

    private enum ReadError: Error {
        case incomplete
    }

    private final class Collector: @unchecked Sendable {
        private let lock = NSLock()
        private var groups: [Group] = []

        func add(_ new: [Group]) {
            lock.lock()
            groups.append(contentsOf: new)
            lock.unlock()
        }

        var all: [Group] {
            lock.lock()
            defer { lock.unlock() }
            return groups
        }
    }

    public static func find(
        in files: [PersonalFile],
        keepRule: DuplicateKeepRule,
        isCancelled: (@Sendable () -> Bool)? = nil
    ) -> [Group] {
        var bySize: [Int64: [PersonalFile]] = [:]
        var seen = Set<String>()
        for file in files where !file.isDataless && !file.isInsideProject {
            // Hard links are one file with two names: deleting a "copy" frees nothing.
            guard seen.insert("\(file.device):\(file.inode)").inserted else { continue }
            bySize[file.logicalBytes, default: []].append(file)
        }

        // Biggest first, so that a cancelled scan has already covered what matters most.
        let candidates = bySize.values.filter { $0.count >= 2 }.sorted { $0[0].logicalBytes > $1[0].logicalBytes }
        let collector = Collector()
        DispatchQueue.concurrentPerform(iterations: candidates.count) { index in
            if isCancelled?() == true { return }
            collector.add(split(candidates[index], keepRule: keepRule, isCancelled: isCancelled))
        }
        return collector.all.sorted {
            $0.sizeBytes != $1.sizeBytes ? $0.sizeBytes > $1.sizeBytes : $0.hash < $1.hash
        }
    }

    private static func split(
        _ sameSize: [PersonalFile],
        keepRule: DuplicateKeepRule,
        isCancelled: (@Sendable () -> Bool)?
    ) -> [Group] {
        var result: [Group] = []
        for partial in grouped(sameSize, by: { try edgeHash(of: $0) }).values where partial.count >= 2 {
            if isCancelled?() == true { return result }
            for (hash, copies) in grouped(partial, by: { try fullHash(of: $0) }) where copies.count >= 2 {
                let ordered = copies.sorted { shouldKeep($0, over: $1, rule: keepRule) }
                let originBlock = firstPhysicalBlock(of: ordered[0].path)
                let shared = ordered.dropFirst()
                    .filter { originBlock != nil && $0.device == ordered[0].device && firstPhysicalBlock(of: $0.path) == originBlock }
                    .map(\.path)
                result.append(Group(
                    hash: hash,
                    sizeBytes: ordered[0].logicalBytes,
                    files: ordered,
                    sharedWithOriginal: Set(shared)
                ))
            }
        }
        return result
    }

    /// Files that cannot be read are dropped. They used to hash to the digest of an empty string, so two
    /// unreadable files of equal size were declared exact copies and one was pre-selected for deletion.
    private static func grouped(
        _ files: [PersonalFile],
        by hash: (PersonalFile) throws -> String
    ) -> [String: [PersonalFile]] {
        var out: [String: [PersonalFile]] = [:]
        for file in files {
            guard let key = try? hash(file) else { continue }
            out[key, default: []].append(file)
        }
        return out
    }

    private static func edgeHash(of file: PersonalFile) throws -> String {
        let handle = try FileHandle(forReadingFrom: file.url)
        defer { try? handle.close() }
        let chunk = 65_536
        var hasher = SHA256()
        guard let head = try handle.read(upToCount: chunk), !head.isEmpty else { throw ReadError.incomplete }
        hasher.update(data: head)
        if file.logicalBytes > Int64(chunk * 2) {
            try handle.seek(toOffset: UInt64(file.logicalBytes - Int64(chunk)))
            guard let tail = try handle.read(upToCount: chunk), !tail.isEmpty else { throw ReadError.incomplete }
            hasher.update(data: tail)
        }
        return hex(hasher)
    }

    private static func fullHash(of file: PersonalFile) throws -> String {
        let handle = try FileHandle(forReadingFrom: file.url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var total: Int64 = 0
        var reachedEnd = false
        while !reachedEnd {
            try autoreleasepool {
                if let data = try handle.read(upToCount: 1_048_576), !data.isEmpty {
                    hasher.update(data: data)
                    total += Int64(data.count)
                } else {
                    reachedEnd = true
                }
            }
        }
        // The file changed or was cut short while we were reading it.
        guard total == file.logicalBytes else { throw ReadError.incomplete }
        return hex(hasher)
    }

    private static func hex(_ hasher: SHA256) -> String {
        hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func shouldKeep(_ lhs: PersonalFile, over rhs: PersonalFile, rule: DuplicateKeepRule) -> Bool {
        switch rule {
        case .newest:
            if lhs.modified != rhs.modified { return lhs.modified > rhs.modified }
        case .shortestPath:
            break
        case .oldest:
            let leftIsCopy = looksLikeCopyName((lhs.path as NSString).lastPathComponent)
            let rightIsCopy = looksLikeCopyName((rhs.path as NSString).lastPathComponent)
            if leftIsCopy != rightIsCopy { return !leftIsCopy }
            if lhs.modified != rhs.modified { return lhs.modified < rhs.modified }
        }
        if lhs.path.count != rhs.path.count { return lhs.path.count < rhs.path.count }
        return lhs.path < rhs.path
    }

    static func looksLikeCopyName(_ name: String) -> Bool {
        let low = name.lowercased()
        return low.contains(" copy") || low.contains("копия")
            || name.range(of: #"\(\d+\)"#, options: .regularExpression) != nil
    }

    /// Device offset of the first block. Two files with the same offset are APFS clones.
    private static func firstPhysicalBlock(of path: String) -> Int64? {
        #if os(macOS)
        let descriptor = open(path, O_RDONLY)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var location = log2phys()
        guard fcntl(descriptor, F_LOG2PHYS, &location) == 0, location.l2p_devoffset > 0 else { return nil }
        return Int64(location.l2p_devoffset)
        #else
        return nil
        #endif
    }
}

/// Keeps duplicate groups truthful after files disappear, whoever deleted them.
public enum DuplicateGroupReconciler {
    /// If the kept copy is gone, the best remaining copy takes its place; a group with one file left is no
    /// longer a duplicate. Without this the last surviving copy stayed pre-selected for deletion.
    public static func normalized(_ items: [ClutterItem]) -> [ClutterItem] {
        var members: [String: [Int]] = [:]
        for (index, item) in items.enumerated() where item.section == .duplicates {
            guard let group = item.duplicateGroupID else { continue }
            members[group, default: []].append(index)
        }

        var replacements: [Int: ClutterItem] = [:]
        var dropped = Set<Int>()
        for indices in members.values {
            if indices.count < 2 {
                dropped.formUnion(indices)
            } else if !indices.contains(where: { items[$0].isOriginalCopy }) {
                let heir = indices.min { items[$0].url.path.count < items[$1].url.path.count } ?? indices[0]
                replacements[heir] = items[heir].promotedToOriginal()
            }
        }
        guard !dropped.isEmpty || !replacements.isEmpty else { return items }
        return items.enumerated().compactMap { index, item in
            dropped.contains(index) ? nil : (replacements[index] ?? item)
        }
    }

    /// Final check right before deletion: a copy may go only while another file of its group is still on
    /// disk with the same size. The scan can be days old by then.
    public static func splitBySurvivingCopy(
        deleting items: [ClutterItem],
        all: [ClutterItem],
        fileSize: (URL) -> Int64? = logicalSize
    ) -> (allowed: [ClutterItem], refused: [ClutterItem]) {
        let deletingIDs = Set(items.map(\.id))
        var allowed: [ClutterItem] = []
        var refused: [ClutterItem] = []
        for item in items {
            guard item.section == .duplicates, let group = item.duplicateGroupID else {
                allowed.append(item)
                continue
            }
            let size = fileSize(item.url)
            let hasSurvivor = all.contains { other in
                other.section == .duplicates && other.duplicateGroupID == group
                    && !deletingIDs.contains(other.id)
                    && size != nil && fileSize(other.url) == size
            }
            if hasSurvivor { allowed.append(item) } else { refused.append(item) }
        }
        return (allowed, refused)
    }

    public static func logicalSize(of url: URL) -> Int64? {
        var st = stat()
        guard lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        return Int64(st.st_size)
    }
}

extension ClutterItem {
    func promotedToOriginal() -> ClutterItem {
        ClutterItem(
            title: title,
            subtitle: subtitle,
            url: url,
            section: section,
            sizeBytes: sizeBytes,
            ageDays: ageDays,
            unusedDays: unusedDays,
            category: .keep,
            verdictReason: "Последняя оставшаяся копия — защищена от случайного удаления.",
            tags: [SmartTag(text: "Оригинал (сохранить)", icon: "checkmark.seal.fill", tone: .success)],
            isProtected: true,
            isSelected: false,
            duplicateGroupID: duplicateGroupID,
            isOriginalCopy: true,
            logicalBytes: logicalBytes
        )
    }
}
