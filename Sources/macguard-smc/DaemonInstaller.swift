import Foundation
import Darwin
import SharedCore

private func runLaunchctl(_ args: [String]) -> Int32 {
    runTool("/bin/launchctl", args, timeoutSeconds: 10)
}

func runInstallDaemon(sourcePath: String) -> Int32 {
    guard geteuid() == 0 else {
        printError("Ошибка: install-daemon должен запускаться с правами администратора (root).")
        return 1
    }

    let sessionUser: SessionUser
    do {
        sessionUser = try SessionUserResolver.resolveActiveConsoleUser()
    } catch let err as SessionUserError {
        printError("Ошибка: \(err.localizedDescription)")
        return 1
    } catch {
        printError("Ошибка определения пользователя: \(error.localizedDescription)")
        return 1
    }

    let trustedPrefixes = [
        "/Applications/AppCleaner Pro.app/Contents/Helpers",
        "\(sessionUser.homePath)/Applications/AppCleaner Pro.app/Contents/Helpers",
        AppPaths.supportDir
    ]

    let binaryData: Data
    do {
        binaryData = try ConfigSecurityValidator.loadValidatedHelperBinary(
            sourcePath: sourcePath,
            authorizedOwnerUID: sessionUser.uid,
            trustedPrefixes: trustedPrefixes
        )
    } catch let err as ConfigSecurityError {
        printError("Ошибка проверки бинарного файла helper: \(err)")
        return 1
    } catch {
        printError("Ошибка чтения бинарного файла helper: \(error.localizedDescription)")
        return 1
    }

    do {
        let supportFD = try DescriptorFileOps.ensureSecureDirectory(
            path: AppPaths.supportDir,
            expectedOwnerUID: 0,
            mode: 0o755,
            requireStrictOwnerOnFinal: true
        )
        defer { close(supportFD) }

        // Stop old daemon if loaded.
        _ = runLaunchctl(["bootout", "system/\(AppPaths.launchDaemonLabel)"])

        // Write validated binary bytes atomically via descriptor (single-open, no TOCTOU) with 0755 root:wheel.
        try DescriptorFileOps.writeAtomic(
            data: binaryData,
            filename: "macguard-smc",
            inDirectoryFD: supportFD,
            mode: 0o755
        )
        _ = fchownat(supportFD, "macguard-smc", 0, 0, AT_SYMLINK_NOFOLLOW)

        // Record authorized owner UID in root-only file (`0644 root:wheel`) so daemon strictly validates Config/.
        let ownerRecord = DaemonOwnerRecord(uid: sessionUser.uid, gid: sessionUser.gid)
        let ownerData = try makeEncoder().encode(ownerRecord)
        try DescriptorFileOps.writeAtomic(
            data: ownerData,
            filename: "daemon-owner.json",
            inDirectoryFD: supportFD,
            mode: 0o644
        )
        _ = fchownat(supportFD, "daemon-owner.json", 0, 0, AT_SYMLINK_NOFOLLOW)

        // Create private user-owned Config/ directory (`0700 <user>:wheel`) — ZERO 0666 permissions!
        if mkdirat(supportFD, "Config", 0o700) != 0 && errno != EEXIST {
            printError("Ошибка создания каталога Config (errno=\(errno)).")
            return 1
        }
        _ = fchownat(supportFD, "Config", sessionUser.uid, 0, AT_SYMLINK_NOFOLLOW)
        _ = fchmodat(supportFD, "Config", 0o700, AT_SYMLINK_NOFOLLOW)

        let configDirFD = try DescriptorFileOps.ensureSecureDirectory(
            path: AppPaths.secureConfigDir,
            expectedOwnerUID: sessionUser.uid,
            mode: 0o700,
            requireStrictOwnerOnFinal: true
        )
        defer { close(configDirFD) }

        // Migrate legacy 0666 config if present, then remove the insecure legacy file.
        var existingConfig = BatteryLimitConfig.default
        if let legacyData = try? Data(contentsOf: URL(fileURLWithPath: AppPaths.legacyConfigPath)),
           let decoded = try? makeDecoder().decode(BatteryLimitConfig.self, from: legacyData) {
            existingConfig = decoded.clamped()
            _ = unlinkat(supportFD, "battery-config.json", 0)
        } else if let current = try? ConfigSecurityValidator.readValidatedBatteryConfig(
            path: AppPaths.secureConfigPath,
            authorizedOwnerUID: sessionUser.uid
        ) {
            existingConfig = current
        }

        let cfgData = try makeEncoder().encode(existingConfig.clamped())
        try DescriptorFileOps.writeAtomic(
            data: cfgData,
            filename: "battery-config.json",
            inDirectoryFD: configDirFD,
            mode: 0o600
        )
        _ = fchownat(configDirFD, "battery-config.json", sessionUser.uid, 0, AT_SYMLINK_NOFOLLOW)

        // Ensure Quarantine/ and Run/ directories exist with strict root ownership.
        let qFD = try DescriptorFileOps.ensureSecureDirectory(
            path: AppPaths.quarantineDir,
            expectedOwnerUID: 0,
            mode: 0o755,
            requireStrictOwnerOnFinal: true
        )
        close(qFD)
        let rFD = try DescriptorFileOps.ensureSecureDirectory(
            path: AppPaths.runDir,
            expectedOwnerUID: 0,
            mode: 0o755,
            requireStrictOwnerOnFinal: true
        )
        close(rFD)

        if !FileManager.default.fileExists(atPath: AppPaths.statusPath) {
            try DescriptorFileOps.writeAtomic(
                data: Data("{}".utf8),
                filename: "battery-status.json",
                inDirectoryFD: supportFD,
                mode: 0o644
            )
            _ = fchownat(supportFD, "battery-status.json", 0, 0, AT_SYMLINK_NOFOLLOW)
        }

        let plist: [String: Any] = [
            "Label": AppPaths.launchDaemonLabel,
            "ProgramArguments": [AppPaths.daemonBinaryPath, "daemon"],
            "RunAtLoad": true,
            "KeepAlive": true,
            "ProcessType": "Background",
            "StandardOutPath": "/var/log/appcleanerpro-batteryd.log",
            "StandardErrorPath": "/var/log/appcleanerpro-batteryd.log"
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: URL(fileURLWithPath: AppPaths.launchDaemonPlist), options: .atomic)
        chmod(AppPaths.launchDaemonPlist, 0o644)
        chown(AppPaths.launchDaemonPlist, 0, 0)

        // `bootout` returns before the old process is completely gone, and until then `bootstrap` fails.
        var code: Int32 = -1
        for attempt in 0..<10 {
            if attempt > 0 { usleep(500_000) }
            code = runLaunchctl(["bootstrap", "system", AppPaths.launchDaemonPlist])
            if code == 0 { break }
        }
        if code != 0 {
            printError("Не удалось запустить фоновый сервис: launchctl bootstrap вернул код \(code).")
            return code
        }
        print("OK: фоновый сервис \(AppPaths.launchDaemonLabel) установлен и запущен.")
        return 0
    } catch {
        printError("Ошибка установки фонового сервиса: \(error.localizedDescription)")
        return 1
    }
}

func runUninstallDaemon() -> Int32 {
    guard geteuid() == 0 else {
        printError("Ошибка: uninstall-daemon должен запускаться с правами администратора (root).")
        return 1
    }
    // Stop the daemon first: on exit it may keep the pause, and it must not have the last word here.
    _ = runLaunchctl(["bootout", "system/\(AppPaths.launchDaemonLabel)"])
    _ = SMCController.setChargingInhibited(false)
    _ = SMCController.setMagSafeLED(.auto)
    let fm = FileManager.default
    try? fm.removeItem(atPath: AppPaths.launchDaemonPlist)
    try? fm.removeItem(atPath: AppPaths.daemonBinaryPath)
    print("OK: фоновый сервис удалён, обычная зарядка восстановлена.")
    return 0
}
