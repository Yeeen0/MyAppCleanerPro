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
    let fm = FileManager.default
    guard fm.fileExists(atPath: sourcePath) else {
        printError("Ошибка: не найден бинарный файл helper по пути \(sourcePath)")
        return 1
    }

    do {
        try fm.createDirectory(atPath: AppPaths.supportDir, withIntermediateDirectories: true)
        chmod(AppPaths.supportDir, 0o755)
        chown(AppPaths.supportDir, 0, 0)

        // Stop old daemon if loaded.
        _ = runLaunchctl(["bootout", "system/\(AppPaths.launchDaemonLabel)"])

        // Copy next to the old binary and swap atomically, so a failed copy never leaves the Mac without a
        // daemon. When the installed binary reinstalls itself there is nothing to copy.
        let destination = AppPaths.daemonBinaryPath
        let source = URL(fileURLWithPath: sourcePath).resolvingSymlinksInPath().path
        if source != destination {
            let staged = destination + ".new"
            try? fm.removeItem(atPath: staged)
            try fm.copyItem(atPath: source, toPath: staged)
            guard rename(staged, destination) == 0 else {
                printError("Ошибка: не удалось заменить \(destination)")
                return 1
            }
        }
        chmod(AppPaths.daemonBinaryPath, 0o755)
        chown(AppPaths.daemonBinaryPath, 0, 0)

        if !fm.fileExists(atPath: AppPaths.configPath) {
            let data = try makeEncoder().encode(BatteryLimitConfig.default)
            try data.write(to: URL(fileURLWithPath: AppPaths.configPath))
        }
        chmod(AppPaths.configPath, 0o666)

        if !fm.fileExists(atPath: AppPaths.statusPath) {
            try Data("{}".utf8).write(to: URL(fileURLWithPath: AppPaths.statusPath))
        }
        chmod(AppPaths.statusPath, 0o644)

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
