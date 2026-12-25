import Foundation
import Testing
@testable import SharedCore

@Suite("Battery safety")
struct BatterySafetyTests {
    private let limit80 = BatteryLimitConfig(enabled: true, limitPercent: 80, hysteresisPercent: 3)

    @Test("The adapter can never be switched off at 25% or below", arguments: [0, 10, 20, 21, 24, 25])
    func adapterIsLockedAtLowCharge(percent: Int) {
        #expect(!SMCSafetyPolicy.mayInhibitAdapter(percent: percent))
        // The write is refused before AppleSMC is even opened.
        let report = SMCController.setAdapterInhibited(true, currentPercent: percent)
        #expect(!report.success)
        #expect(report.outcomes.isEmpty)
        #expect(report.errorMessage?.contains("25%") == true)
    }

    @Test("An unreadable charge level counts as unsafe")
    func unknownChargeIsRefused() {
        #expect(!SMCSafetyPolicy.mayInhibitAdapter(percent: nil))
        let report = SMCController.setAdapterInhibited(true, currentPercent: nil)
        #expect(!report.success && report.outcomes.isEmpty)
        #expect(SMCSafetyPolicy.mayInhibitAdapter(percent: 26))
        #expect(!SMCSafetyPolicy.mayInhibitAdapter(percent: 101))
    }

    @Test("Discharge starts 2% above the limit and goes all the way down to it")
    func dischargeReachesTheLimit() {
        let config = BatteryLimitConfig(enabled: true, limitPercent: 80, allowDischargeToLimit: true)
        func adapterOff(_ percent: Int, running: Bool) -> Bool {
            BatteryLimiterEngine.evaluate(config: config, snapshot: battery(percent), smcState: smc(charging: true, adapter: running)).shouldInhibitAdapter
        }
        #expect(!adapterOff(81, running: false))
        #expect(adapterOff(82, running: false))
        #expect(adapterOff(81, running: true))
        #expect(!adapterOff(80, running: true))
    }

    @Test("Discharge does not flap when macOS reports the disabled adapter as unplugged")
    func dischargeIsStable() {
        let config = BatteryLimitConfig(enabled: true, limitPercent: 80, allowDischargeToLimit: true)
        func decide(_ percent: Int, running: Bool, topUp: Bool = false) -> BatteryControlAction {
            var current = config
            current.topUpOnce = topUp
            return BatteryLimiterEngine.evaluate(config: current, snapshot: battery(percent, external: false), smcState: smc(charging: true, adapter: running))
        }
        #expect(decide(90, running: true).shouldInhibitAdapter)
        #expect(!decide(80, running: true).shouldInhibitAdapter)
        #expect(!decide(90, running: false).shouldInhibitAdapter)
        // "Charge to 100%" pressed while discharging has to win.
        let topUp = decide(90, running: true, topUp: true)
        #expect(!topUp.shouldInhibitAdapter && !topUp.shouldInhibitCharging && !topUp.shouldClearTopUp)
    }

    @Test("Sleep always gives the adapter back")
    func sleepRestoresAdapter() {
        let holding = PowerTransitionPolicy.beforeSleep(config: limit80, smcState: smc(charging: true, adapter: true))
        #expect(holding.restoreAdapter)
        #expect(holding.inhibitCharging == true)

        let limitOff = PowerTransitionPolicy.beforeSleep(config: BatteryLimitConfig(enabled: false), smcState: smc(adapter: true))
        #expect(limitOff.restoreAdapter)
        #expect(limitOff.inhibitCharging == false)
        #expect(limitOff.led == .auto)
        #expect(!limitOff.holdDuringDarkWake)
    }

    @Test("Shutdown keeps only a pause that the limit has reached")
    func shutdownKeepsOnlyReachedPause() {
        func plan(_ percent: Int?, adapter: Bool = false) -> PowerTransitionPlan {
            PowerTransitionPolicy.beforeExit(config: limit80, percent: percent, smcState: smc(charging: true, adapter: adapter))
        }
        #expect(plan(80).inhibitCharging == true)
        #expect(plan(78).inhibitCharging == true)
        // A Mac switched off at 10% has to charge when it is plugged in.
        #expect(plan(77).inhibitCharging == false)
        #expect(plan(10).inhibitCharging == false)
        #expect(plan(nil).inhibitCharging == false)
        #expect(plan(85, adapter: true).restoreAdapter)
        #expect(plan(10, adapter: true).restoreAdapter)

        var noHold = limit80
        noHold.keepLimitOnShutdown = false
        #expect(PowerTransitionPolicy.beforeExit(config: noHold, percent: 80, smcState: smc(charging: true)).inhibitCharging == false)
    }

    @Test("Dark Wake does not release the sleep plan, a lost wake message does")
    func sleepGate() {
        var gate = SleepGate()
        // `isHolding` mutates, so its results are taken outside of #expect.
        let limit = SleepGate.maximumAwakeSeconds
        let beforeSleep = gate.isHolding(uptime: 100)
        gate.willSleep(uptime: 100)
        let darkWake = gate.isHolding(uptime: 130)
        let atTheLimit = gate.isHolding(uptime: 100 + limit)
        let wakeWasLost = gate.isHolding(uptime: 101 + limit)
        let stayedReleased = gate.isHolding(uptime: 110)
        #expect([beforeSleep, darkWake, atTheLimit, wakeWasLost, stayedReleased] == [false, true, true, false, false])

        gate.willSleep(uptime: 500)
        gate.didWake()
        let afterWake = gate.isHolding(uptime: 501)
        #expect(!afterWake)
    }

    @Test("Heat protection pauses below the limit and resumes 3 degrees cooler")
    func heatProtection() {
        var config = limit80
        config.heatProtectionEnabled = true
        config.heatLimitCelsius = 38
        func decide(_ celsius: Double, was: Bool, percent: Int = 60) -> BatteryControlAction {
            BatteryLimiterEngine.evaluate(config: config, snapshot: battery(percent, celsius: celsius), smcState: smc(charging: was), wasHeatPaused: was)
        }
        #expect(!decide(38, was: false).isHeatPause)
        #expect(decide(38.1, was: false).shouldInhibitCharging)
        #expect(decide(36, was: true).isHeatPause)
        #expect(!decide(35, was: true).shouldInhibitCharging)
        // A nearly empty battery charges anyway, and a missing sensor (0 °C) is not heat.
        #expect(!decide(45, was: false, percent: 10).shouldInhibitCharging)
        #expect(!decide(0, was: true).shouldInhibitCharging)
        // The adapter is never touched because of heat.
        #expect(!decide(45, was: false).shouldInhibitAdapter)

        config.enabled = false
        #expect(decide(40, was: false).isHeatPause)
        config.heatProtectionEnabled = false
        #expect(!decide(45, was: true).shouldInhibitCharging)
    }

    @Test("After a heat pause the hysteresis band does not mistake it for a reached limit")
    func heatPauseIsNotTheLimit() {
        var config = limit80
        config.heatProtectionEnabled = true
        let cooled = BatteryLimiterEngine.evaluate(config: config, snapshot: battery(78, celsius: 30), smcState: smc(charging: true), wasHeatPaused: true)
        #expect(!cooled.shouldInhibitCharging)
        let limitHold = BatteryLimiterEngine.evaluate(config: config, snapshot: battery(78, celsius: 30), smcState: smc(charging: true))
        #expect(limitHold.shouldInhibitCharging)
    }

    @Test("Heat threshold is clamped and old configs decode with protection off")
    func heatConfigCompatibility() throws {
        #expect(BatteryLimitConfig(heatLimitCelsius: 90).heatLimitCelsius == 42)
        #expect(BatteryLimitConfig(heatLimitCelsius: .nan).heatLimitCelsius == 38)
        let old = try JSONDecoder().decode(BatteryLimitConfig.self, from: Data(#"{"enabled":true,"limitPercent":80}"#.utf8))
        #expect(!old.heatProtectionEnabled && old.heatLimitCelsius == 38)

        var custom = limit80
        custom.heatProtectionEnabled = true
        custom.heatLimitCelsius = 40
        #expect(custom.clamped() == custom)
        #expect(try JSONDecoder().decode(BatteryLimitConfig.self, from: JSONEncoder().encode(custom)) == custom)
    }

    @Test("An idle daemon ticks rarely and rewrites its status only when something changed")
    func daemonPacing() {
        #expect(DaemonPacing.interval(config: limit80, externalConnected: true) == 5)
        #expect(DaemonPacing.interval(config: limit80, externalConnected: false) == 15)
        #expect(DaemonPacing.interval(config: BatteryLimitConfig(), externalConnected: true) == 15)

        let start = Date(timeIntervalSince1970: 1_000_000)
        func status(_ offset: TimeInterval, action: String = "A") -> BatteryDaemonStatus {
            BatteryDaemonStatus(daemonRunning: true, daemonPID: 1, updatedAt: start.addingTimeInterval(offset), activeConfig: limit80, smcState: smc(), lastAction: action)
        }
        #expect(DaemonPacing.shouldWriteStatus(previous: nil, next: status(0)))
        #expect(!DaemonPacing.shouldWriteStatus(previous: status(0), next: status(5)))
        #expect(DaemonPacing.shouldWriteStatus(previous: status(0), next: status(5, action: "B")))
        #expect(DaemonPacing.shouldWriteStatus(previous: status(0), next: status(15)))
    }

    @Test("Fan speed decoding for Apple Silicon and Intel")
    func fanDecoding() {
        #expect(SMCController.decodeRPM(type: "flt ", bytes: [0x00, 0x00, 0xFA, 0x44]) == 2000)
        #expect(SMCController.decodeRPM(type: "fpe2", bytes: [0x1F, 0x40]) == 2000)
        #expect(SMCController.decodeRPM(type: "flt ", bytes: [0, 0]) == nil)
        #expect(SMCController.decodeRPM(type: "ui8 ", bytes: [1]) == nil)
        #expect(SMCController.decodeRPM(type: "flt ", bytes: [0x00, 0x00, 0x80, 0x7F]) == nil) // infinity
    }

    @Test("Power flow uses measurements and never invents the adapter's draw")
    func powerFlow() throws {
        let charging = try #require(PowerFlow.compute(voltageVolts: 12, amperageMilliamps: 2000, externalConnected: true, inputMilliwatts: 40_000, loadMilliwatts: 15_000))
        #expect(charging == PowerFlow(adapterWatts: 40, systemWatts: 15, batteryWatts: 24, isMeasured: true))

        let onBattery = try #require(PowerFlow.compute(voltageVolts: 12, amperageMilliamps: -1000, externalConnected: false, inputMilliwatts: nil, loadMilliwatts: nil))
        #expect(onBattery.adapterWatts == 0 && onBattery.systemWatts == 12 && onBattery.batteryWatts == -12)

        let derived = try #require(PowerFlow.compute(voltageVolts: 12, amperageMilliamps: 1000, externalConnected: true, inputMilliwatts: 30_000, loadMilliwatts: nil))
        #expect(derived.systemWatts == 18 && !derived.isMeasured)

        // Real M1 Pro fast-charge reading where SystemLoad (150.5 W) contradicts SystemPowerIn (126.2 W) + Battery (106.8 W).
        let fastCharge = try #require(PowerFlow.compute(
            voltageVolts: 12.047, amperageMilliamps: 8866, externalConnected: true,
            inputMilliwatts: 126_234, loadMilliwatts: 150_498
        ))
        #expect(!fastCharge.isMeasured)
        #expect(fastCharge.adapterWatts == 126.234)
        #expect(fastCharge.systemWatts > 18 && fastCharge.systemWatts < 21)
        #expect(abs(fastCharge.adapterWatts - (fastCharge.systemWatts + fastCharge.batteryWatts)) < 0.01)

        #expect(PowerFlow.compute(voltageVolts: 12, amperageMilliamps: 1000, externalConnected: true, inputMilliwatts: nil, loadMilliwatts: nil) == nil)
        #expect(PowerFlow.compute(voltageVolts: 12, amperageMilliamps: 1000, externalConnected: true, inputMilliwatts: -5, loadMilliwatts: 9_999_999) == nil)
    }

    @Test("Battery history keeps 90 days and one sample per six hours")
    func historyRing() throws {
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        func sample(_ hours: Double) -> BatteryHistorySample { BatteryHistorySample(snapshot: battery(80, at: start.addingTimeInterval(hours * 3600))) }

        let first = try #require(BatteryHistory.appending(sample(0), to: []))
        #expect(BatteryHistory.appending(sample(5), to: first) == nil)
        #expect(BatteryHistory.appending(sample(6), to: first)?.count == 2)

        var all: [BatteryHistorySample] = []
        for step in 0..<400 { all = BatteryHistory.appending(sample(Double(step) * 6), to: all) ?? all }
        #expect(all.count == 90 * 4 + 1)
        #expect(all == all.sorted { $0.date < $1.date })
        // A sample from a clock that ran ahead does not block recording.
        #expect(BatteryHistory.appending(sample(12), to: [sample(9000)])?.count == 1)
        #expect(BatteryHistory.merged([sample(0), sample(12)], [sample(1), sample(24)]).count == 3)
    }

    @Test("Battery history survives a round trip and a damaged file")
    func historyFile() throws {
        let box = try Sandbox()
        let file = box.url.appendingPathComponent("nested/history.json")
        #expect(BatteryHistory.record(battery(80), to: file))
        #expect(!BatteryHistory.record(battery(81), to: file))
        #expect(BatteryHistory.load(from: file).count == 1)
        try Data("not json".utf8).write(to: file)
        #expect(BatteryHistory.load(from: file).isEmpty)
        #expect(BatteryHistory.record(battery(82), to: file))
    }
}
