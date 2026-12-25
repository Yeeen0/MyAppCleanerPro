import Foundation
import Darwin
import SharedCore

func makeEncoder() -> JSONEncoder {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    return encoder
}

func makeDecoder() -> JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return decoder
}

func printJSON<T: Encodable>(_ value: T) {
    if let data = try? makeEncoder().encode(value) {
        print(String(decoding: data, as: UTF8.self))
    }
}

func printError(_ text: String) {
    FileHandle.standardError.write(Data((text + "\n").utf8))
}

func runTool(_ executable: String, _ args: [String], timeoutSeconds: TimeInterval = 15.0) -> Int32 {
    ProcessRunner.run(executable, args, timeout: timeoutSeconds).exitCode
}

/// Reads the authorized console-user UID recorded by `install-daemon` in root-owned `daemon-owner.json`.
func readAuthorizedOwnerUID() -> UInt32? {
    let fd = open(AppPaths.daemonOwnerPath, O_RDONLY | O_NOFOLLOW)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var st = stat()
    guard fstat(fd, &st) == 0,
          (st.st_mode & S_IFMT) == S_IFREG,
          st.st_uid == 0,
          (st.st_mode & (S_IWGRP | S_IWOTH)) == 0,
          st.st_size > 0 && st.st_size <= 4096 else {
        return nil
    }
    var buf = [UInt8](repeating: 0, count: Int(st.st_size))
    let n = read(fd, &buf, buf.count)
    guard n == buf.count else { return nil }
    return (try? makeDecoder().decode(DaemonOwnerRecord.self, from: Data(buf)))?.uid
}

/// Reads the battery config with strict security validation (`O_NOFOLLOW`, owner UID, non-0666 mode, JSON schema).
/// Returns nil if missing or failing security validation so the daemon retains its last verified config.
func readConfig() -> BatteryLimitConfig? {
    let expectedUID = readAuthorizedOwnerUID() ?? (try? SessionUserResolver.resolveActiveConsoleUser().uid) ?? geteuid()
    return try? ConfigSecurityValidator.readValidatedBatteryConfig(
        path: AppPaths.secureConfigPath,
        authorizedOwnerUID: expectedUID
    )
}

/// Atomically updates `Config/battery-config.json` with strict `0600` ownership — NEVER `0666`!
func saveConfig(_ config: BatteryLimitConfig) {
    let ownerUID = readAuthorizedOwnerUID() ?? geteuid()
    guard let dirFD = try? DescriptorFileOps.ensureSecureDirectory(
        path: AppPaths.secureConfigDir,
        expectedOwnerUID: ownerUID,
        mode: 0o700,
        requireStrictOwnerOnFinal: true
    ) else { return }
    defer { close(dirFD) }

    guard let data = try? makeEncoder().encode(config.clamped()) else { return }
    try? DescriptorFileOps.writeAtomic(
        data: data,
        filename: "battery-config.json",
        inDirectoryFD: dirFD,
        mode: 0o600
    )
    if geteuid() == 0 {
        _ = fchownat(dirFD, "battery-config.json", ownerUID, 0, AT_SYMLINK_NOFOLLOW)
    }
}

func loadDaemonStatus() -> BatteryDaemonStatus? {
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: AppPaths.statusPath)) else { return nil }
    return try? makeDecoder().decode(BatteryDaemonStatus.self, from: data)
}

func saveDaemonStatus(_ status: BatteryDaemonStatus) {
    guard let dirFD = try? DescriptorFileOps.openDirectoryNoFollow(path: AppPaths.supportDir) else { return }
    defer { close(dirFD) }
    guard let data = try? makeEncoder().encode(status) else { return }
    try? DescriptorFileOps.writeAtomic(
        data: data,
        filename: "battery-status.json",
        inDirectoryFD: dirFD,
        mode: 0o644
    )
}
