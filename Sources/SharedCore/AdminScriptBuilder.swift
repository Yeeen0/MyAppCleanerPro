import Foundation
import CryptoKit
import Darwin

/// Pure, testable policy and shell-command builders for administrator actions (`B2`).
/// Ensures maintenance commands invoke Apple's system binaries directly with strict input validation,
/// and daemon installation stages into root-owned storage with SHA-256 verification prior to execution.
public enum AdminCommandPolicy {
    /// Validates a Time Machine local snapshot timestamp (`YYYY-MM-DD-HHMMSS`).
    public static func isValidSnapshotStamp(_ stamp: String) -> Bool {
        let utf8 = Array(stamp.utf8)
        // Exact format: 4 digits - 2 digits - 2 digits - 6 digits (17 chars)
        guard utf8.count == 17 else { return false }
        let dashIndices: Set<Int> = [4, 7, 10]
        for (idx, byte) in utf8.enumerated() {
            if dashIndices.contains(idx) {
                guard byte == UInt8(ascii: "-") else { return false }
            } else {
                guard byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9") else { return false }
            }
        }
        return true
    }

    /// Direct Apple system binary command for flushing DNS cache (no custom helper needed).
    public static func flushDNSShellCommand() -> String {
        "/usr/bin/dscacheutil -flushcache && /usr/bin/killall -HUP mDNSResponder"
    }

    /// Direct Apple `tmutil` command for deleting a single validated Time Machine local snapshot.
    public static func deleteSnapshotShellCommand(stamp: String) -> String? {
        guard isValidSnapshotStamp(stamp) else { return nil }
        return "/usr/bin/tmutil deletelocalsnapshots \(ProcessRunner.shellQuote(stamp))"
    }

    /// Verifies that an installed helper binary and its immediate parent directory are owned by `root` (uid 0),
    /// are NOT symlinks, and have no group/other write permissions (`0o022`).
    public static func verifyRootOwnedExecutable(atPath path: String) -> Bool {
        guard !path.isEmpty, path.hasPrefix("/") else { return false }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        let stdPath = url.path
        let parentPath = url.deletingLastPathComponent().path

        var dirStat = stat()
        guard lstat(parentPath, &dirStat) == 0 else { return false }
        guard (dirStat.st_mode & S_IFMT) == S_IFDIR else { return false }
        guard dirStat.st_uid == 0 else { return false }
        guard (dirStat.st_mode & (S_IWGRP | S_IWOTH)) == 0 else { return false }

        var fileStat = stat()
        guard lstat(stdPath, &fileStat) == 0 else { return false }
        guard (fileStat.st_mode & S_IFMT) == S_IFREG else { return false }
        guard fileStat.st_uid == 0 else { return false }
        guard (fileStat.st_mode & (S_IWGRP | S_IWOTH)) == 0 else { return false }
        guard (fileStat.st_mode & S_IXUSR) != 0 else { return false }
        return true
    }

    /// Computes lowercase hex SHA-256 of a regular non-symlink file via a single `O_NOFOLLOW` descriptor.
    public static func sha256Hex(ofFileAtPath path: String) throws -> String {
        let fd = open(path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        defer { close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(EINVAL))
        }

        var hasher = SHA256()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let n = read(fd, &buffer, buffer.count)
            if n > 0 {
                hasher.update(data: Data(buffer[0..<n]))
            } else if n < 0 && errno == EINTR {
                continue
            } else if n == 0 {
                break
            } else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Validates a lowercase 64-character SHA-256 hex digest.
    public static func isValidSHA256Hex(_ hex: String) -> Bool {
        guard hex.utf8.count == 64 else { return false }
        return hex.utf8.allSatisfy { byte in
            (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9"))
            || (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "f"))
        }
    }

    /// Builds a single atomic admin shell script that:
    /// 1) ensures the root-owned destination directory (`0755 root:wheel`),
    /// 2) stages the helper binary with `install -o root -g wheel -m 755` into a root-owned temp file,
    /// 3) verifies its SHA-256 via `/usr/bin/shasum -a 256` against the pre-computed digest,
    /// 4) atomically moves it into `destinationPath`, and
    /// 5) executes `install-daemon` strictly from the newly verified root-owned binary.
    public static func daemonInstallShellScript(
        sourcePath: String,
        expectedSHA256: String,
        destinationDir: String = AppPaths.supportDir,
        destinationPath: String = AppPaths.daemonBinaryPath
    ) -> String? {
        let lowerHash = expectedSHA256.lowercased()
        guard sourcePath.hasPrefix("/"),
              destinationDir.hasPrefix("/"),
              destinationPath.hasPrefix(destinationDir + "/"),
              isValidSHA256Hex(lowerHash) else {
            return nil
        }
        return buildStagedInstallScript(
            sourcePath: sourcePath,
            expectedSHA256: lowerHash,
            destinationDir: destinationDir,
            destinationPath: destinationPath,
            nonce: UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12)
        )
    }

    private static func buildStagedInstallScript(
        sourcePath: String,
        expectedSHA256: String,
        destinationDir: String,
        destinationPath: String,
        nonce: Substring
    ) -> String {
        let stagedPath = "\(destinationPath).staging.\(nonce)"
        let qDir = ProcessRunner.shellQuote(destinationDir)
        let qSrc = ProcessRunner.shellQuote(sourcePath)
        let qDst = ProcessRunner.shellQuote(destinationPath)
        let qTmp = ProcessRunner.shellQuote(stagedPath)
        let qCheck = ProcessRunner.shellQuote("\(expectedSHA256)  \(stagedPath)")
        return [
            "/usr/bin/install -d -o root -g wheel -m 755 \(qDir)",
            "/usr/bin/install -o root -g wheel -m 755 \(qSrc) \(qTmp)",
            "(printf '%s\\n' \(qCheck) | /usr/bin/shasum -a 256 -c - >/dev/null || { /bin/rm -f \(qTmp); exit 78; })",
            "/bin/mv -f \(qTmp) \(qDst)",
            "\(qDst) install-daemon --source \(qDst)"
        ].joined(separator: " && ")
    }
}
