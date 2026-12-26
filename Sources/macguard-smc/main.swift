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
    let smcBefore = SMCController.readChargingState()
    let assessment = BatteryCapabilityResolver.assess(
        batteryPresence: BatteryTelemetry.hasInternalBattery() ? .present : .absent,
        smcState: smcBefore,
        profile: profile,
        config: readConfig() ?? .default
    )
    switch SMCWriteAuthorizer.authorize(intent: .inhibitCharging, assessment: assessment, smcState: smcBefore, profile: profile) {
    case .deny(let reason):
        printJSON(SMCWriteReport(success: false, outcomes: [], errorMessage: reason, stateAfter: smcBefore))
        exit(1)
    case .skipNoOp:
        printJSON(SMCWriteReport(success: true, outcomes: [], errorMessage: nil, stateAfter: smcBefore))
        exit(0)
    case .allow:
        let report = SMCController.setChargingInhibited(true)
        if report.success, arguments.contains("--green-led"),
           SMCWriteAuthorizer.authorize(intent: .setLED(.green), assessment: assessment, smcState: report.stateAfter ?? smcBefore, profile: profile).isAllowed {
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
    }
case "enable-charging", "reset":
    let profile = SMCController.probeCapabilityProfile()
    var smc = SMCController.readChargingState()
    let assessment = BatteryCapabilityResolver.assess(
        batteryPresence: BatteryTelemetry.hasInternalBattery() ? .present : .absent,
        smcState: smc,
        profile: profile,
        config: readConfig() ?? .default
    )
    var outcomes: [SMCWriteKeyOutcome] = []
    var firstError: String?
    // Release adapter FIRST if held and authorized, then charging, then LED `.auto` (`#05`).
    if SMCWriteAuthorizer.authorize(intent: .releaseAdapter, assessment: assessment, smcState: smc, profile: profile, ownsActiveHold: true).isAllowed {
        let r = SMCController.setAdapterInhibited(false, currentPercent: nil)
        outcomes.append(contentsOf: r.outcomes)
        if let after = r.stateAfter { smc = after }
        if !r.success { firstError = r.errorMessage }
    }
    if SMCWriteAuthorizer.authorize(intent: .releaseCharging, assessment: assessment, smcState: smc, profile: profile, ownsActiveHold: true).isAllowed {
        let r = SMCController.setChargingInhibited(false)
        outcomes.append(contentsOf: r.outcomes)
        if let after = r.stateAfter { smc = after }
        if !r.success && firstError == nil { firstError = r.errorMessage }
    }
    if firstError == nil,
       SMCWriteAuthorizer.authorize(intent: .setLED(.auto), assessment: assessment, smcState: smc, profile: profile, ownsActiveHold: true).isAllowed {
        let r = SMCController.setMagSafeLED(.auto)
        outcomes.append(contentsOf: r.outcomes)
        if let after = r.stateAfter { smc = after }
    }
    let report = SMCWriteReport(success: firstError == nil, outcomes: outcomes, errorMessage: firstError, stateAfter: smc)
    printJSON(report)
    exit(report.success ? 0 : 1)
case "set-led":
    let profile = SMCController.probeCapabilityProfile()
    let smcBefore = SMCController.readChargingState()
    let assessment = BatteryCapabilityResolver.assess(
        batteryPresence: BatteryTelemetry.hasInternalBattery() ? .present : .absent,
        smcState: smcBefore,
        profile: profile,
        config: readConfig() ?? .default
    )
    let mode: MagSafeLEDMode
    switch (arguments.dropFirst().first ?? "auto").lowercased() {
    case "green": mode = .green
    case "amber", "orange": mode = .amber
    case "off": mode = .off
    default: mode = .auto
    }
    switch SMCWriteAuthorizer.authorize(intent: .setLED(mode), assessment: assessment, smcState: smcBefore, profile: profile) {
    case .deny(let reason):
        printJSON(SMCWriteReport(success: false, outcomes: [], errorMessage: reason, stateAfter: smcBefore))
        exit(1)
    case .skipNoOp:
        printJSON(SMCWriteReport(success: true, outcomes: [], errorMessage: nil, stateAfter: smcBefore))
        exit(0)
    case .allow:
        let report = SMCController.setMagSafeLED(mode)
        printJSON(report)
        exit(report.success ? 0 : 1)
    }
case "set-adapter":
    let profile = SMCController.probeCapabilityProfile()
    let smcBefore = SMCController.readChargingState()
    let assessment = BatteryCapabilityResolver.assess(
        batteryPresence: BatteryTelemetry.hasInternalBattery() ? .present : .absent,
        smcState: smcBefore,
        profile: profile,
        config: readConfig() ?? .default
    )
    let mode = arguments.dropFirst().first ?? "on"
    let inhibit = (mode == "off" || mode == "inhibit")
    let percent = BatteryTelemetry.read()?.currentCapacity
    let intent: SMCWriteIntent = inhibit ? .inhibitAdapter(percent: percent) : .releaseAdapter
    switch SMCWriteAuthorizer.authorize(intent: intent, assessment: assessment, smcState: smcBefore, profile: profile, ownsActiveHold: true) {
    case .deny(let reason):
        printJSON(SMCWriteReport(success: false, outcomes: [], errorMessage: reason, stateAfter: smcBefore))
        exit(1)
    case .skipNoOp:
        printJSON(SMCWriteReport(success: true, outcomes: [], errorMessage: nil, stateAfter: smcBefore))
        exit(0)
    case .allow:
        let report = SMCController.setAdapterInhibited(inhibit, currentPercent: percent)
        printJSON(report)
        exit(report.success ? 0 : 1)
    }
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
case "flush-dns":
    let rc1 = runTool("/usr/bin/dscacheutil", ["-flushcache"])
    let rc2 = runTool("/usr/bin/killall", ["-HUP", "mDNSResponder"])
    if rc1 == 0 && rc2 == 0 {
        print("OK: DNS-кэш очищен.")
        exit(0)
    } else {
        printError("Ошибка очистки DNS-кэша (dscacheutil=\(rc1), mDNSResponder=\(rc2)).")
        exit(rc1 != 0 ? rc1 : rc2)
    }
case "help", "--help", "-h":
    print(usage)
default:
    printError(usage)
    exit(2)
}
