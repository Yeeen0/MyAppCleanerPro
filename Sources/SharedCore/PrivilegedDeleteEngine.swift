import Foundation
import CryptoKit
import Darwin

/// Strict allowlist of privileged file operations supported by `macguard-smc`.
public enum PrivilegedOperationKind: String, Codable, Equatable, Sendable {
    case quarantine
    case permanentDelete
    case restoreQuarantine
    case purgeQuarantine
}

/// Versioned privileged operation manifest.
/// Caller-supplied `uid`, `gid`, and `trashDir` are intentionally absent: the helper resolves session
/// identity and quarantine paths itself.
public struct PrivilegedManifest: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 2

    public let schemaVersion: Int
    public let operation: PrivilegedOperationKind
    public let paths: [String]
    public let batchID: UUID?
    public let summary: String
    public let quitRunningApps: Bool
    /// Optional per-path `(dev, ino, type, volumeUUID)` identities captured at preview (`#08`).
    public let expectedIdentities: [String: TargetFileIdentity]?

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        operation: PrivilegedOperationKind,
        paths: [String] = [],
        batchID: UUID? = nil,
        summary: String = "",
        quitRunningApps: Bool = true,
        expectedIdentities: [String: TargetFileIdentity]? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.operation = operation
        self.paths = paths
        self.batchID = batchID
        self.summary = summary
        self.quitRunningApps = quitRunningApps
        self.expectedIdentities = expectedIdentities
    }

    public static func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// Active macOS console user resolved strictly on the helper side (never trusted from JSON/CLI).
public struct SessionUser: Equatable, Sendable {
    public let uid: UInt32
    public let gid: UInt32
    public let username: String
    public let homePath: String

    public init(uid: UInt32, gid: UInt32, username: String, homePath: String) {
        self.uid = uid
        self.gid = gid
        self.username = username
        self.homePath = homePath
    }
}

public enum SessionUserError: Error, Equatable, Sendable {
    case noInteractiveConsoleUser
    case ambiguousSession
    case invalidUserRecord
    case insecureHomeDirectory(String)

    public var localizedDescription: String {
        switch self {
        case .noInteractiveConsoleUser:
            return "Не удалось определить активный пользовательский сеанс macOS (нет владельца /dev/console)."
        case .ambiguousSession:
            return "Неоднозначный пользовательский сеанс (Fast User Switching / SSH): операция отклонена."
        case .invalidUserRecord:
            return "Не удалось получить UID/GID/home пользователя через getpwuid."
        case .insecureHomeDirectory(let p):
            return "Домашний каталог пользователя не прошёл проверку безопасности: \(p)"
        }
    }
}

public enum SessionUserResolver {
    /// Resolves the active interactive console user from `/dev/console` + `getpwuid`.
    /// Refuses root (`uid == 0`), missing sessions, or symlinked/mismatched home directories.
    public static func resolveActiveConsoleUser() throws -> SessionUser {
        var consoleSt = stat()
        guard stat("/dev/console", &consoleSt) == 0 else {
            throw SessionUserError.noInteractiveConsoleUser
        }
        let uid = consoleSt.st_uid
        guard uid > 0 else {
            throw SessionUserError.noInteractiveConsoleUser
        }
        guard let pw = getpwuid(uid) else {
            throw SessionUserError.invalidUserRecord
        }
        let gid = pw.pointee.pw_gid
        let username = String(cString: pw.pointee.pw_name)
        let homePath = String(cString: pw.pointee.pw_dir)
        guard homePath.hasPrefix("/Users/"), !homePath.contains("..") else {
            throw SessionUserError.insecureHomeDirectory(homePath)
        }

        // Verify home directory exists, is a real directory without symlinks, and is owned by `uid`.
        let homeFD: Int32
        do {
            homeFD = try DescriptorFileOps.openDirectoryNoFollow(path: homePath)
        } catch {
            throw SessionUserError.insecureHomeDirectory(homePath)
        }
        defer { close(homeFD) }
        var homeSt = stat()
        guard fstat(homeFD, &homeSt) == 0,
              (homeSt.st_mode & S_IFMT) == S_IFDIR,
              homeSt.st_uid == uid else {
            throw SessionUserError.insecureHomeDirectory(homePath)
        }

        return SessionUser(uid: uid, gid: gid, username: username, homePath: homePath)
    }
}

// MARK: - Single-Open Manifest Validation

public enum ManifestValidationError: Error, Equatable, Sendable {
    case invalidPath(String)
    case invalidSHA256Format
    case symlinkRejected(String)
    case notRegularFile
    case invalidOwner(expected: UInt32, actual: UInt32)
    case insecurePermissions(UInt16)
    case hardLinkCountInvalid(UInt16)
    case emptyOrOversized(Int64)
    case sha256Mismatch
    case invalidJSON(String)
    case unsupportedSchemaVersion(Int)
    case ioError(Int32)

    public var localizedDescription: String {
        switch self {
        case .invalidPath(let p): return "Недопустимый путь манифеста: \(p)"
        case .invalidSHA256Format: return "Некорректный формат SHA-256 манифеста."
        case .symlinkRejected(let p): return "Отклонён симлинк на пути манифеста: \(p)"
        case .notRegularFile: return "Манифест не является обычным файлом."
        case .invalidOwner(let e, let a): return "Неверный владелец манифеста (ожидался UID \(e), получен \(a))."
        case .insecurePermissions(let m): return String(format: "Небезопасные права манифеста (0%o).", m)
        case .hardLinkCountInvalid(let n): return "Недопустимое число жёстких ссылок манифеста (st_nlink=\(n))."
        case .emptyOrOversized(let sz): return "Недопустимый размер манифеста (\(sz) байт)."
        case .sha256Mismatch: return "Контрольная сумма SHA-256 манифеста не совпадает (возможна подмена)."
        case .invalidJSON(let m): return "Некорректный JSON манифеста: \(m)"
        case .unsupportedSchemaVersion(let v): return "Неподдерживаемая версия манифеста: \(v)"
        case .ioError(let e): return "Ошибка чтения манифеста (errno=\(e))."
        }
    }
}

public enum ManifestLoader {
    public static let defaultMaxBytes: Int64 = 2 * 1024 * 1024 // 2 MiB

    /// Opens the manifest **exactly once** via `O_NOFOLLOW`, validates parent directories, `fstat`
    /// (`S_ISREG`, owner, permissions, `st_nlink == 1`, size cap), reads the entire file into memory,
    /// verifies SHA-256 on that buffer, and decodes JSON strictly from that buffer.
    public static func loadAndVerify(
        path: String,
        expectedSHA256: String,
        expectedOwnerUID: UInt32,
        maxBytes: Int64 = defaultMaxBytes
    ) throws -> PrivilegedManifest {
        let normalizedHash = expectedSHA256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard normalizedHash.count == 64,
              normalizedHash.unicodeScalars.allSatisfy({
                  ($0.value >= 48 && $0.value <= 57) || ($0.value >= 97 && $0.value <= 102)
              }) else {
            throw ManifestValidationError.invalidSHA256Format
        }

        let components: [String]
        do {
            components = try DescriptorFileOps.strictPathComponents(path)
        } catch {
            throw ManifestValidationError.invalidPath(path)
        }
        guard let leafName = components.last, components.count >= 1 else {
            throw ManifestValidationError.invalidPath(path)
        }
        let parentPath = components.count == 1 ? "/" : "/" + components.dropLast().joined(separator: "/")

        let parentFD: Int32
        do {
            parentFD = try DescriptorFileOps.openDirectoryNoFollow(path: parentPath)
        } catch DescriptorError.symlinkEncountered(let sym) {
            throw ManifestValidationError.symlinkRejected(sym)
        } catch DescriptorError.posixError(_, _, let err) {
            throw ManifestValidationError.ioError(err)
        } catch {
            throw ManifestValidationError.invalidPath(path)
        }
        defer { close(parentFD) }

        let fd = openat(parentFD, leafName, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        if fd < 0 {
            let err = errno
            if err == ELOOP { throw ManifestValidationError.symlinkRejected(path) }
            throw ManifestValidationError.ioError(err)
        }
        defer { close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0 else {
            throw ManifestValidationError.ioError(errno)
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            throw ManifestValidationError.notRegularFile
        }
        guard st.st_uid == expectedOwnerUID else {
            throw ManifestValidationError.invalidOwner(expected: expectedOwnerUID, actual: st.st_uid)
        }
        if (st.st_mode & (S_IWGRP | S_IWOTH)) != 0 {
            throw ManifestValidationError.insecurePermissions(UInt16(st.st_mode & 0o7777))
        }
        guard st.st_nlink == 1 else {
            throw ManifestValidationError.hardLinkCountInvalid(st.st_nlink)
        }
        guard st.st_size > 0 && st.st_size <= maxBytes else {
            throw ManifestValidationError.emptyOrOversized(st.st_size)
        }

        // Read strictly from the already-validated file descriptor into memory.
        var data = Data()
        data.reserveCapacity(Int(min(st.st_size, maxBytes)))
        var chunk = [UInt8](repeating: 0, count: 65_536)
        while true {
            let n = read(fd, &chunk, chunk.count)
            if n > 0 {
                data.append(contentsOf: chunk[0..<n])
                if Int64(data.count) > maxBytes {
                    throw ManifestValidationError.emptyOrOversized(Int64(data.count))
                }
            } else if n < 0 && errno == EINTR {
                continue
            } else if n < 0 {
                throw ManifestValidationError.ioError(errno)
            } else {
                break
            }
        }

        let actualHash = PrivilegedManifest.sha256Hex(of: data)
        guard actualHash == normalizedHash else {
            throw ManifestValidationError.sha256Mismatch
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifest: PrivilegedManifest
        do {
            manifest = try decoder.decode(PrivilegedManifest.self, from: data)
        } catch {
            throw ManifestValidationError.invalidJSON(error.localizedDescription)
        }
        guard manifest.schemaVersion == PrivilegedManifest.currentSchemaVersion else {
            throw ManifestValidationError.unsupportedSchemaVersion(manifest.schemaVersion)
        }
        return manifest
    }
}

// MARK: - Strict Source & Destination Path Allowlist Policy

public enum PrivilegedPolicyError: Error, Equatable, Sendable {
    case invalidPath(String)
    case forbiddenSystemPath(String)
    case outsideAllowlist(String)
    case crossUserAccessDenied(String)

    public var localizedDescription: String {
        switch self {
        case .invalidPath(let p): return "Недопустимый путь: \(p)"
        case .forbiddenSystemPath(let p): return "Удаление запрещено политикой безопасности: \(p)"
        case .outsideAllowlist(let p): return "Путь вне разрешённого списка операций root-хелпера: \(p)"
        case .crossUserAccessDenied(let p): return "Доступ к файлам другого пользователя запрещён: \(p)"
        }
    }
}

public struct PrivilegedPathPolicy: Sendable {
    public let userHome: String
    public let quarantineRoot: String
    /// Used exclusively in isolated unit tests to allow sandboxed temp roots.
    public let testAllowedRoots: [String]

    public init(
        userHome: String,
        quarantineRoot: String = AppPaths.quarantineDir,
        testAllowedRoots: [String] = []
    ) {
        self.userHome = DescriptorFileOps.canonicalizeSystemRootPrefix(userHome)
        self.quarantineRoot = DescriptorFileOps.canonicalizeSystemRootPrefix(quarantineRoot)
        self.testAllowedRoots = testAllowedRoots.map(DescriptorFileOps.canonicalizeSystemRootPrefix)
    }

    private static let forbiddenSubtrees: [String] = [
        "/System",
        "/usr",
        "/bin",
        "/sbin",
        "/dev",
        "/etc",
        "/private/etc",
        "/Library/Apple",
        "/Library/LaunchDaemons",
        "/Library/PrivilegedHelperTools",
        "/Library/Extensions",
        "/Library/Frameworks",
        AppPaths.supportDir
    ]

    private static let allowedSystemLibraryChildrenRoots: [String] = [
        "/Library/Application Support",
        "/Library/Caches",
        "/Library/Logs",
        "/Library/Preferences",
        "/Library/PreferencePanes",
        "/Library/QuickLook",
        "/Library/Spotlight",
        "/Library/Screen Savers",
        "/Library/Internet Plug-Ins",
        "/Library/Contextual Menu Items",
        "/Library/Services",
        "/Library/Audio/Plug-Ins/Components",
        "/Library/Widgets"
    ]

    /// Validates whether `rawPath` is allowed as a SOURCE for `quarantine` or `permanentDelete`.
    public func validateSourcePath(_ rawPath: String) throws -> String {
        let components: [String]
        do {
            components = try DescriptorFileOps.strictPathComponents(rawPath)
        } catch {
            throw PrivilegedPolicyError.invalidPath(rawPath)
        }
        guard !components.isEmpty else {
            throw PrivilegedPolicyError.forbiddenSystemPath("/")
        }
        let canonical = "/" + components.joined(separator: "/")

        if VerdictEngine.isHardCriticalPath(canonical) || MetadataHelper.isSIPProtected(url: URL(fileURLWithPath: canonical)) {
            throw PrivilegedPolicyError.forbiddenSystemPath(canonical)
        }
        for forbidden in Self.forbiddenSubtrees {
            if canonical == forbidden || canonical.hasPrefix(forbidden + "/") {
                throw PrivilegedPolicyError.forbiddenSystemPath(canonical)
            }
        }
        if canonical == quarantineRoot || canonical.hasPrefix(quarantineRoot + "/") {
            throw PrivilegedPolicyError.forbiddenSystemPath(canonical)
        }

        // Cross-user isolation: under `/Users/*`, allow ONLY the active console user's own home or `/Users/Shared/*`.
        if canonical.hasPrefix("/Users/") {
            if canonical.hasPrefix("/Users/Shared/") {
                return canonical
            }
            if canonical.hasPrefix(userHome + "/") {
                return canonical
            }
            throw PrivilegedPolicyError.crossUserAccessDenied(canonical)
        }

        // Sandbox roots for unit tests
        for root in testAllowedRoots {
            if canonical.hasPrefix(root + "/") {
                return canonical
            }
        }

        // `/Applications/<child>` (already filtered against SIP, Safari, AppCleaner Pro)
        if canonical.hasPrefix("/Applications/") {
            return canonical
        }

        // `/Library/LaunchAgents/<non-apple, non-self .plist>`
        if canonical.hasPrefix("/Library/LaunchAgents/") {
            let name = components.last?.lowercased() ?? ""
            guard name.hasSuffix(".plist"),
                  !name.hasPrefix("com.apple."),
                  !name.hasPrefix("com.appcleanerpro.") else {
                throw PrivilegedPolicyError.forbiddenSystemPath(canonical)
            }
            return canonical
        }

        // Third-party `/Library/...` roots (blocking Apple/AppCleanerPro direct children)
        for libRoot in Self.allowedSystemLibraryChildrenRoots {
            if canonical.hasPrefix(libRoot + "/") {
                let rel = String(canonical.dropFirst(libRoot.count + 1))
                let firstSeg = rel.split(separator: "/").first.map(String.init)?.lowercased() ?? ""
                if firstSeg.isEmpty || firstSeg == "apple" || firstSeg == "appcleanerpro"
                    || firstSeg.hasPrefix("com.apple.") || firstSeg.hasPrefix("com.appcleanerpro.") {
                    throw PrivilegedPolicyError.forbiddenSystemPath(canonical)
                }
                return canonical
            }
        }

        // Third-party package receipts (`/private/var/db/receipts/<non-apple .bom/.plist>`)
        if canonical.hasPrefix("/private/var/db/receipts/") {
            let name = components.last?.lowercased() ?? ""
            guard (name.hasSuffix(".bom") || name.hasSuffix(".plist")),
                  !name.hasPrefix("com.apple."),
                  !name.hasPrefix("com.appcleanerpro.") else {
                throw PrivilegedPolicyError.forbiddenSystemPath(canonical)
            }
            return canonical
        }

        // Mounted external volumes (`/Volumes/<vol>/<child>`, never `/Volumes/<vol>` itself)
        if canonical.hasPrefix("/Volumes/"), components.count >= 3 {
            return canonical
        }

        throw PrivilegedPolicyError.outsideAllowlist(canonical)
    }
}

// MARK: - Secure Daemon Config & Binary Validation

public struct DaemonOwnerRecord: Codable, Equatable, Sendable {
    public let uid: UInt32
    public let gid: UInt32
    public let installedAt: Date

    public init(uid: UInt32, gid: UInt32, installedAt: Date = Date()) {
        self.uid = uid
        self.gid = gid
        self.installedAt = installedAt
    }
}

public enum ConfigSecurityError: Error, Equatable, Sendable {
    case symlinkRejected(String)
    case notRegularFile
    case invalidOwner(expected: UInt32, actual: UInt32)
    case insecurePermissions(UInt16)
    case hardLinkCountInvalid(UInt16)
    case oversizedOrEmpty(Int64)
    case invalidJSON(String)
    case outOfRange(String)
    case untrustedInstallSource(String)
    case invalidBinary(String)
    case ioError(Int32)
}

public enum ConfigSecurityValidator {
    public static let maxConfigBytes: Int64 = 16_384
    public static let maxHelperBinaryBytes: Int64 = 50 * 1024 * 1024

    /// Reads and strictly validates `battery-config.json` without following symlinks.
    /// Explicitly rejects world-writable (`0666`) or group-writable (`0664`) files, symlinks,
    /// hard links (`st_nlink > 1`), wrong owners, oversized JSON, or out-of-range values.
    public static func readValidatedBatteryConfig(
        path: String,
        authorizedOwnerUID: UInt32
    ) throws -> BatteryLimitConfig {
        let components: [String]
        do {
            components = try DescriptorFileOps.strictPathComponents(path)
        } catch {
            throw ConfigSecurityError.symlinkRejected(path)
        }
        guard let leafName = components.last, components.count >= 1 else {
            throw ConfigSecurityError.notRegularFile
        }
        let parentPath = components.count == 1 ? "/" : "/" + components.dropLast().joined(separator: "/")

        let parentFD: Int32
        do {
            parentFD = try DescriptorFileOps.openDirectoryNoFollow(path: parentPath)
        } catch DescriptorError.symlinkEncountered(let sym) {
            throw ConfigSecurityError.symlinkRejected(sym)
        } catch DescriptorError.posixError(_, _, let err) {
            throw ConfigSecurityError.ioError(err)
        } catch {
            throw ConfigSecurityError.ioError(ENOENT)
        }
        defer { close(parentFD) }

        var parentSt = stat()
        guard fstat(parentFD, &parentSt) == 0 else {
            throw ConfigSecurityError.ioError(errno)
        }
        if (parentSt.st_mode & (S_IWGRP | S_IWOTH)) != 0 {
            throw ConfigSecurityError.insecurePermissions(UInt16(parentSt.st_mode & 0o7777))
        }
        if parentSt.st_uid != 0 && parentSt.st_uid != authorizedOwnerUID {
            throw ConfigSecurityError.invalidOwner(expected: authorizedOwnerUID, actual: parentSt.st_uid)
        }

        let fd = openat(parentFD, leafName, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        if fd < 0 {
            let err = errno
            if err == ELOOP { throw ConfigSecurityError.symlinkRejected(path) }
            throw ConfigSecurityError.ioError(err)
        }
        defer { close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0 else { throw ConfigSecurityError.ioError(errno) }
        guard (st.st_mode & S_IFMT) == S_IFREG else { throw ConfigSecurityError.notRegularFile }
        guard st.st_uid == 0 || st.st_uid == authorizedOwnerUID else {
            throw ConfigSecurityError.invalidOwner(expected: authorizedOwnerUID, actual: st.st_uid)
        }
        if (st.st_mode & (S_IWGRP | S_IWOTH)) != 0 {
            throw ConfigSecurityError.insecurePermissions(UInt16(st.st_mode & 0o7777))
        }
        guard st.st_nlink == 1 else {
            throw ConfigSecurityError.hardLinkCountInvalid(st.st_nlink)
        }
        guard st.st_size > 0 && st.st_size <= maxConfigBytes else {
            throw ConfigSecurityError.oversizedOrEmpty(st.st_size)
        }

        var data = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = read(fd, &buf, buf.count)
            if n > 0 {
                data.append(contentsOf: buf[0..<n])
                if Int64(data.count) > maxConfigBytes {
                    throw ConfigSecurityError.oversizedOrEmpty(Int64(data.count))
                }
            } else if n < 0 && errno == EINTR {
                continue
            } else if n < 0 {
                throw ConfigSecurityError.ioError(errno)
            } else {
                break
            }
        }

        // Strict schema & range check on raw JSON before decoding
        guard let rawObj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ConfigSecurityError.invalidJSON("Корневой объект должен быть JSON-словарём.")
        }
        if let limit = rawObj["limitPercent"] as? Int, !(50...100).contains(limit) {
            throw ConfigSecurityError.outOfRange("limitPercent=\(limit) вне диапазона 50...100")
        }
        if let hyst = rawObj["hysteresisPercent"] as? Int, !(1...10).contains(hyst) {
            throw ConfigSecurityError.outOfRange("hysteresisPercent=\(hyst) вне диапазона 1...10")
        }
        if let heat = rawObj["heatLimitCelsius"] as? Double,
           (!heat.isFinite || !BatteryLimitConfig.heatLimitRange.contains(heat)) {
            throw ConfigSecurityError.outOfRange("heatLimitCelsius=\(heat) вне диапазона 35...42")
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(BatteryLimitConfig.self, from: data).clamped()
        } catch {
            throw ConfigSecurityError.invalidJSON(error.localizedDescription)
        }
    }

    /// Validates a `--source` helper binary for `install-daemon` without relying on fragile ad-hoc `cdhash`.
    /// Opens the file once with `O_NOFOLLOW`, validates path location, owner, non-world/group-writable permissions,
    /// `st_nlink == 1`, size limit, and valid Mach-O header, returning the exact in-memory bytes to install.
    public static func loadValidatedHelperBinary(
        sourcePath: String,
        authorizedOwnerUID: UInt32,
        trustedPrefixes: [String]
    ) throws -> Data {
        let components: [String]
        do {
            components = try DescriptorFileOps.strictPathComponents(sourcePath)
        } catch {
            throw ConfigSecurityError.untrustedInstallSource(sourcePath)
        }
        let canonical = "/" + components.joined(separator: "/")
        let normalizedPrefixes = trustedPrefixes.map(DescriptorFileOps.canonicalizeSystemRootPrefix)
        let isInTrustedPrefix = normalizedPrefixes.contains { prefix in
            canonical == prefix || canonical.hasPrefix(prefix + "/")
        }
        guard isInTrustedPrefix else {
            throw ConfigSecurityError.untrustedInstallSource(canonical)
        }
        guard let leafName = components.last else {
            throw ConfigSecurityError.untrustedInstallSource(canonical)
        }
        let parentPath = components.count == 1 ? "/" : "/" + components.dropLast().joined(separator: "/")
        let parentFD: Int32
        do {
            parentFD = try DescriptorFileOps.openDirectoryNoFollow(path: parentPath)
        } catch DescriptorError.symlinkEncountered(let sym) {
            throw ConfigSecurityError.symlinkRejected(sym)
        } catch {
            throw ConfigSecurityError.untrustedInstallSource(canonical)
        }
        defer { close(parentFD) }

        let fd = openat(parentFD, leafName, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        if fd < 0 {
            if errno == ELOOP { throw ConfigSecurityError.symlinkRejected(canonical) }
            throw ConfigSecurityError.ioError(errno)
        }
        defer { close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0 else { throw ConfigSecurityError.ioError(errno) }
        guard (st.st_mode & S_IFMT) == S_IFREG else { throw ConfigSecurityError.notRegularFile }
        guard st.st_uid == 0 || st.st_uid == authorizedOwnerUID else {
            throw ConfigSecurityError.invalidOwner(expected: authorizedOwnerUID, actual: st.st_uid)
        }
        if (st.st_mode & (S_IWGRP | S_IWOTH)) != 0 {
            throw ConfigSecurityError.insecurePermissions(UInt16(st.st_mode & 0o7777))
        }
        guard st.st_nlink == 1 else {
            throw ConfigSecurityError.hardLinkCountInvalid(st.st_nlink)
        }
        guard st.st_size >= 4096 && st.st_size <= maxHelperBinaryBytes else {
            throw ConfigSecurityError.oversizedOrEmpty(st.st_size)
        }

        var data = Data()
        data.reserveCapacity(Int(st.st_size))
        var buf = [UInt8](repeating: 0, count: 65_536)
        while true {
            let n = read(fd, &buf, buf.count)
            if n > 0 {
                data.append(contentsOf: buf[0..<n])
                if Int64(data.count) > maxHelperBinaryBytes {
                    throw ConfigSecurityError.oversizedOrEmpty(Int64(data.count))
                }
            } else if n < 0 && errno == EINTR {
                continue
            } else if n < 0 {
                throw ConfigSecurityError.ioError(errno)
            } else {
                break
            }
        }

        let slices = MachOInspector.slices(header: Data(data.prefix(4096)), fileSize: Int64(data.count))
        guard !slices.isEmpty else {
            throw ConfigSecurityError.invalidBinary("Файл не является корректным Mach-O бинарником.")
        }
        return data
    }
}

// MARK: - Core Privileged Delete & Quarantine Engine

/// Pure, testable execution engine used by `macguard-smc` and covered by isolated Sandbox tests.
public enum PrivilegedDeleteEngine {
    public struct Context: Sendable {
        public let sessionUser: SessionUser
        public let quarantineRoot: String
        public let runDir: String
        public let ownerUIDForQuarantine: UInt32
        public let restoreOwnership: Bool
        public let policy: PrivilegedPathPolicy
        public let runID: UUID?
        public let cancelFilePath: String?

        public init(
            sessionUser: SessionUser,
            quarantineRoot: String = AppPaths.quarantineDir,
            runDir: String = AppPaths.runDir,
            ownerUIDForQuarantine: UInt32 = 0,
            restoreOwnership: Bool = true,
            policy: PrivilegedPathPolicy? = nil,
            runID: UUID? = nil,
            cancelFilePath: String? = nil
        ) {
            self.sessionUser = sessionUser
            self.quarantineRoot = quarantineRoot
            self.runDir = runDir
            self.ownerUIDForQuarantine = ownerUIDForQuarantine
            self.restoreOwnership = restoreOwnership
            self.policy = policy ?? PrivilegedPathPolicy(userHome: sessionUser.homePath, quarantineRoot: quarantineRoot)
            self.runID = runID
            self.cancelFilePath = cancelFilePath
        }
    }

    /// Checks a caller-provided cancel file strictly read-only with `O_NOFOLLOW` + owner check.
    /// NEVER writes or chmods the cancel file.
    public static func isCancelled(cancelFilePath: String?, expectedOwnerUID: UInt32) -> Bool {
        guard let cancelFilePath, !cancelFilePath.isEmpty else { return false }
        let canonical = DescriptorFileOps.canonicalizeSystemRootPrefix(cancelFilePath)
        let fd = open(canonical, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFREG && st.st_uid == expectedOwnerUID
    }

    /// Writes progress ONLY into the root-owned private `runDir` (`0711`) with a `0600` session-user-owned
    /// UUID filename so no other local user can list or read filenames (`#14`).
    public static func writeProgress(_ progress: PrivilegedDeleteProgress, context: Context) {
        guard let runID = context.runID else { return }
        guard let dirFD = try? DescriptorFileOps.ensureSecureDirectory(
            path: context.runDir,
            expectedOwnerUID: context.ownerUIDForQuarantine,
            mode: 0o711,
            requireStrictOwnerOnFinal: true
        ) else { return }
        defer { close(dirFD) }
        _ = fchmod(dirFD, 0o711)
        guard let data = try? JSONEncoder().encode(progress) else { return }
        let filename = "progress-\(runID.uuidString).json"
        if (try? DescriptorFileOps.writeAtomic(data: data, filename: filename, inDirectoryFD: dirFD, mode: 0o600)) != nil {
            if geteuid() == 0 {
                _ = fchownat(dirFD, filename, context.sessionUser.uid, 0, AT_SYMLINK_NOFOLLOW)
            }
            _ = fchmodat(dirFD, filename, 0o600, AT_SYMLINK_NOFOLLOW)
        }
    }

    public static func execute(
        manifest: PrivilegedManifest,
        context: Context,
        beforeEachItem: ((Int, String) -> Void)? = nil
    ) -> PrivilegedDeleteResponse {
        switch manifest.operation {
        case .quarantine:
            return executeQuarantine(manifest: manifest, context: context, beforeEachItem: beforeEachItem)
        case .permanentDelete:
            return executePermanentDelete(manifest: manifest, context: context, beforeEachItem: beforeEachItem)
        case .restoreQuarantine:
            return executeRestoreQuarantine(manifest: manifest, context: context)
        case .purgeQuarantine:
            return executePurgeQuarantine(manifest: manifest, context: context)
        }
    }

    private static func deduplicate(_ paths: [String]) -> [String] {
        let sorted = paths.sorted { $0.count < $1.count }
        var kept: [String] = []
        for p in sorted {
            let std = DescriptorFileOps.canonicalizeSystemRootPrefix(p)
            if !kept.contains(where: { std == $0 || std.hasPrefix($0 + "/") }) {
                kept.append(std)
            }
        }
        return kept
    }

    private static func executeQuarantine(
        manifest: PrivilegedManifest,
        context: Context,
        beforeEachItem: ((Int, String) -> Void)?
    ) -> PrivilegedDeleteResponse {
        do {
            return try RootQuarantineStore.withExclusiveLock(
                quarantineRoot: context.quarantineRoot,
                expectedOwnerUID: context.ownerUIDForQuarantine
            ) {
                executeQuarantineLocked(manifest: manifest, context: context, beforeEachItem: beforeEachItem)
            }
        } catch {
            return PrivilegedDeleteResponse(
                results: [],
                fatalError: "Не удалось заблокировать системный карантин: \(error.localizedDescription)"
            )
        }
    }

    private static func executeQuarantineLocked(
        manifest: PrivilegedManifest,
        context: Context,
        beforeEachItem: ((Int, String) -> Void)?
    ) -> PrivilegedDeleteResponse {
        var journal: RootQuarantineJournal
        switch RootQuarantineStore.load(quarantineRoot: context.quarantineRoot) {
        case .empty:
            journal = RootQuarantineJournal()
        case .loaded(let existing):
            journal = existing
        case .corrupted(let reason):
            return PrivilegedDeleteResponse(results: [], fatalError: "Журнал карантина повреждён: \(reason)")
        }

        let batchID = manifest.batchID ?? UUID()
        let batchDirPath = (context.quarantineRoot as NSString).appendingPathComponent(batchID.uuidString)

        let quarantineRootFD: Int32
        let batchFD: Int32
        do {
            quarantineRootFD = try DescriptorFileOps.ensureSecureDirectory(
                path: context.quarantineRoot,
                expectedOwnerUID: context.ownerUIDForQuarantine,
                mode: 0o700,
                requireStrictOwnerOnFinal: true
            )
            batchFD = try DescriptorFileOps.ensureSecureDirectory(
                path: batchDirPath,
                expectedOwnerUID: context.ownerUIDForQuarantine,
                mode: 0o700,
                requireStrictOwnerOnFinal: true
            )
        } catch {
            return PrivilegedDeleteResponse(results: [], fatalError: "Не удалось подготовить защищённый карантин: \(error.localizedDescription)")
        }
        defer {
            close(batchFD)
            close(quarantineRootFD)
        }

        let paths = deduplicate(manifest.paths)
        let totalCount = max(1, paths.count)
        var results: [PrivilegedDeleteItemResult] = []
        var quarantinedItems: [QuarantineItemRecord] = []
        var completedBytes: Int64 = 0
        var batchCommittedToJournal = false
        let batchSummary = manifest.summary.isEmpty
            ? "Системный карантин"
            : manifest.summary

        writeProgress(PrivilegedDeleteProgress(
            currentIndex: 0, totalCount: paths.count, currentItemName: "Подготовка карантина...",
            phase: "Перемещение в системный карантин...", completedBytes: 0, totalBytes: 0, fraction: 0.02
        ), context: context)

        for (idx, rawPath) in paths.enumerated() {
            beforeEachItem?(idx, rawPath)
            if isCancelled(cancelFilePath: context.cancelFilePath, expectedOwnerUID: context.sessionUser.uid) {
                if !batchCommittedToJournal {
                    _ = unlinkat(quarantineRootFD, batchID.uuidString, AT_REMOVEDIR)
                }
                return PrivilegedDeleteResponse(
                    results: results,
                    fatalError: "Операция остановлена пользователем (\(idx)/\(paths.count)).",
                    quarantineBatchID: batchCommittedToJournal ? batchID : nil
                )
            }

            let validatedPath: String
            do {
                validatedPath = try context.policy.validateSourcePath(rawPath)
            } catch let err as PrivilegedPolicyError {
                results.append(PrivilegedDeleteItemResult(originalPath: rawPath, trashedPath: nil, success: false, error: err.localizedDescription, sizeBytes: 0, outcome: .failed))
                continue
            } catch {
                results.append(PrivilegedDeleteItemResult(originalPath: rawPath, trashedPath: nil, success: false, error: error.localizedDescription, sizeBytes: 0, outcome: .failed))
                continue
            }

            let url = URL(fileURLWithPath: validatedPath)
            let name = url.lastPathComponent
            let size = MetadataHelper.entryExists(atPath: validatedPath)
                ? MetadataHelper.fastDirectorySizeIncludingHidden(at: url)
                : 0

            writeProgress(PrivilegedDeleteProgress(
                currentIndex: idx + 1, totalCount: paths.count, currentItemName: name,
                phase: "Карантин \(idx + 1)/\(paths.count)...", completedBytes: completedBytes, totalBytes: 0,
                fraction: Double(idx) / Double(totalCount)
            ), context: context)

            if manifest.quitRunningApps && isAppProcessRunning(bundlePath: validatedPath) {
                results.append(PrivilegedDeleteItemResult(
                    originalPath: validatedPath,
                    trashedPath: nil,
                    success: false,
                    error: "Приложение сейчас запущено — автоматическое принудительное завершение отключено. Закройте программу вручную и повторите.",
                    sizeBytes: 0,
                    outcome: .failed
                ))
                // Block remaining related files in this batch when the target app is still running (`#02`).
                for remaining in paths.dropFirst(idx + 1) {
                    results.append(PrivilegedDeleteItemResult(
                        originalPath: remaining,
                        trashedPath: nil,
                        success: false,
                        error: "Отменено: связанное приложение «\(name)» осталось запущено.",
                        sizeBytes: 0,
                        outcome: .failed
                    ))
                }
                break
            }

            let expectedID = manifest.expectedIdentities?[validatedPath] ?? manifest.expectedIdentities?[rawPath]
            let itemID = UUID()
            let itemFileName = RootQuarantineStore.safeItemFileName(itemID: itemID, originalName: name)
            do {
                let metadata = try DescriptorFileOps.renameIntoQuarantine(
                    sourcePath: validatedPath,
                    quarantineBatchFD: batchFD,
                    quarantineItemName: itemFileName,
                    expectedIdentity: expectedID
                )
                let relPath = "\(batchID.uuidString)/\(itemFileName)"
                let fullQuarantinePath = (context.quarantineRoot as NSString).appendingPathComponent(relPath)
                let record = QuarantineItemRecord(
                    id: itemID,
                    originalPath: validatedPath,
                    quarantineRelativePath: relPath,
                    sizeBytes: size,
                    metadata: metadata
                )

                // Commit to journal incrementally after each moved item (`#13`).
                // If saving the journal fails (e.g. ENOSPC), immediately roll back this item via atomic same-volume rename
                // so no quarantined item is ever orphaned without a durable journal entry!
                var candidateJournal = journal
                var candidateItems = quarantinedItems
                candidateItems.append(record)
                let batchRecord = QuarantineBatchRecord(
                    id: batchID,
                    summary: manifest.summary.isEmpty
                        ? "Системный карантин (\(RUFormat.items(candidateItems.count)))"
                        : batchSummary,
                    ownerUID: context.sessionUser.uid,
                    items: candidateItems
                )
                if let existingIdx = candidateJournal.batches.firstIndex(where: { $0.id == batchID }) {
                    candidateJournal.batches[existingIdx] = batchRecord
                } else {
                    candidateJournal.batches.append(batchRecord)
                }

                do {
                    try RootQuarantineStore.save(
                        candidateJournal,
                        quarantineRoot: context.quarantineRoot,
                        expectedOwnerUID: context.ownerUIDForQuarantine
                    )
                    journal = candidateJournal
                    quarantinedItems = candidateItems
                    batchCommittedToJournal = true
                    completedBytes += size
                    results.append(PrivilegedDeleteItemResult(
                        originalPath: validatedPath,
                        trashedPath: fullQuarantinePath,
                        success: true,
                        error: nil,
                        sizeBytes: size,
                        outcome: .quarantined
                    ))
                } catch let saveErr {
                    // Roll back the uncommitted item back to its original path (0 extra disk blocks needed).
                    let rolledBack: Bool
                    do {
                        try DescriptorFileOps.restoreFromQuarantine(
                            quarantineBatchFD: batchFD,
                            quarantineItemName: itemFileName,
                            originalPath: validatedPath,
                            metadata: metadata,
                            restoreOwnership: context.restoreOwnership
                        )
                        rolledBack = true
                    } catch {
                        rolledBack = false
                    }
                    let rollbackNote = rolledBack
                        ? "Файл возвращён на исходное место."
                        : "Файл остался в каталоге карантина \(batchID.uuidString) — требуется ручная проверка."
                    let msg = "Не удалось зафиксировать журнал карантина (\(saveErr.localizedDescription)). \(rollbackNote)"
                    results.append(PrivilegedDeleteItemResult(
                        originalPath: validatedPath,
                        trashedPath: nil,
                        success: false,
                        error: msg,
                        sizeBytes: 0,
                        outcome: .failed
                    ))
                    if !batchCommittedToJournal && rolledBack {
                        _ = unlinkat(quarantineRootFD, batchID.uuidString, AT_REMOVEDIR)
                    }
                    return PrivilegedDeleteResponse(
                        results: results,
                        fatalError: msg,
                        quarantineBatchID: batchCommittedToJournal ? batchID : nil
                    )
                }
            } catch DescriptorError.notFound {
                // Absent target before execution is NEVER counted as quarantined or freed (`#17`).
                results.append(PrivilegedDeleteItemResult(
                    originalPath: validatedPath,
                    trashedPath: nil,
                    success: false,
                    error: nil,
                    sizeBytes: 0,
                    outcome: .absent
                ))
            } catch let err as DescriptorError {
                results.append(PrivilegedDeleteItemResult(originalPath: validatedPath, trashedPath: nil, success: false, error: err.localizedDescription, sizeBytes: 0, outcome: .failed))
            } catch {
                results.append(PrivilegedDeleteItemResult(originalPath: validatedPath, trashedPath: nil, success: false, error: error.localizedDescription, sizeBytes: 0, outcome: .failed))
            }
        }

        if !batchCommittedToJournal {
            _ = unlinkat(quarantineRootFD, batchID.uuidString, AT_REMOVEDIR)
        }

        writeProgress(PrivilegedDeleteProgress(
            currentIndex: paths.count, totalCount: paths.count, currentItemName: "Готово",
            phase: "Завершено", completedBytes: completedBytes, totalBytes: completedBytes, fraction: 1.0
        ), context: context)

        return PrivilegedDeleteResponse(
            results: results,
            fatalError: nil,
            quarantineBatchID: batchCommittedToJournal ? batchID : nil
        )
    }

    private static func executePermanentDelete(
        manifest: PrivilegedManifest,
        context: Context,
        beforeEachItem: ((Int, String) -> Void)?
    ) -> PrivilegedDeleteResponse {
        let paths = deduplicate(manifest.paths)
        let totalCount = max(1, paths.count)
        var results: [PrivilegedDeleteItemResult] = []
        var completedBytes: Int64 = 0

        writeProgress(PrivilegedDeleteProgress(
            currentIndex: 0, totalCount: paths.count, currentItemName: "Подготовка...",
            phase: "Удаление навсегда...", completedBytes: 0, totalBytes: 0, fraction: 0.02
        ), context: context)

        for (idx, rawPath) in paths.enumerated() {
            beforeEachItem?(idx, rawPath)
            if isCancelled(cancelFilePath: context.cancelFilePath, expectedOwnerUID: context.sessionUser.uid) {
                return PrivilegedDeleteResponse(results: results, fatalError: "Удаление остановлено: обработано \(idx) из \(paths.count).")
            }

            let validatedPath: String
            do {
                validatedPath = try context.policy.validateSourcePath(rawPath)
            } catch let err as PrivilegedPolicyError {
                results.append(PrivilegedDeleteItemResult(originalPath: rawPath, trashedPath: nil, success: false, error: err.localizedDescription, sizeBytes: 0))
                continue
            } catch {
                results.append(PrivilegedDeleteItemResult(originalPath: rawPath, trashedPath: nil, success: false, error: error.localizedDescription, sizeBytes: 0))
                continue
            }

            let url = URL(fileURLWithPath: validatedPath)
            let name = url.lastPathComponent
            let size = MetadataHelper.entryExists(atPath: validatedPath)
                ? MetadataHelper.fastDirectorySizeIncludingHidden(at: url)
                : 0

            writeProgress(PrivilegedDeleteProgress(
                currentIndex: idx + 1, totalCount: paths.count, currentItemName: name,
                phase: "Удаление \(idx + 1)/\(paths.count)...", completedBytes: completedBytes, totalBytes: 0,
                fraction: Double(idx) / Double(totalCount)
            ), context: context)

            if manifest.quitRunningApps && isAppProcessRunning(bundlePath: validatedPath) {
                results.append(PrivilegedDeleteItemResult(
                    originalPath: validatedPath,
                    trashedPath: nil,
                    success: false,
                    error: "Приложение сейчас запущено — автоматическое принудительное завершение отключено. Закройте программу вручную и повторите.",
                    sizeBytes: 0
                ))
                for remaining in paths.dropFirst(idx + 1) {
                    results.append(PrivilegedDeleteItemResult(
                        originalPath: remaining,
                        trashedPath: nil,
                        success: false,
                        error: "Отменено: связанное приложение «\(name)» осталось запущено.",
                        sizeBytes: 0
                    ))
                }
                break
            }

            let expectedID = manifest.expectedIdentities?[validatedPath] ?? manifest.expectedIdentities?[rawPath]
            do {
                try DescriptorFileOps.removeVerifiedTree(at: validatedPath, expectedIdentity: expectedID)
                completedBytes += size
                results.append(PrivilegedDeleteItemResult(originalPath: validatedPath, trashedPath: nil, success: true, error: nil, sizeBytes: size, outcome: .permanentlyDeleted))
            } catch DescriptorError.notFound {
                results.append(PrivilegedDeleteItemResult(originalPath: validatedPath, trashedPath: nil, success: false, error: nil, sizeBytes: 0, outcome: .absent))
            } catch let err as DescriptorError {
                results.append(PrivilegedDeleteItemResult(originalPath: validatedPath, trashedPath: nil, success: false, error: err.localizedDescription, sizeBytes: 0, outcome: .failed))
            } catch {
                results.append(PrivilegedDeleteItemResult(originalPath: validatedPath, trashedPath: nil, success: false, error: error.localizedDescription, sizeBytes: 0, outcome: .failed))
            }
        }

        writeProgress(PrivilegedDeleteProgress(
            currentIndex: paths.count, totalCount: paths.count, currentItemName: "Готово",
            phase: "Завершено", completedBytes: completedBytes, totalBytes: completedBytes, fraction: 1.0
        ), context: context)

        return PrivilegedDeleteResponse(results: results, fatalError: nil)
    }

    private static func executeRestoreQuarantine(
        manifest: PrivilegedManifest,
        context: Context
    ) -> PrivilegedDeleteResponse {
        do {
            return try RootQuarantineStore.withExclusiveLock(
                quarantineRoot: context.quarantineRoot,
                expectedOwnerUID: context.ownerUIDForQuarantine
            ) {
                executeRestoreQuarantineLocked(manifest: manifest, context: context)
            }
        } catch {
            return PrivilegedDeleteResponse(results: [], fatalError: "Не удалось заблокировать журнал карантина: \(error.localizedDescription)")
        }
    }

    private static func executeRestoreQuarantineLocked(
        manifest: PrivilegedManifest,
        context: Context
    ) -> PrivilegedDeleteResponse {
        guard let batchID = manifest.batchID else {
            return PrivilegedDeleteResponse(results: [], fatalError: "Не указан batchID для восстановления из карантина.")
        }

        var journal: RootQuarantineJournal
        switch RootQuarantineStore.load(quarantineRoot: context.quarantineRoot) {
        case .empty:
            return PrivilegedDeleteResponse(results: [], fatalError: "Журнал карантина пуст.")
        case .loaded(let loaded):
            journal = loaded
        case .corrupted(let reason):
            return PrivilegedDeleteResponse(results: [], fatalError: "Журнал карантина повреждён: \(reason)")
        }

        guard let batchIndex = journal.batches.firstIndex(where: { $0.id == batchID }) else {
            return PrivilegedDeleteResponse(results: [], fatalError: "Пакет карантина \(batchID.uuidString) не найден.")
        }
        guard journal.batches[batchIndex].ownerUID == context.sessionUser.uid else {
            return PrivilegedDeleteResponse(results: [], fatalError: "Пакет карантина принадлежит другому пользователю.")
        }

        let batchDirPath = (context.quarantineRoot as NSString).appendingPathComponent(batchID.uuidString)
        let batchFD: Int32
        do {
            batchFD = try DescriptorFileOps.openDirectoryNoFollow(path: batchDirPath)
        } catch {
            return PrivilegedDeleteResponse(results: [], fatalError: "Каталог карантина не найден или повреждён: \(error.localizedDescription)")
        }
        defer { close(batchFD) }

        var results: [PrivilegedDeleteItemResult] = []
        let now = Date()

        for itemIdx in journal.batches[batchIndex].items.indices {
            let item = journal.batches[batchIndex].items[itemIdx]
            guard item.isActive else { continue }
            let qFileName = (item.quarantineRelativePath as NSString).lastPathComponent
            do {
                _ = try context.policy.validateSourcePath(item.originalPath)
                try DescriptorFileOps.restoreFromQuarantine(
                    quarantineBatchFD: batchFD,
                    quarantineItemName: qFileName,
                    originalPath: item.originalPath,
                    metadata: item.metadata,
                    restoreOwnership: context.restoreOwnership
                )
                journal.batches[batchIndex].items[itemIdx].restoredAt = now
                results.append(PrivilegedDeleteItemResult(
                    originalPath: item.originalPath,
                    trashedPath: nil,
                    success: true,
                    error: nil,
                    sizeBytes: item.sizeBytes,
                    outcome: .trashed
                ))
            } catch let err as DescriptorError {
                results.append(PrivilegedDeleteItemResult(originalPath: item.originalPath, trashedPath: nil, success: false, error: err.localizedDescription, sizeBytes: 0, outcome: .failed))
            } catch let err as PrivilegedPolicyError {
                results.append(PrivilegedDeleteItemResult(originalPath: item.originalPath, trashedPath: nil, success: false, error: err.localizedDescription, sizeBytes: 0, outcome: .failed))
            } catch {
                results.append(PrivilegedDeleteItemResult(originalPath: item.originalPath, trashedPath: nil, success: false, error: error.localizedDescription, sizeBytes: 0, outcome: .failed))
            }
        }

        // Remove empty batch directory if all items are restored
        if journal.batches[batchIndex].activeItems.isEmpty {
            if let rootFD = try? DescriptorFileOps.openDirectoryNoFollow(path: context.quarantineRoot) {
                _ = unlinkat(rootFD, batchID.uuidString, AT_REMOVEDIR)
                close(rootFD)
            }
        }

        do {
            try RootQuarantineStore.save(journal, quarantineRoot: context.quarantineRoot, expectedOwnerUID: context.ownerUIDForQuarantine)
        } catch {
            return PrivilegedDeleteResponse(
                results: results,
                fatalError: "Файлы обработаны, но не удалось обновить журнал карантина: \(error.localizedDescription)",
                quarantineBatchID: batchID
            )
        }
        return PrivilegedDeleteResponse(results: results, fatalError: nil, quarantineBatchID: batchID)
    }

    private static func executePurgeQuarantine(
        manifest: PrivilegedManifest,
        context: Context
    ) -> PrivilegedDeleteResponse {
        do {
            return try RootQuarantineStore.withExclusiveLock(
                quarantineRoot: context.quarantineRoot,
                expectedOwnerUID: context.ownerUIDForQuarantine
            ) {
                executePurgeQuarantineLocked(manifest: manifest, context: context)
            }
        } catch {
            return PrivilegedDeleteResponse(results: [], fatalError: "Не удалось заблокировать журнал карантина: \(error.localizedDescription)")
        }
    }

    private static func executePurgeQuarantineLocked(
        manifest: PrivilegedManifest,
        context: Context
    ) -> PrivilegedDeleteResponse {
        var journal: RootQuarantineJournal
        switch RootQuarantineStore.load(quarantineRoot: context.quarantineRoot) {
        case .empty:
            return PrivilegedDeleteResponse(results: [], fatalError: nil)
        case .loaded(let loaded):
            journal = loaded
        case .corrupted(let reason):
            return PrivilegedDeleteResponse(results: [], fatalError: "Журнал карантина повреждён: \(reason)")
        }

        let rootFD: Int32
        do {
            rootFD = try DescriptorFileOps.openDirectoryNoFollow(path: context.quarantineRoot)
        } catch {
            return PrivilegedDeleteResponse(results: [], fatalError: "Не удалось открыть каталог карантина: \(error.localizedDescription)")
        }
        defer { close(rootFD) }

        var rootSt = stat()
        guard fstat(rootFD, &rootSt) == 0 else {
            return PrivilegedDeleteResponse(results: [], fatalError: "Не удалось проверить каталог карантина.")
        }

        var results: [PrivilegedDeleteItemResult] = []
        let now = Date()
        for bIdx in journal.batches.indices {
            if let targetBatch = manifest.batchID, journal.batches[bIdx].id != targetBatch { continue }
            guard journal.batches[bIdx].ownerUID == context.sessionUser.uid else { continue }
            let batchUUID = journal.batches[bIdx].id.uuidString
            do {
                try DescriptorFileOps.removeEntry(
                    parentFD: rootFD,
                    name: batchUUID,
                    expectedDevice: rootSt.st_dev,
                    displayPath: (context.quarantineRoot as NSString).appendingPathComponent(batchUUID)
                )
                for iIdx in journal.batches[bIdx].items.indices where journal.batches[bIdx].items[iIdx].isActive {
                    journal.batches[bIdx].items[iIdx].purgedAt = now
                    let item = journal.batches[bIdx].items[iIdx]
                    results.append(PrivilegedDeleteItemResult(originalPath: item.originalPath, trashedPath: nil, success: true, error: nil, sizeBytes: item.sizeBytes, outcome: .permanentlyDeleted))
                }
            } catch DescriptorError.notFound {
                for iIdx in journal.batches[bIdx].items.indices where journal.batches[bIdx].items[iIdx].isActive {
                    journal.batches[bIdx].items[iIdx].purgedAt = now
                    let item = journal.batches[bIdx].items[iIdx]
                    results.append(PrivilegedDeleteItemResult(originalPath: item.originalPath, trashedPath: nil, success: false, error: nil, sizeBytes: 0, outcome: .absent))
                }
            } catch let err as DescriptorError {
                results.append(PrivilegedDeleteItemResult(originalPath: batchUUID, trashedPath: nil, success: false, error: err.localizedDescription, sizeBytes: 0, outcome: .failed))
            } catch {
                results.append(PrivilegedDeleteItemResult(originalPath: batchUUID, trashedPath: nil, success: false, error: error.localizedDescription, sizeBytes: 0, outcome: .failed))
            }
        }

        do {
            try RootQuarantineStore.save(journal, quarantineRoot: context.quarantineRoot, expectedOwnerUID: context.ownerUIDForQuarantine)
        } catch {
            return PrivilegedDeleteResponse(
                results: results,
                fatalError: "Карантин очищен, но не удалось сохранить журнал: \(error.localizedDescription)",
                quarantineBatchID: manifest.batchID
            )
        }
        return PrivilegedDeleteResponse(results: results, fatalError: nil, quarantineBatchID: manifest.batchID)
    }

    /// Read-only check whether any executable inside a `.app` bundle is currently running (`#02`).
    /// Never sends `SIGKILL` or pattern-based `pkill` from the privileged root helper.
    private static func isAppProcessRunning(bundlePath: String) -> Bool {
        guard bundlePath.lowercased().hasSuffix(".app") else { return false }
        let pattern = ProcessRunner.pkillPattern(forPath: bundlePath + "/Contents/MacOS/")
        let check = ProcessRunner.run("/usr/bin/pgrep", ["-f", pattern], timeout: 2, captureOutput: true)
        return check.succeeded && !check.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
