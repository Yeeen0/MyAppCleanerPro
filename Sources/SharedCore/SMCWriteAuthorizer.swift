import Foundation

/// Explicit intent for every AppleSMC write across CLI, daemon, sleep/wake/exit, missing-app, and uninstall (`#04`, `#05`).
public enum SMCWriteIntent: Equatable, Sendable {
    case inhibitCharging
    case releaseCharging
    case inhibitAdapter(percent: Int?)
    case releaseAdapter
    case setLED(MagSafeLEDMode)
}

/// Decision returned by `SMCWriteAuthorizer` before any SMC write call may touch hardware.
public enum SMCWriteAuthorization: Equatable, Sendable {
    /// Hardware write is permitted.
    case allow
    /// No hardware write is needed (steady read-only / already in desired state).
    case skipNoOp
    /// Hardware write is forbidden by safety or read-only policy.
    case deny(String)

    public var isAllowed: Bool { self == .allow }
}

/// Compatibility state of an installed `com.appcleanerpro.batteryd` daemon (`#06`).
public enum DaemonCompatibilityState: Equatable, Sendable {
    case notInstalled
    case compatibleV3
    case incompatibleProtocol(installedProtocol: String?, installedVersion: String?)
    case staleOrUnresponsive

    public var allowsControl: Bool {
        switch self {
        case .notInstalled, .compatibleV3:
            return true
        case .incompatibleProtocol, .staleOrUnresponsive:
            return false
        }
    }

    public var requiresUserAction: Bool {
        !allowsControl
    }

    public static func evaluate(
        daemonInstalled: Bool,
        status: BatteryDaemonStatus?,
        now: Date = Date(),
        freshnessWindow: TimeInterval = 25
    ) -> DaemonCompatibilityState {
        guard daemonInstalled else { return .notInstalled }
        guard let status else { return .staleOrUnresponsive }
        let age = now.timeIntervalSince(status.updatedAt)
        let isFresh = status.daemonRunning && age >= -5 && age < freshnessWindow
        guard isFresh else {
            if let proto = status.daemonProtocolVersion, proto != BatteryDaemonStatus.currentProtocolVersion {
                return .incompatibleProtocol(installedProtocol: proto, installedVersion: status.daemonVersion)
            }
            return .staleOrUnresponsive
        }
        guard status.daemonProtocolVersion == BatteryDaemonStatus.currentProtocolVersion else {
            return .incompatibleProtocol(
                installedProtocol: status.daemonProtocolVersion,
                installedVersion: status.daemonVersion
            )
        }
        return .compatibleV3
    }
}

/// Single authoritative gatekeeper for EVERY AppleSMC write across the entire codebase (`#04`, `#05`).
/// Guarantees:
/// - Steady `.observation`, `.noBattery`, and `.checking` modes produce ZERO SMC writes.
/// - `.appleNative` performs ZERO control writes, and ONLY allows releasing an active own hold
///   (adapter first, then charging, then LED `.auto`) during transition out of Advanced SMC.
/// - `.lostKeysTransition` allows ONLY releasing an active adapter inhibit when adapter keys exist.
/// - `.inhibitAdapter` is strictly refused at charge `<= 25%` or unknown (`nil`).
public enum SMCWriteAuthorizer {
    public static func authorize(
        intent: SMCWriteIntent,
        assessment: BatteryCapabilityAssessment,
        smcState: SMCChargingState,
        profile: SMCCapabilityProfile,
        ownsActiveHold: Bool = false
    ) -> SMCWriteAuthorization {
        switch assessment.mode {
        case .noBattery:
            return .deny("На этом Mac нет встроенной батареи — запись в AppleSMC запрещена.")

        case .checking(let reason):
            return .deny("AppleSMC проверяется (\(reason)) — запись временно заблокирована.")

        case .observation:
            // Steady read-only observation mode: strictly ZERO writes!
            switch intent {
            case .releaseCharging, .releaseAdapter, .setLED(.auto):
                return .skipNoOp
            default:
                return .deny("Режим наблюдения (read-only): запись в AppleSMC отключена.")
            }

        case .appleNative:
            // In Apple Native mode, never write new limits. ONLY allow releasing an active hold that remained from Advanced SMC.
            switch intent {
            case .releaseAdapter:
                if smcState.adapterInhibited && profile.supportsAdapterControl {
                    return .allow
                }
                return .skipNoOp
            case .releaseCharging:
                if smcState.chargingInhibited && profile.supportsSMCChargingControl {
                    return .allow
                }
                return .skipNoOp
            case .setLED(.auto):
                if ownsActiveHold && profile.supportsMagSafeLED && smcState.magsafeLEDMode == .green {
                    return .allow
                }
                return .skipNoOp
            default:
                return .deny("Активен системный режим macOS (Apple Native) — AppCleaner Pro не записывает в SMC.")
            }

        case .lostKeysTransition:
            // Charging keys disappeared while SMC still reports active hold: ONLY allow safe adapter restore via writable adapter key.
            switch intent {
            case .releaseAdapter:
                if smcState.adapterInhibited && profile.supportsAdapterControl {
                    return .allow
                }
                return .skipNoOp
            case .releaseCharging, .setLED(.auto):
                return .skipNoOp
            default:
                return .deny("Ключи зарядки недоступны — разрешено только безопасное восстановление питания адаптера.")
            }

        case .advancedSMC:
            switch intent {
            case .inhibitCharging, .releaseCharging:
                guard profile.supportsSMCChargingControl else {
                    return .deny("Ключи управления зарядкой AppleSMC недоступны для записи.")
                }
                return .allow

            case .inhibitAdapter(let percent):
                guard assessment.allowsAdapterControl && profile.supportsAdapterControl else {
                    return .deny("Управление адаптером (CHIE/CH0I) недоступно на этом Mac.")
                }
                guard SMCSafetyPolicy.mayInhibitAdapter(percent: percent) else {
                    return .deny(SMCSafetyPolicy.adapterRefusalMessage(percent: percent))
                }
                return .allow

            case .releaseAdapter:
                guard profile.supportsAdapterControl else {
                    return .skipNoOp
                }
                return smcState.adapterInhibited ? .allow : .skipNoOp

            case .setLED:
                guard assessment.allowsMagSafeLED && profile.supportsMagSafeLED else {
                    return .deny("Управление индикатором MagSafe (ACLC) недоступно на этом Mac.")
                }
                return .allow
            }
        }
    }
}
