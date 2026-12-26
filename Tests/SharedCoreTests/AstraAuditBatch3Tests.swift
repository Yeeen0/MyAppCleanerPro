import Foundation
import Testing
@testable import SharedCore

@Suite("Astra Audit Batch 3: Unified SMCWriteAuthorizer (#04,#05), DaemonCompatibility v2->v3 (#06), transient battery (#20) & exit hysteresis (#21)")
struct AstraAuditBatch3Tests {

    private func makeProfile(charging: Bool, adapter: Bool, led: Bool, nativeOS: Bool = false) -> SMCCapabilityProfile {
        SMCCapabilityProfile(
            hardwareModel: "MacBookPro18,1",
            osVersion: nativeOS ? "26.4" : "15.6",
            osBuild: "24G84",
            supportsNativeOSChargeLimit: nativeOS,
            chargingKeys: charging ? ["CHTE"] : [],
            adapterKeys: adapter ? ["CHIE", "CH0I"] : [],
            supportsMagSafeLED: led
        )
    }

    @Test("#05: SMCWriteAuthorizer enforces ZERO writes across steady observation, noBattery, and checking modes")
    func steadyReadOnlyModesDenyAllWrites() {
        let smcClean = SMCChargingState(keys: [], chargingInhibited: false, adapterInhibited: false, supportedMethods: [])
        let noKeysProfile = makeProfile(charging: false, adapter: true, led: true)

        let obs = BatteryCapabilityResolver.assess(batteryPresence: .present, smcState: smcClean, profile: noKeysProfile, config: .default)
        let noBat = BatteryCapabilityResolver.assess(batteryPresence: .absent, smcState: smcClean, profile: noKeysProfile, config: .default)
        let checking = BatteryCapabilityResolver.assess(batteryPresence: .transientReadFailure, smcState: smcClean, profile: noKeysProfile, config: .default)

        #expect(obs.mode.isObservation)
        #expect(noBat.mode == .noBattery)
        if case .checking = checking.mode { } else { Issue.record("Transient read failure must map to .checking, not .noBattery") }

        let intents: [SMCWriteIntent] = [.inhibitCharging, .releaseCharging, .inhibitAdapter(percent: 80), .releaseAdapter, .setLED(.green), .setLED(.auto)]
        for assessment in [obs, noBat, checking] {
            for intent in intents {
                let auth = SMCWriteAuthorizer.authorize(intent: intent, assessment: assessment, smcState: smcClean, profile: noKeysProfile)
                #expect(!auth.isAllowed, "Steady \(assessment.mode) must NEVER allow write \(intent)")
            }
        }
    }

    @Test("#04: Switching to Apple Native while Auto-Discharge is active flags requiresHoldReleaseBeforeNative and authorizes verified release ONLY")
    func appleNativeReleasesActiveHoldBeforeSettling() {
        let smcHeld = SMCChargingState(keys: [], chargingInhibited: true, adapterInhibited: true, supportedMethods: ["CHTE", "CHIE"])
        let profile = makeProfile(charging: true, adapter: true, led: true, nativeOS: true)
        var cfg = BatteryLimitConfig.default
        cfg.controlMode = .appleNative

        let assessment = BatteryCapabilityResolver.assess(batteryPresence: .present, smcState: smcHeld, profile: profile, config: cfg)
        #expect(assessment.mode == .appleNative)
        #expect(assessment.requiresHoldReleaseBeforeNative)
        #expect(!assessment.allowsSMCWrites)

        // Release intents are authorized to unwind the existing hold; new inhibit intents are denied!
        #expect(SMCWriteAuthorizer.authorize(intent: .releaseAdapter, assessment: assessment, smcState: smcHeld, profile: profile, ownsActiveHold: true).isAllowed)
        #expect(SMCWriteAuthorizer.authorize(intent: .releaseCharging, assessment: assessment, smcState: smcHeld, profile: profile, ownsActiveHold: true).isAllowed)
        #expect(!SMCWriteAuthorizer.authorize(intent: .inhibitCharging, assessment: assessment, smcState: smcHeld, profile: profile, ownsActiveHold: true).isAllowed)
        #expect(!SMCWriteAuthorizer.authorize(intent: .inhibitAdapter(percent: 90), assessment: assessment, smcState: smcHeld, profile: profile, ownsActiveHold: true).isAllowed)

        // Once hold is released, ZERO writes are authorized in steady Apple Native!
        let smcReleased = SMCChargingState(keys: [], chargingInhibited: false, adapterInhibited: false, supportedMethods: ["CHTE", "CHIE"])
        let steadyNative = BatteryCapabilityResolver.assess(batteryPresence: .present, smcState: smcReleased, profile: profile, config: cfg)
        #expect(!steadyNative.requiresHoldReleaseBeforeNative)
        #expect(SMCWriteAuthorizer.authorize(intent: .releaseAdapter, assessment: steadyNative, smcState: smcReleased, profile: profile, ownsActiveHold: false) == .skipNoOp)
        #expect(SMCWriteAuthorizer.authorize(intent: .releaseCharging, assessment: steadyNative, smcState: smcReleased, profile: profile, ownsActiveHold: false) == .skipNoOp)
    }

    @Test("#05: SMCWriteAuthorizer blocks adapter inhibit at 24%, 25%, and nil even in Advanced SMC")
    func adapterCutoffEnforcedByAuthorizer() {
        let smc = SMCChargingState(keys: [], chargingInhibited: false, adapterInhibited: false, supportedMethods: ["CHTE", "CHIE"])
        let profile = makeProfile(charging: true, adapter: true, led: true)
        let adv = BatteryCapabilityResolver.assess(batteryPresence: .present, smcState: smc, profile: profile, config: .default)
        #expect(adv.mode == .advancedSMC)

        for pct in [nil, 0, 24, 25] as [Int?] {
            let auth = SMCWriteAuthorizer.authorize(intent: .inhibitAdapter(percent: pct), assessment: adv, smcState: smc, profile: profile)
            #expect(!auth.isAllowed)
        }
        #expect(SMCWriteAuthorizer.authorize(intent: .inhibitAdapter(percent: 26), assessment: adv, smcState: smc, profile: profile).isAllowed)
    }

    @Test("#06: DaemonCompatibilityState blocks control on v2, nil protocol, or stale daemon and allows only fresh v3 or notInstalled")
    func daemonCompatibilityGatesProtocolUpgrade() {
        let now = Date()
        let smc = SMCChargingState(keys: [], chargingInhibited: false, adapterInhibited: false, supportedMethods: [])

        let v2Status = BatteryDaemonStatus(
            daemonRunning: true, daemonPID: 100, updatedAt: now, activeConfig: .default, smcState: smc,
            lastAction: "ok", lastError: nil, daemonVersion: "3.1.2", daemonProtocolVersion: "2"
        )
        let nilProtoStatus = BatteryDaemonStatus(
            daemonRunning: true, daemonPID: 100, updatedAt: now, activeConfig: .default, smcState: smc,
            lastAction: "ok", lastError: nil, daemonVersion: "3.0.0", daemonProtocolVersion: nil
        )
        let staleV3Status = BatteryDaemonStatus(
            daemonRunning: true, daemonPID: 100, updatedAt: now.addingTimeInterval(-60), activeConfig: .default, smcState: smc,
            lastAction: "ok", lastError: nil, daemonVersion: "4.0.0", daemonProtocolVersion: BatteryDaemonStatus.currentProtocolVersion
        )
        let freshV3Status = BatteryDaemonStatus(
            daemonRunning: true, daemonPID: 100, updatedAt: now, activeConfig: .default, smcState: smc,
            lastAction: "ok", lastError: nil, daemonVersion: "4.0.0", daemonProtocolVersion: BatteryDaemonStatus.currentProtocolVersion
        )

        #expect(!DaemonCompatibilityState.evaluate(daemonInstalled: true, status: v2Status, now: now).allowsControl)
        #expect(!DaemonCompatibilityState.evaluate(daemonInstalled: true, status: nilProtoStatus, now: now).allowsControl)
        #expect(!DaemonCompatibilityState.evaluate(daemonInstalled: true, status: staleV3Status, now: now).allowsControl)
        #expect(DaemonCompatibilityState.evaluate(daemonInstalled: true, status: freshV3Status, now: now) == .compatibleV3)
        #expect(DaemonCompatibilityState.evaluate(daemonInstalled: false, status: nil, now: now) == .notInstalled)
    }

    @Test("#21: PowerTransitionPolicy.beforeExit never newly triggers charging pause inside hysteresis band when charging was NOT paused")
    func beforeExitDoesNotTriggerNewPauseInHysteresis() {
        var cfg = BatteryLimitConfig.default
        cfg.enabled = true
        cfg.limitPercent = 80
        cfg.hysteresisPercent = 3 // resumePercent = 77
        cfg.keepLimitOnShutdown = true

        let notPaused = SMCChargingState(keys: [], chargingInhibited: false, adapterInhibited: false, supportedMethods: ["CHTE"])
        let alreadyPaused = SMCChargingState(keys: [], chargingInhibited: true, adapterInhibited: false, supportedMethods: ["CHTE"])

        // At 78% (inside 77..80 hysteresis): NOT paused before exit -> must NOT newly inhibit charging on SIGTERM!
        let planNotPaused = PowerTransitionPolicy.beforeExit(config: cfg, percent: 78, smcState: notPaused)
        #expect(!planNotPaused.inhibitCharging)

        // At 78% when ALREADY paused -> preserves existing pause!
        let planAlreadyPaused = PowerTransitionPolicy.beforeExit(config: cfg, percent: 78, smcState: alreadyPaused)
        #expect(planAlreadyPaused.inhibitCharging)

        // At 80% (reached limit) -> preserves pause!
        let planAtLimit = PowerTransitionPolicy.beforeExit(config: cfg, percent: 80, smcState: notPaused)
        #expect(planAtLimit.inhibitCharging)
    }
}
