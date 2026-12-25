import Foundation
import Testing
@testable import SharedCore

/// Deterministic in-memory mock SMC transport for testing partial writes, bad read-back,
/// retry, rollback, capability profiles, and macOS 26.4+ without touching live AppleSMC.
final class MockSMCTransport: SMCTransport, @unchecked Sendable {
    private let lock = NSLock()
    var keys: [String: (dataType: String, size: Int, writable: Bool, bytes: [UInt8])]
    var failingWriteKeys: Set<String> = []
    /// Keys whose write returns OK but hardware silently ignores the value (bad read-back).
    var stickyReadBackKeys: Set<String> = []
    var writtenLog: [(key: String, bytes: [UInt8])] = []
    var openCount: Int = 0
    var model: String
    var version: OperatingSystemVersion
    var build: String

    init(
        keys: [String: (dataType: String, size: Int, writable: Bool, bytes: [UInt8])] = [
            "CHTE": ("ui32", 4, true, [0x00, 0x00, 0x00, 0x00]),
            "CH0B": ("hex_", 1, true, [0x00]),
            "CH0C": ("hex_", 1, true, [0x00]),
            "CHIE": ("hex_", 1, true, [0x00]),
            "CH0I": ("ui8 ", 1, true, [0x00]),
            "ACLC": ("ui8 ", 1, true, [0x00])
        ],
        model: String = "MacBookPro18,1",
        version: OperatingSystemVersion = OperatingSystemVersion(majorVersion: 15, minorVersion: 6, patchVersion: 0),
        build: String = "24G84"
    ) {
        self.keys = keys
        self.model = model
        self.version = version
        self.build = build
    }

    func open() -> (kr: Int32, handle: UInt32) {
        lock.lock()
        openCount += 1
        lock.unlock()
        return (0, 42)
    }

    func close(_ handle: UInt32) {}

    func readKey(handle: UInt32, name: String) -> SMCKeySnapshot {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = keys[name] else {
            return SMCKeySnapshot(
                key: name, exists: false, dataType: "", dataSize: 0, attributesHex: "0x00",
                valueHex: "", isWritable: false, rawBytes: [], kernReturn: 0, smcResult: 132
            )
        }
        return SMCKeySnapshot(
            key: name,
            exists: true,
            dataType: entry.dataType,
            dataSize: entry.size,
            attributesHex: entry.writable ? "0xd4" : "0x80",
            valueHex: entry.bytes.map { String(format: "%02x", $0) }.joined(separator: " "),
            isWritable: entry.writable,
            rawBytes: entry.bytes,
            kernReturn: 0,
            smcResult: 0
        )
    }

    func writeKey(handle: UInt32, name: String, bytes: [UInt8]) -> SMCWriteKeyOutcome {
        lock.lock()
        defer { lock.unlock() }
        writtenLog.append((name, bytes))
        let hex = bytes.map { String(format: "%02x", $0) }.joined(separator: " ")
        if failingWriteKeys.contains(name) {
            return SMCWriteKeyOutcome(
                key: name, attemptedBytesHex: hex, success: false,
                kernReturn: -536870212, kernReturnHex: "0xe00002bc", smcResult: 133, message: "Mock failure"
            )
        }
        if var entry = keys[name], !stickyReadBackKeys.contains(name) {
            entry.bytes = bytes
            keys[name] = entry
        }
        return SMCWriteKeyOutcome(
            key: name, attemptedBytesHex: hex, success: true,
            kernReturn: 0, kernReturnHex: "0x0", smcResult: 0, message: "OK"
        )
    }

    func hardwareModel() -> String { model }
    func osVersion() -> OperatingSystemVersion { version }
    func osBuild() -> String { build }
}

@Suite("Stage D: AppleSMC & battery safety regressions")
struct StageDBatterySMCTests {

    // MARK: - 1. Thermal pause & sleep / exit explicit state

    @Test("beforeSleep explicitly clears charging inhibit when limit is off or keepLimitDuringSleep is false (thermal pause cannot stay stuck)")
    func beforeSleepClearsThermalPause() {
        var cfg = BatteryLimitConfig(enabled: false)
        cfg.heatProtectionEnabled = true

        let plan = PowerTransitionPolicy.beforeSleep(
            config: cfg,
            smcState: smc(charging: true, adapter: false),
            wasHeatPaused: true
        )
        #expect(plan.inhibitCharging == false, "beforeSleep must explicitly release charging inhibit, never nil")
        #expect(plan.led == .auto)
        #expect(!plan.holdDuringDarkWake)
        #expect(plan.summary?.contains("тепловая пауза") == true)

        var cfgNoSleep = BatteryLimitConfig(enabled: true, limitPercent: 80, keepLimitDuringSleep: false)
        cfgNoSleep.heatProtectionEnabled = true
        let plan2 = PowerTransitionPolicy.beforeSleep(
            config: cfgNoSleep,
            smcState: smc(charging: true, adapter: true),
            wasHeatPaused: true
        )
        #expect(plan2.inhibitCharging == false)
        #expect(plan2.restoreAdapter == true)
        #expect(plan2.led == .auto)
        #expect(!plan2.holdDuringDarkWake)

        // When limit is active and keepLimitDuringSleep == true, Dark Wake gate IS enabled
        let holdPlan = PowerTransitionPolicy.beforeSleep(
            config: BatteryLimitConfig(enabled: true, limitPercent: 80, keepLimitDuringSleep: true),
            smcState: smc(charging: true, adapter: false)
        )
        #expect(holdPlan.inhibitCharging == true)
        #expect(holdPlan.holdDuringDarkWake)
    }

    // MARK: - 2. Partial SMC write failure & read-back confirmation (no anySuccess!)

    @Test("Partial charging write failure returns success == false and rolls back written keys")
    func partialChargingWriteRollsBack() {
        let mock = MockSMCTransport()
        mock.failingWriteKeys = ["CH0B"] // CHTE & CH0C succeed, CH0B fails!

        let report = SMCController.setChargingInhibited(true, transport: mock, maxRetries: 1)
        #expect(!report.success, "Partial write must NEVER report success via anySuccess")
        #expect(report.rolledBack)
        #expect(report.errorMessage?.contains("CH0B") == true)
        // Rollback cleared CHTE and CH0C back to 0x00!
        #expect(report.stateAfter?.chargingInhibited == false)
        #expect(mock.keys["CHTE"]?.bytes == [0x00, 0x00, 0x00, 0x00])
        #expect(mock.keys["CH0C"]?.bytes == [0x00])
    }

    @Test("Re-enabling charging fails when read-back still shows chargingInhibited == true")
    func badReadBackIsDetectedOnEnableCharging() {
        let mock = MockSMCTransport()
        // Start inhibited
        mock.keys["CHTE"]?.bytes = [0x01, 0x00, 0x00, 0x00]
        mock.stickyReadBackKeys = ["CHTE"] // write reports OK, but hardware refuses to clear!

        let report = SMCController.setChargingInhibited(false, transport: mock, maxRetries: 1)
        #expect(!report.success)
        #expect(report.stateAfter?.chargingInhibited == true)
        #expect(report.errorMessage?.contains("не подтвердило") == true)
    }

    @Test("Successful charging inhibit and release are confirmed by read-back")
    func fullChargingWriteAndReleaseConfirmed() {
        let mock = MockSMCTransport()

        let inhibit = SMCController.setChargingInhibited(true, transport: mock, maxRetries: 0)
        #expect(inhibit.success)
        #expect(inhibit.stateAfter?.chargingInhibited == true)

        let release = SMCController.setChargingInhibited(false, transport: mock, maxRetries: 0)
        #expect(release.success)
        #expect(release.stateAfter?.chargingInhibited == false)
        #expect(release.stateAfter?.adapterInhibited == false)
    }

    @Test("Partial adapter inhibit fails and rolls back CHIE; <= 25% refuses without opening SMC")
    func adapterPartialWriteRollsBackAndCutoffEnforced() {
        let mock = MockSMCTransport()
        let refusedLow = SMCController.setAdapterInhibited(true, currentPercent: 25, transport: mock, maxRetries: 0)
        #expect(!refusedLow.success)
        #expect(mock.writtenLog.isEmpty)

        mock.failingWriteKeys = ["CH0I"]
        let partial = SMCController.setAdapterInhibited(true, currentPercent: 85, transport: mock, maxRetries: 1)
        #expect(!partial.success)
        #expect(partial.rolledBack)
        #expect(partial.stateAfter?.adapterInhibited == false)
        #expect(mock.keys["CHIE"]?.bytes == [0x00])
    }

    @Test("MagSafe LED failure is isolated and does not affect charging control")
    func magsafeLEDFailureIsIsolated() {
        let mock = MockSMCTransport()
        mock.failingWriteKeys = ["ACLC"]

        let charging = SMCController.setChargingInhibited(true, transport: mock, maxRetries: 0)
        let led = SMCController.setMagSafeLED(.green, transport: mock)

        #expect(charging.success)
        #expect(charging.stateAfter?.chargingInhibited == true)
        #expect(!led.success)
        #expect(led.errorMessage != nil)
    }

    // MARK: - 3. Capability Profile & macOS 26.4+ Mode Separation

    @Test("Capability profile only probes existing writable keys and detects macOS 26.4+ native Charge Limit")
    func capabilityProfileAndTahoeMode() {
        let mockTahoe = MockSMCTransport(
            keys: [
                "CHTE": ("ui32", 4, true, [0x00, 0x00, 0x00, 0x00]),
                "CH0B": ("hex_", 1, false, [0x00]), // read-only: must NOT be written!
                "ACLC": ("ui8 ", 1, true, [0x00])
            ],
            model: "Mac16,1",
            version: OperatingSystemVersion(majorVersion: 26, minorVersion: 4, patchVersion: 0),
            build: "25E100"
        )

        let profile = SMCController.probeCapabilityProfile(transport: mockTahoe)
        #expect(profile.hardwareModel == "Mac16,1")
        #expect(profile.supportsNativeOSChargeLimit)
        #expect(profile.chargingKeys == ["CHTE"])
        #expect(profile.adapterKeys.isEmpty)
        #expect(profile.supportsMagSafeLED)
        #expect(mockTahoe.writtenLog.isEmpty, "Probing capability profile must be strictly read-only")

        // Writing charging inhibit only touches CHTE, never read-only CH0B or missing CH0C
        let write = SMCController.setChargingInhibited(true, transport: mockTahoe, maxRetries: 0)
        #expect(write.success)
        #expect(mockTahoe.writtenLog.map(\.key) == ["CHTE"])

        // Version boundary checks
        #expect(!SMCCapabilityProfile.supportsNativeChargeLimit(version: .init(majorVersion: 15, minorVersion: 6, patchVersion: 0)))
        #expect(!SMCCapabilityProfile.supportsNativeChargeLimit(version: .init(majorVersion: 26, minorVersion: 3, patchVersion: 9)))
        #expect(SMCCapabilityProfile.supportsNativeChargeLimit(version: .init(majorVersion: 26, minorVersion: 4, patchVersion: 0)))
        #expect(SMCCapabilityProfile.supportsNativeChargeLimit(version: .init(majorVersion: 27, minorVersion: 0, patchVersion: 0)))

        // In Apple Native mode on macOS 26.4+, limiter engine never requests SMC inhibit
        var nativeCfg = BatteryLimitConfig(enabled: true, limitPercent: 80, controlMode: .appleNative)
        nativeCfg.heatProtectionEnabled = true
        let nativeAction = BatteryLimiterEngine.evaluate(
            config: nativeCfg,
            snapshot: battery(95, celsius: 41),
            smcState: smc(),
            supportsNativeOSChargeLimit: true
        )
        #expect(!nativeAction.shouldInhibitCharging)
        #expect(!nativeAction.shouldInhibitAdapter)
        #expect(nativeAction.desiredMagSafeLED == .auto)

        // In Advanced SMC mode on macOS 26.4+, user explicitly opted in -> SMC limit works
        let advCfg = BatteryLimitConfig(enabled: true, limitPercent: 80, controlMode: .advancedSMC)
        let advAction = BatteryLimiterEngine.evaluate(
            config: advCfg,
            snapshot: battery(90),
            smcState: smc(),
            supportsNativeOSChargeLimit: true
        )
        #expect(advAction.shouldInhibitCharging)
    }

    // MARK: - 4. Daemon Self-Cleanup & Protocol Versioning

    @Test("Daemon app-presence tracker requires consecutive misses so atomic upgrades never trigger self-cleanup")
    func daemonSelfCleanupTracker() {
        var tracker = DaemonAppPresenceTracker(requiredConsecutiveMisses: 2)
        let c1 = tracker.recordCheck(appExists: true)
        // Transient single miss (e.g., atomic upgrade swap) does NOT trigger cleanup
        let c2 = tracker.recordCheck(appExists: false)
        let c3 = tracker.recordCheck(appExists: true)
        #expect([c1, c2, c3] == [false, false, false])
        #expect(tracker.consecutiveMisses == 0)

        // Two consecutive misses trigger self-cleanup
        let m1 = tracker.recordCheck(appExists: false)
        let m2 = tracker.recordCheck(appExists: false)
        #expect(!m1)
        #expect(m2)
    }

    @Test("Daemon protocol version is decoupled from UI version and old status JSON decodes cleanly")
    func daemonProtocolVersioningAndCompatibility() throws {
        #expect(!AppVersion.daemonProtocolVersion.isEmpty)
        #expect(AppVersion.daemonProtocolVersion != AppVersion.current)

        let legacyStatusJSON = """
        {
            "daemonRunning": true,
            "daemonPID": 123,
            "updatedAt": "2026-12-22T23:21:46Z",
            "activeConfig": {"enabled": true, "limitPercent": 80},
            "smcState": {"keys": [], "chargingInhibited": false, "adapterInhibited": false, "supportedMethods": ["CHTE"]},
            "lastAction": "OK",
            "daemonVersion": "3.1.2"
        }
        """
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let decoded = try dec.decode(BatteryDaemonStatus.self, from: Data(legacyStatusJSON.utf8))
        #expect(decoded.daemonProtocolVersion == nil)
        #expect(decoded.ledError == nil)
        #expect(decoded.activeConfig.controlMode == .advancedSMC)
    }
}
