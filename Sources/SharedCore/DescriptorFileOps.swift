import Foundation
import Darwin

public enum DescriptorError: Error, Equatable, Sendable {
    case invalidPath(String)
    case symlinkEncountered(String)
    case notFound(String)
    case crossDeviceBoundary(String)
    case sipProtected(String)
    case destinationExists(String)
    case insecureDirectory(String)
    case identityMismatch(String)
    case posixError(operation: String, path: String, errno: Int32)

    public var localizedDescription: String {
        switch self {
        case .invalidPath(let p): return "Недопустимый путь: \(p)"
        case .symlinkEncountered(let p): return "Обнаружен симлинк на защищённом пути: \(p)"
        case .notFound(let p): return "Объект не найден: \(p)"
        case .crossDeviceBoundary(let p): return "Объект пересекает границу тома (mount boundary): \(p)"
        case .sipProtected(let p): return "Защищено SIP (SF_RESTRICTED): \(p)"
        case .destinationExists(let p): return "По исходному пути уже существует объект: \(p)"
        case .insecureDirectory(let p): return "Небезопасные права или владелец каталога: \(p)"
        case .identityMismatch(let p): return "Объект изменился после предпросмотра (подмена или обновление файла): \(p)"
        case .posixError(let op, let p, let err):
            return "Ошибка \(op) для \(p): \(String(cString: strerror(err))) (errno=\(err))"
        }
    }
}

/// Captured POSIX + macOS metadata used to restore quarantined objects faithfully.
public struct CapturedFileMetadata: Codable, Equatable, Sendable {
    public let device: Int64
    public let inode: UInt64
    public let uid: UInt32
    public let gid: UInt32
    public let mode: UInt16
    public let flags: UInt32
    public let isDirectory: Bool
    public let xattrs: [String: Data]

    public init(
        device: Int64,
        inode: UInt64,
        uid: UInt32,
        gid: UInt32,
        mode: UInt16,
        flags: UInt32,
        isDirectory: Bool,
        xattrs: [String: Data]
    ) {
        self.device = device
        self.inode = inode
        self.uid = uid
        self.gid = gid
        self.mode = mode
        self.flags = flags
        self.isDirectory = isDirectory
        self.xattrs = xattrs
    }
}

/// Descriptor-based (`openat`/`fstatat`/`O_NOFOLLOW`/`unlinkat`/`renameat`) filesystem primitives
/// designed to eliminate TOCTOU races in privileged operations.
public enum DescriptorFileOps {
    private static let sfRestricted: UInt32 = 0x0008_0000 // SF_RESTRICTED
    private static let userImmutableMask: UInt32 = UInt32(UF_IMMUTABLE | UF_APPEND)

    /// Normalizes known immutable macOS root firmlink/symlink prefixes (`/var` -> `/private/var`,
    /// `/tmp` -> `/private/tmp`, `/etc` -> `/private/etc`) without calling `realpath()` on user-controlled paths.
    public static func canonicalizeSystemRootPrefix(_ rawPath: String) -> String {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return trimmed }
        if trimmed == "/var" { return "/private/var" }
        if trimmed.hasPrefix("/var/") { return "/private" + trimmed }
        if trimmed == "/tmp" { return "/private/tmp" }
        if trimmed.hasPrefix("/tmp/") { return "/private" + trimmed }
        if trimmed == "/etc" { return "/private/etc" }
        if trimmed.hasPrefix("/etc/") { return "/private" + trimmed }
        return trimmed
    }

    /// Splits an absolute path into clean single-segment components, rejecting `..`, `.`, empty, or control chars.
    public static func strictPathComponents(_ rawPath: String) throws -> [String] {
        guard !rawPath.isEmpty, rawPath.hasPrefix("/") else {
            throw DescriptorError.invalidPath(rawPath)
        }
        if rawPath.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
            throw DescriptorError.invalidPath(rawPath)
        }
        let canonical = canonicalizeSystemRootPrefix(rawPath)
        let rawParts = canonical.split(separator: "/", omittingEmptySubsequences: false)
        var components: [String] = []
        for (idx, part) in rawParts.enumerated() {
            if idx == 0 && part.isEmpty { continue }
            if idx == rawParts.count - 1 && part.isEmpty { continue }
            if part.isEmpty || part == "." || part == ".." {
                throw DescriptorError.invalidPath(rawPath)
            }
            components.append(String(part))
        }
        return components
    }

    /// Walks every component from `/` using `openat(..., O_RDONLY | O_DIRECTORY | O_NOFOLLOW)`.
    /// Any symlink anywhere in the path fails with `.symlinkEncountered`.
    public static func openDirectoryNoFollow(path: String) throws -> Int32 {
        let components = try strictPathComponents(path)
        var currentFD = open("/", O_RDONLY | O_DIRECTORY)
        guard currentFD >= 0 else {
            throw DescriptorError.posixError(operation: "open(/)", path: "/", errno: errno)
        }

        var walked = ""
        for comp in components {
            walked += "/\(comp)"
            let nextFD = openat(currentFD, comp, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            if nextFD < 0 {
                let err = errno
                close(currentFD)
                if err == ELOOP || err == ENOTDIR {
                    // Check if it's actually a symlink to give a clear error
                    var st = stat()
                    if lstat(walked, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK {
                        throw DescriptorError.symlinkEncountered(walked)
                    }
                    throw DescriptorError.symlinkEncountered(walked)
                }
                if err == ENOENT {
                    throw DescriptorError.notFound(walked)
                }
                throw DescriptorError.posixError(operation: "openat", path: walked, errno: err)
            }
            close(currentFD)
            currentFD = nextFD
        }
        return currentFD
    }

    /// Ensures a directory chain exists and contains NO symlinks, verifying ownership & non-group/world-writable
    /// permissions on the final directory (and created segments).
    public static func ensureSecureDirectory(
        path: String,
        expectedOwnerUID: UInt32,
        mode: mode_t = 0o755,
        requireStrictOwnerOnFinal: Bool = true
    ) throws -> Int32 {
        let components = try strictPathComponents(path)
        var currentFD = open("/", O_RDONLY | O_DIRECTORY)
        guard currentFD >= 0 else {
            throw DescriptorError.posixError(operation: "open(/)", path: "/", errno: errno)
        }

        var walked = ""
        for (index, comp) in components.enumerated() {
            walked += "/\(comp)"
            var nextFD = openat(currentFD, comp, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            if nextFD < 0 && errno == ENOENT {
                if mkdirat(currentFD, comp, mode) != 0 && errno != EEXIST {
                    let err = errno
                    close(currentFD)
                    throw DescriptorError.posixError(operation: "mkdirat", path: walked, errno: err)
                }
                nextFD = openat(currentFD, comp, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            }
            if nextFD < 0 {
                let err = errno
                close(currentFD)
                if err == ELOOP || err == ENOTDIR {
                    throw DescriptorError.symlinkEncountered(walked)
                }
                throw DescriptorError.posixError(operation: "openat", path: walked, errno: err)
            }
            close(currentFD)
            currentFD = nextFD

            let isFinal = (index == components.count - 1)
            if isFinal {
                var st = stat()
                guard fstat(currentFD, &st) == 0 else {
                    let err = errno
                    close(currentFD)
                    throw DescriptorError.posixError(operation: "fstat", path: walked, errno: err)
                }
                if requireStrictOwnerOnFinal {
                    if st.st_uid != expectedOwnerUID || (st.st_mode & (S_IWGRP | S_IWOTH)) != 0 {
                        close(currentFD)
                        throw DescriptorError.insecureDirectory(walked)
                    }
                }
            }
        }
        return currentFD
    }

    /// Opens the parent directory of `targetPath` strictly with `O_NOFOLLOW`, validates the leaf via
    /// `fstatat(..., AT_SYMLINK_NOFOLLOW)`, optionally enforces `expectedIdentity` captured during preview (`#08`),
    /// and returns `(parentFD, leafName, leafStat, parentStat)`. Caller MUST `close(parentFD)`.
    public static func openVerifiedParent(
        for targetPath: String,
        expectedIdentity: TargetFileIdentity? = nil
    ) throws -> (
        parentFD: Int32,
        leafName: String,
        leafStat: stat,
        parentStat: stat
    ) {
        let components = try strictPathComponents(targetPath)
        guard let leafName = components.last, components.count >= 1 else {
            throw DescriptorError.invalidPath(targetPath)
        }
        let parentPath = components.count == 1 ? "/" : "/" + components.dropLast().joined(separator: "/")
        let parentFD = try openDirectoryNoFollow(path: parentPath)

        var parentSt = stat()
        guard fstat(parentFD, &parentSt) == 0 else {
            let err = errno
            close(parentFD)
            throw DescriptorError.posixError(operation: "fstat(parent)", path: parentPath, errno: err)
        }

        var leafSt = stat()
        guard fstatat(parentFD, leafName, &leafSt, AT_SYMLINK_NOFOLLOW) == 0 else {
            let err = errno
            close(parentFD)
            if err == ENOENT {
                throw DescriptorError.notFound(targetPath)
            }
            throw DescriptorError.posixError(operation: "fstatat", path: targetPath, errno: err)
        }

        // Refuse crossing a mount/volume boundary (e.g. an unexpected mount point inside a user dir).
        if parentSt.st_dev != leafSt.st_dev {
            close(parentFD)
            throw DescriptorError.crossDeviceBoundary(targetPath)
        }
        if (leafSt.st_flags & sfRestricted) != 0 {
            close(parentFD)
            throw DescriptorError.sipProtected(targetPath)
        }
        if let expectedIdentity, !expectedIdentity.matches(leafSt) {
            close(parentFD)
            throw DescriptorError.identityMismatch(targetPath)
        }
        return (parentFD, leafName, leafSt, parentSt)
    }

    /// Captures extended attributes of an entry without following symlinks.
    public static func captureXattrs(atPath path: String) -> [String: Data] {
        let listSize = listxattr(path, nil, 0, XATTR_NOFOLLOW)
        guard listSize > 0, listSize <= 65_536 else { return [:] }
        var nameBuf = [CChar](repeating: 0, count: listSize)
        let actual = listxattr(path, &nameBuf, listSize, XATTR_NOFOLLOW)
        guard actual > 0 else { return [:] }

        var result: [String: Data] = [:]
        var offset = 0
        while offset < actual {
            let name = nameBuf.withUnsafeBufferPointer { buf -> String in
                guard let base = buf.baseAddress else { return "" }
                return String(cString: base.advanced(by: offset))
            }
            offset += name.utf8.count + 1
            guard !name.isEmpty else { continue }
            let valSize = getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)
            guard valSize >= 0, valSize <= 65_536 else { continue }
            var valBuf = [UInt8](repeating: 0, count: valSize)
            if valSize == 0 || getxattr(path, name, &valBuf, valSize, 0, XATTR_NOFOLLOW) == valSize {
                result[name] = Data(valBuf)
            }
        }
        return result
    }

    public static func captureMetadata(leafStat: stat, fullPath: String) -> CapturedFileMetadata {
        CapturedFileMetadata(
            device: Int64(leafStat.st_dev),
            inode: UInt64(leafStat.st_ino),
            uid: leafStat.st_uid,
            gid: leafStat.st_gid,
            mode: UInt16(leafStat.st_mode & 0o7777),
            flags: leafStat.st_flags,
            isDirectory: (leafStat.st_mode & S_IFMT) == S_IFDIR,
            xattrs: captureXattrs(atPath: fullPath)
        )
    }

    /// Clears user-level immutable/append flags (NEVER SIP `SF_RESTRICTED`) on a descriptor-opened entry.
    private static func clearUserImmutableIfNeeded(parentFD: Int32, name: String, st: stat) {
        guard (st.st_flags & userImmutableMask) != 0, (st.st_flags & sfRestricted) == 0 else { return }
        let fd = openat(parentFD, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return }
        defer { close(fd) }
        _ = fchflags(fd, st.st_flags & ~userImmutableMask)
    }

    /// Moves a verified entry into an already-open quarantine directory descriptor via `renameat`.
    /// Never falls back to `FileManager` or shell commands.
    public static func renameIntoQuarantine(
        sourcePath: String,
        quarantineBatchFD: Int32,
        quarantineItemName: String,
        expectedIdentity: TargetFileIdentity? = nil
    ) throws -> CapturedFileMetadata {
        let verified = try openVerifiedParent(for: sourcePath, expectedIdentity: expectedIdentity)
        defer { close(verified.parentFD) }

        // Ensure no collision inside the quarantine batch directory.
        var existingDest = stat()
        if fstatat(quarantineBatchFD, quarantineItemName, &existingDest, AT_SYMLINK_NOFOLLOW) == 0 {
            throw DescriptorError.destinationExists(quarantineItemName)
        }

        let canonical = canonicalizeSystemRootPrefix(sourcePath)
        let metadata = captureMetadata(leafStat: verified.leafStat, fullPath: canonical)

        clearUserImmutableIfNeeded(parentFD: verified.parentFD, name: verified.leafName, st: verified.leafStat)

        if renameat(verified.parentFD, verified.leafName, quarantineBatchFD, quarantineItemName) != 0 {
            let err = errno
            throw DescriptorError.posixError(operation: "renameat", path: sourcePath, errno: err)
        }
        return metadata
    }

    /// Restores a quarantined item back to `originalPath` using verified parent descriptors.
    /// Refuses if ANY parent is a symlink or if ANY object already exists at `originalPath`.
    public static func restoreFromQuarantine(
        quarantineBatchFD: Int32,
        quarantineItemName: String,
        originalPath: String,
        metadata: CapturedFileMetadata,
        restoreOwnership: Bool
    ) throws {
        var qStat = stat()
        guard fstatat(quarantineBatchFD, quarantineItemName, &qStat, AT_SYMLINK_NOFOLLOW) == 0 else {
            throw DescriptorError.notFound(quarantineItemName)
        }

        let components = try strictPathComponents(originalPath)
        guard let leafName = components.last else {
            throw DescriptorError.invalidPath(originalPath)
        }
        let parentPath = components.count == 1 ? "/" : "/" + components.dropLast().joined(separator: "/")
        let destParentFD = try openDirectoryNoFollow(path: parentPath)
        defer { close(destParentFD) }

        var collisionStat = stat()
        if fstatat(destParentFD, leafName, &collisionStat, AT_SYMLINK_NOFOLLOW) == 0 {
            throw DescriptorError.destinationExists(originalPath)
        }

        if renameat(quarantineBatchFD, quarantineItemName, destParentFD, leafName) != 0 {
            let err = errno
            throw DescriptorError.posixError(operation: "renameat(restore)", path: originalPath, errno: err)
        }

        // Restore POSIX permissions, ownership (when running as root), xattrs, and flags without following symlinks.
        let isSymlink = (qStat.st_mode & S_IFMT) == S_IFLNK
        if restoreOwnership {
            _ = fchownat(destParentFD, leafName, metadata.uid, metadata.gid, AT_SYMLINK_NOFOLLOW)
        }
        if !isSymlink {
            _ = fchmodat(destParentFD, leafName, mode_t(metadata.mode), AT_SYMLINK_NOFOLLOW)
        }
        let canonical = canonicalizeSystemRootPrefix(originalPath)
        for (key, value) in metadata.xattrs {
            _ = value.withUnsafeBytes { buf in
                setxattr(canonical, key, buf.baseAddress, value.count, 0, XATTR_NOFOLLOW)
            }
        }
        if !isSymlink && (metadata.flags & ~sfRestricted) != 0 {
            let restoredFD = openat(destParentFD, leafName, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
            if restoredFD >= 0 {
                _ = fchflags(restoredFD, metadata.flags & ~sfRestricted)
                close(restoredFD)
            }
        }
    }

    /// Recursively removes a verified entry using strictly `openat(..., O_NOFOLLOW)` + `unlinkat`.
    /// Never follows symlinks, never crosses mount/volume boundaries (`st_dev`), never spawns `/bin/rm`.
    public static func removeVerifiedTree(at targetPath: String, expectedIdentity: TargetFileIdentity? = nil) throws {
        let verified = try openVerifiedParent(for: targetPath, expectedIdentity: expectedIdentity)
        defer { close(verified.parentFD) }

        try removeEntry(
            parentFD: verified.parentFD,
            name: verified.leafName,
            expectedDevice: verified.parentStat.st_dev,
            displayPath: targetPath
        )
    }

    /// Removes a named entry directly inside an already-open directory descriptor (used for quarantine purge).
    public static func removeEntry(
        parentFD: Int32,
        name: String,
        expectedDevice: dev_t,
        displayPath: String
    ) throws {
        var st = stat()
        guard fstatat(parentFD, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return }
            throw DescriptorError.posixError(operation: "fstatat", path: displayPath, errno: errno)
        }
        if st.st_dev != expectedDevice {
            throw DescriptorError.crossDeviceBoundary(displayPath)
        }
        if (st.st_flags & sfRestricted) != 0 {
            throw DescriptorError.sipProtected(displayPath)
        }

        clearUserImmutableIfNeeded(parentFD: parentFD, name: name, st: st)

        let kind = st.st_mode & S_IFMT
        if kind != S_IFDIR {
            if unlinkat(parentFD, name, 0) != 0 && errno != ENOENT {
                throw DescriptorError.posixError(operation: "unlinkat", path: displayPath, errno: errno)
            }
            return
        }

        // Ensure directory is readable/writable by owner before descending
        if (st.st_mode & 0o700) != 0o700 {
            _ = fchmodat(parentFD, name, mode_t(st.st_mode | 0o700), AT_SYMLINK_NOFOLLOW)
        }

        let dirFD = openat(parentFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard dirFD >= 0 else {
            let err = errno
            if err == ELOOP { throw DescriptorError.symlinkEncountered(displayPath) }
            throw DescriptorError.posixError(operation: "openat(dir)", path: displayPath, errno: err)
        }

        // Verify fstat of opened directory matches expected device
        var openDirStat = stat()
        guard fstat(dirFD, &openDirStat) == 0 else {
            let err = errno
            close(dirFD)
            throw DescriptorError.posixError(operation: "fstat(dir)", path: displayPath, errno: err)
        }
        if openDirStat.st_dev != expectedDevice {
            close(dirFD)
            throw DescriptorError.crossDeviceBoundary(displayPath)
        }

        // `fdopendir` takes ownership of `dirFD` (closed by `closedir`).
        guard let dirStream = fdopendir(dirFD) else {
            let err = errno
            close(dirFD)
            throw DescriptorError.posixError(operation: "fdopendir", path: displayPath, errno: err)
        }
        var childNames: [String] = []
        while let ent = readdir(dirStream) {
            let childName = withUnsafePointer(to: &ent.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) {
                    String(cString: $0)
                }
            }
            if childName == "." || childName == ".." { continue }
            childNames.append(childName)
        }
        // Keep a dup of dirFD before closedir so we can unlink children by descriptor!
        let workFD = dup(dirFD)
        closedir(dirStream)
        guard workFD >= 0 else {
            throw DescriptorError.posixError(operation: "dup", path: displayPath, errno: errno)
        }
        defer { close(workFD) }

        for child in childNames {
            try removeEntry(
                parentFD: workFD,
                name: child,
                expectedDevice: expectedDevice,
                displayPath: "\(displayPath)/\(child)"
            )
        }

        if unlinkat(parentFD, name, AT_REMOVEDIR) != 0 && errno != ENOENT {
            throw DescriptorError.posixError(operation: "unlinkat(AT_REMOVEDIR)", path: displayPath, errno: errno)
        }
    }

    /// Atomically writes `data` to `filename` inside an already-open verified directory descriptor `dirFD`
    /// using `O_CREAT | O_EXCL | O_NOFOLLOW` + `fsync` + `renameat`. Never follows symlinks.
    public static func writeAtomic(
        data: Data,
        filename: String,
        inDirectoryFD dirFD: Int32,
        mode: mode_t = 0o644
    ) throws {
        guard !filename.isEmpty, !filename.contains("/"), filename != ".", filename != ".." else {
            throw DescriptorError.invalidPath(filename)
        }
        let tempName = ".\(filename).tmp.\(UUID().uuidString)"
        let fd = openat(dirFD, tempName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode)
        guard fd >= 0 else {
            throw DescriptorError.posixError(operation: "openat(writeAtomic)", path: filename, errno: errno)
        }

        var writeErr: Int32 = 0
        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var remaining = rawBuf.count
            var offset = 0
            while remaining > 0 {
                let n = write(fd, base.advanced(by: offset), remaining)
                if n > 0 {
                    offset += n
                    remaining -= n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    writeErr = errno
                    break
                }
            }
        }
        if writeErr == 0 {
            _ = fchmod(fd, mode)
            _ = fsync(fd)
        }
        close(fd)

        if writeErr != 0 {
            _ = unlinkat(dirFD, tempName, 0)
            throw DescriptorError.posixError(operation: "write", path: filename, errno: writeErr)
        }

        if renameat(dirFD, tempName, dirFD, filename) != 0 {
            let err = errno
            _ = unlinkat(dirFD, tempName, 0)
            throw DescriptorError.posixError(operation: "renameat(writeAtomic)", path: filename, errno: err)
        }
        _ = fsync(dirFD)
    }
}
