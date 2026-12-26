import Foundation
import Testing
@testable import SharedCore

@Suite("v4.0 P0.3: EffectiveBatteryMode, read-only observation & honest write-error reporting")
struct StageP03BatteryCapabilityTests {

    private func makeProfile(
        chargingKeys: [String],
        adapterKeys: [String] = ["CHIE"],
        supportsNative: Bool = false,
        led: Bool = true
    ) -> SMCCapabilityProfile {
        SMCCapabilityProfile(
            hardwareModel: "MacBookPro18,1",
            osVersion: supportsNative ? "26.7" : "15.8",
            osBuild: "26G100",
            supportsNativeOSChargeLimit: supportsNative,
            chargingKeys: chargingKeys,
            adapterKeys: adapterKeys,
            supportsMagSafeLED: led
        )
    }

    private func makeSMC(
        chargingInhibited: Bool = false,
        adapterInhibited: Bool = false,
        openError: String? = nil,
        led: Bool = true
    ) -> SMCChargingState {
        SMCChargingState(
            keys: [],
            chargingInhibited: chargingInhibited,
            adapterInhibited: adapterInhibited,
            supportedMethods: chargingInhibited ? ["CH0B"] : [],
            magsafeLEDMode: .auto,
            supportsMagSafeLED: led,
            openError: openError
        )
    }

    @Test("Missing SMC charging keys enter steady read-only observation mode with zero writes allowed")
    func missingChargingKeysEnterObservation() {
        let profile = makeProfile(chargingKeys: [], adapterKeys: ["CHIE"], supportsNative: true)
        var config = BatteryLimitConfig.default
        config.enabled = true
        config.controlMode = .advancedSMC

        let assessment = BatteryCapabilityResolver.assess(
            hasBattery: true,
            smcState: makeSMC(),
            profile: profile,
            config: config
        )

        #expect(assessment.mode.isObservation)
        #expect(!assessment.allowsSMCWrites)
        #expect(!assessment.allowsAdapterControl)
        #expect(!assessment.allowsMagSafeLED)
    }

    @Test("Vanished charging keys while adapter/charging still inhibited triggers lostKeysTransition")
    func vanishedKeysWhileInhibitedTriggersSafeTransition() {
        let profile = makeProfile(chargingKeys: [], adapterKeys: ["CHIE"])
        let assessment = BatteryCapabilityResolver.assess(
            hasBattery: true,
            smcState: makeSMC(chargingInhibited: false, adapterInhibited: true),
            profile: profile,
            config: .default
        )

        if case .lostKeysTransition = assessment.mode {
            #expect(!assessment.allowsSMCWrites)
            #expect(assessment.allowsAdapterControl)
        } else {
            Issue.record("Expected .lostKeysTransition, got \(assessment.mode)")
        }
    }

    @Test("Transient openError stays in checking mode without claiming keys are unsupported")
    func openErrorStaysChecking() {
        let profile = makeProfile(chargingKeys: [])
        let assessment = BatteryCapabilityResolver.assess(
            hasBattery: true,
            smcState: makeSMC(openError: "AppleSMC busy"),
            profile: profile,
            config: .default
        )

        if case .checking = assessment.mode {
            #expect(!assessment.allowsSMCWrites)
        } else {
            Issue.record("Expected .checking, got \(assessment.mode)")
        }
    }

    @Test("Desktop Mac without battery returns noBattery and forbids SMC writes")
    func desktopNoBattery() {
        let profile = makeProfile(chargingKeys: ["CHTE"])
        let assessment = BatteryCapabilityResolver.assess(
            hasBattery: false,
            smcState: makeSMC(),
            profile: profile,
            config: .default
        )
        #expect(assessment.mode == .noBattery)
        #expect(!assessment.allowsSMCWrites)
    }

    @Test("Apple Native mode on macOS 26.4+ disables SMC writes cleanly")
    func appleNativeDisablesSMCWrites() {
        let profile = makeProfile(chargingKeys: ["CHTE"], supportsNative: true)
        var config = BatteryLimitConfig.default
        config.controlMode = .appleNative
        let assessment = BatteryCapabilityResolver.assess(
            hasBattery: true,
            smcState: makeSMC(),
            profile: profile,
            config: config
        )
        #expect(assessment.mode == .appleNative)
        #expect(!assessment.allowsSMCWrites)
    }

    @Test("Write error NEVER publishes intended 'Удержание' status and reports real read-back state")
    func writeErrorPublishesRealStateNotIntent() {
        let decision = BatteryControlAction(
            shouldInhibitCharging: true,
            shouldInhibitAdapter: false,
            shouldClearTopUp: false,
            statusSummary: "Удержание на 80% — питание напрямую от адаптера"
        )
        let summary = BatteryStatusFormatter.actionSummary(
            decision: decision,
            smcState: makeSMC(chargingInhibited: false),
            writeError: "SMC rejected CH0B"
        )
        #expect(!summary.contains("Удержание на 80%"))
        #expect(summary.contains("Ошибка записи SMC"))
        #expect(summary.contains("обычная зарядка"))
    }
}
