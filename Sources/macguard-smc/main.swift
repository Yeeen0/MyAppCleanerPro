import Foundation
import Darwin
import SharedCore

struct StatusOutput: Codable {
    let battery: BatterySnapshot?
    let smc: SMCChargingState
    let capabilityProfile: SMCCapabilityProfile
    let fanSpeedsRPM: [Int]
    let daemonInstalled: Bool
    let daemonStatus: BatteryDaemonStatus?
    let config: BatteryLimitConfig
}

struct PurgeResult: Codable {
    let success: Bool
    let before: MemorySnapshot
    let after: MemorySnapshot
    let freedBytes: Int64
}

let arguments = Array(CommandLine.arguments.dropFirst())

func option(_ name: String) -> String? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}

let usage = """
Использование: macguard-smc <команда>

Только чтение, вывод в JSON:
  status                          батарея, ключи SMC, вентиляторы, фоновый сервис и конфигурация
  history                         история здоровья батареи за 90 дней

Нужны права администратора:
  inhibit-charging [--green-led]  остановить зарядку
  enable-charging | reset         вернуть обычную зарядку
  set-adapter on|off              питание от адаптера (off запрещено при заряде ≤ \(SMCSafetyPolicy.adapterCutoffPercent)%)
  set-led auto|green|amber|off    индикатор MagSafe
  daemon                          цикл управления (запускает launchd)
  install-daemon --source PATH    установить фоновый сервис
  uninstall-daemon                удалить фоновый сервис
  force-delete --manifest PATH --manifest-sha256 HEX [--run-id UUID] [--cancel-file PATH]
  delete-snapshot --stamp YYYY-MM-DD-HHMMSS
  purge-memory
  flush-dns
"""

switch arguments.first ?? "status" {
case "status":
    printJSON(StatusOutput(
        battery: BatteryTelemetry.read(),
        smc: SMCController.readChargingState(),
        capabilityProfile: SMCController.probeCapabilityProfile(),
        fanSpeedsRPM: SMCController.readFanSpeeds(),
        daemonInstalled: FileManager.default.fileExists(atPath: AppPaths.launchDaemonPlist),
        daemonStatus: loadDaemonStatus(),
        config: readConfig() ?? .default
    ))
case "history":
    printJSON(BatteryHistory.merged(
        BatteryHistory.load(from: URL(fileURLWithPath: AppPaths.batteryHistoryPath)),
        BatteryHistory.load(from: AppPaths.localBatteryHistoryURL)
    ))
case "inhibit-charging":
    let profile = SMCController.probeCapabilityProfile()
    guard profile.supportsSMCChargingControl else {
        printJSON(SMCWriteReport(
            success: false,
            outcomes: [],
            errorMessage: "Управление зарядкой через AppleSMC недоступно на этой прошивке (\(profile.hardwareModel), macOS \(profile.osVersion)).",
            stateAfter: SMCController.readChargingState()
        ))
        exit(1)
    }
    let report = SMCController.setChargingInhibited(true)
    if report.success, arguments.contains("--green-led"), profile.supportsMagSafeLED {
        let led = SMCController.setMagSafeLED(.green)
        printJSON(SMCWriteReport(
            success: report.success,
            outcomes: report.outcomes + led.outcomes,
            errorMessage: report.errorMessage ?? led.errorMessage,
            stateAfter: led.stateAfter ?? report.stateAfter
        ))
    } else {
        printJSON(report)
    }
    exit(report.success ? 0 : 1)
case "enable-charging", "reset":
    let profile = SMCController.probeCapabilityProfile()
    guard profile.supportsSMCChargingControl else {
        let smc = SMCController.readChargingState()
        if profile.supportsAdapterControl && smc.adapterInhibited {
            let restore = SMCController.setAdapterInhibited(false, currentPercent: nil)
            printJSON(restore)
            exit(restore.success ? 0 : 1)
        }
        printJSON(SMCWriteReport(success: true, outcomes: [], errorMessage: nil, stateAfter: smc))
        exit(0)
    }
    let report = SMCController.setChargingInhibited(false)
    if profile.supportsMagSafeLED {
        _ = SMCController.setMagSafeLED(.auto)
    }
    printJSON(report)
    exit(report.success ? 0 : 1)
case "set-led":
    let profile = SMCController.probeCapabilityProfile()
    guard profile.supportsMagSafeLED else {
        printJSON(SMCWriteReport(success: false, outcomes: [], errorMessage: "Управление MagSafe LED не поддерживается на этом Mac.", stateAfter: SMCController.readChargingState()))
        exit(1)
    }
    let mode: MagSafeLEDMode
    switch (arguments.dropFirst().first ?? "auto").lowercased() {
    case "green": mode = .green
    case "amber", "orange": mode = .amber
    case "off": mode = .off
    default: mode = .auto
    }
    let report = SMCController.setMagSafeLED(mode)
    printJSON(report)
    exit(report.success ? 0 : 1)
case "set-adapter":
    let profile = SMCController.probeCapabilityProfile()
    guard profile.supportsAdapterControl else {
        printJSON(SMCWriteReport(success: false, outcomes: [], errorMessage: "Управление адаптером через AppleSMC не поддерживается на этом Mac.", stateAfter: SMCController.readChargingState()))
        exit(1)
    }
    let mode = arguments.dropFirst().first ?? "on"
    let report = SMCController.setAdapterInhibited(
        mode == "off" || mode == "inhibit",
        // An unreadable charge level is passed on as unknown, and unknown is refused.
        currentPercent: BatteryTelemetry.read()?.currentCapacity
    )
    printJSON(report)
    exit(report.success ? 0 : 1)
case "daemon":
    BatteryDaemon().run()
case "install-daemon":
    exit(runInstallDaemon(sourcePath: option("--source") ?? CommandLine.arguments[0]))
case "uninstall-daemon":
    exit(runUninstallDaemon())
case "force-delete":
    guard let manifest = option("--manifest"), let sha256 = option("--manifest-sha256") else {
        printJSON(PrivilegedDeleteResponse(results: [], fatalError: "Не указаны обязательные аргументы --manifest и --manifest-sha256"))
        exit(2)
    }
    exit(runForceDelete(
        manifestPath: manifest,
        manifestSHA256: sha256,
        runIDString: option("--run-id"),
        cancelPath: option("--cancel-file")
    ))
case "delete-snapshot":
    guard let stamp = option("--stamp"), TimeMachineSnapshots.isValidStamp(stamp) else {
        printError("Ошибка: ожидается --stamp в виде YYYY-MM-DD-HHMMSS.")
        exit(2)
    }
    let result = ProcessRunner.run("/usr/bin/tmutil", ["deletelocalsnapshots", stamp], timeout: 120, captureOutput: true)
    if !result.succeeded { printError(result.stderr.isEmpty ? result.stdout : result.stderr) }
    exit(result.succeeded ? 0 : 1)
case "purge-memory":
    let before = MemoryMonitor.readSnapshot()
    let code = runTool("/usr/sbin/purge", [], timeoutSeconds: 60)
    usleep(300_000)
    let after = MemoryMonitor.readSnapshot()
    let freed = Int64(before.inactiveCacheBytes + before.usedBytes) - Int64(after.inactiveCacheBytes + after.usedBytes)
    printJSON(PurgeResult(success: code == 0, before: before, after: after, freedBytes: max(0, freed)))
    exit(code)
case "flush-dns":
    _ = runTool("/usr/bin/dscacheutil", ["-flushcache"])
    let code = runTool("/usr/bin/killall", ["-HUP", "mDNSResponder"])
    print("OK: DNS-кэш очищен (rc=\(code)).")
    exit(0)
case "help", "--help", "-h":
    print(usage)
default:
    printError(usage)
    exit(2)
}
