import Foundation

/// Distinguishes a confirmed absence of an internal battery from a transient IOKit read failure (`#20`).
public enum BatteryPresence: Equatable, Sendable {
    case present
    case absent
    case transientReadFailure
}

/// Derived effective operating mode of Battery & AppleSMC control.
/// Strictly separates OS native Charge Limit (macOS 26.4+) from writable AppleSMC key availability
/// so firmware changes or future macOS versions degrade cleanly into honest observation mode.
public enum EffectiveBatteryMode: Equatable, Sendable {
    /// Initial probe or transient AppleSMC/IOKit open error — do not treat as proof that keys/battery are absent, do not write.
    case checking(reason: String)
    /// Confirmed Mac without an internal battery (e.g. Mac mini / Mac Studio).
    case noBattery
    /// macOS 26.4+ native Charge Limit selected; AppleSMC is left untouched (after any prior hold is verified released).
    case appleNative
    /// Writable AppleSMC charging keys confirmed; full limit/heat/LED control available.
    case advancedSMC
    /// Read-only observation mode: no writable SMC charging keys exist; zero SMC writes performed.
    case observation(reason: String, hasNativeOSLimit: Bool)
    /// Keys became unavailable while SMC still reports active adapter/charging inhibit — perform safe restore once.
    case lostKeysTransition(reason: String)

    public var allowsSMCWrites: Bool {
        self == .advancedSMC
    }

    public var isObservation: Bool {
        if case .observation = self { return true }
        return false
    }
}

public struct BatteryCapabilityAssessment: Equatable, Sendable {
    public let mode: EffectiveBatteryMode
    public let allowsSMCWrites: Bool
    public let allowsAdapterControl: Bool
    public let allowsMagSafeLED: Bool
    /// True when `.appleNative` was chosen while SMC still reports an active inhibit that must be released first (`#04`).
    public let requiresHoldReleaseBeforeNative: Bool
    public let modeSubtitle: String
    public let explanation: String

    public init(
        mode: EffectiveBatteryMode,
        allowsSMCWrites: Bool,
        allowsAdapterControl: Bool,
        allowsMagSafeLED: Bool,
        requiresHoldReleaseBeforeNative: Bool = false,
        modeSubtitle: String,
        explanation: String
    ) {
        self.mode = mode
        self.allowsSMCWrites = allowsSMCWrites
        self.allowsAdapterControl = allowsAdapterControl
        self.allowsMagSafeLED = allowsMagSafeLED
        self.requiresHoldReleaseBeforeNative = requiresHoldReleaseBeforeNative
        self.modeSubtitle = modeSubtitle
        self.explanation = explanation
    }
}

public enum BatteryCapabilityResolver {
    public static func assess(
        hasBattery: Bool,
        smcState: SMCChargingState,
        profile: SMCCapabilityProfile,
        config: BatteryLimitConfig
    ) -> BatteryCapabilityAssessment {
        assess(
            batteryPresence: hasBattery ? .present : .absent,
            smcState: smcState,
            profile: profile,
            config: config
        )
    }

    public static func assess(
        batteryPresence: BatteryPresence,
        smcState: SMCChargingState,
        profile: SMCCapabilityProfile,
        config: BatteryLimitConfig
    ) -> BatteryCapabilityAssessment {
        switch batteryPresence {
        case .absent:
            return BatteryCapabilityAssessment(
                mode: .noBattery,
                allowsSMCWrites: false,
                allowsAdapterControl: false,
                allowsMagSafeLED: false,
                modeSubtitle: "Встроенный аккумулятор не обнаружен",
                explanation: "На этом Mac нет встроенной батареи. Управление зарядкой и фоновый сервис не требуются."
            )
        case .transientReadFailure:
            return BatteryCapabilityAssessment(
                mode: .checking(reason: "Временный сбой чтения AppleSmartBattery"),
                allowsSMCWrites: false,
                allowsAdapterControl: false,
                allowsMagSafeLED: false,
                modeSubtitle: "Проверка телеметрии батареи…",
                explanation: "Встроенная батарея есть, но телеметрия временно не ответила. Запись в SMC приостановлена до следующего чтения."
            )
        case .present:
            break
        }

        if let openError = smcState.openError, !openError.isEmpty {
            return BatteryCapabilityAssessment(
                mode: .checking(reason: openError),
                allowsSMCWrites: false,
                allowsAdapterControl: false,
                allowsMagSafeLED: false,
                modeSubtitle: "Проверка AppleSMC · \(openError)",
                explanation: "Не удалось прочитать AppleSMC. Запись временно приостановлена до успешной проверки."
            )
        }

        if profile.supportsNativeOSChargeLimit && config.controlMode == .appleNative {
            let needsRelease = smcState.adapterInhibited || smcState.chargingInhibited
            return BatteryCapabilityAssessment(
                mode: .appleNative,
                allowsSMCWrites: false,
                allowsAdapterControl: false,
                allowsMagSafeLED: false,
                requiresHoldReleaseBeforeNative: needsRelease,
                modeSubtitle: needsRelease
                    ? "Переход в системный режим macOS — снимаем удержание SMC…"
                    : "Системный режим macOS (Apple Native)",
                explanation: "Ограничением заряда управляет сама macOS (Настройки → Аккумулятор). AppCleaner Pro работает в режиме наблюдения без записи в SMC."
            )
        }

        if !profile.supportsSMCChargingControl {
            let reason = "На этой прошивке (\(profile.hardwareModel), macOS \(profile.osVersion)) ключи управления зарядкой AppleSMC недоступны для записи."
            if smcState.adapterInhibited || smcState.chargingInhibited {
                return BatteryCapabilityAssessment(
                    mode: .lostKeysTransition(reason: reason),
                    allowsSMCWrites: false,
                    allowsAdapterControl: profile.supportsAdapterControl,
                    allowsMagSafeLED: false,
                    modeSubtitle: "Управление приостановлено · Проверяем питание",
                    explanation: "Ключи зарядки перестали отвечать при активном ограничении. Возвращаем питание по доступному каналу и переходим в наблюдение."
                )
            }
            return BatteryCapabilityAssessment(
                mode: .observation(reason: reason, hasNativeOSLimit: profile.supportsNativeOSChargeLimit),
                allowsSMCWrites: false,
                allowsAdapterControl: false,
                allowsMagSafeLED: false,
                modeSubtitle: "Наблюдение / Управление зарядкой через SMC недоступно",
                explanation: profile.supportsNativeOSChargeLimit
                    ? "\(reason) Используйте встроенный лимит 80–100% в Системных настройках macOS. Телеметрия, потоки мощности и история продолжают работать."
                    : "\(reason) Мы не эмулируем лимит отключением адаптера, чтобы не создавать микроциклы разряда. Телеметрия, потоки мощности и история продолжают работать."
            )
        }

        let limitLabel = config.enabled && config.limitPercent < 100 ? "Лимит \(config.limitPercent) %" : "Лимит выключен"
        return BatteryCapabilityAssessment(
            mode: .advancedSMC,
            allowsSMCWrites: true,
            allowsAdapterControl: profile.supportsAdapterControl,
            allowsMagSafeLED: profile.supportsMagSafeLED && smcState.supportsMagSafeLED,
            modeSubtitle: "Расширенный режим SMC / \(limitLabel)",
            explanation: "Доступны аппаратные ключи зарядки: \(profile.chargingKeys.joined(separator: ", ")). Каждая запись проверяется обратным чтением."
        )
    }
}

/// Ensures status text published by daemon/UI ALWAYS reflects real read-back SMC state,
/// never pretending "Удержание на 80%" when a write failed (`C2`).
public enum BatteryStatusFormatter {
    public static func actionSummary(
        decision: BatteryControlAction,
        smcState: SMCChargingState,
        writeError: String?
    ) -> String {
        guard let writeError, !writeError.isEmpty else {
            return decision.statusSummary
        }
        let actual = smcState.chargingInhibited
            ? "Фактически в SMC: зарядка приостановлена"
            : "Фактически в SMC: обычная зарядка"
        return "Ошибка записи SMC: \(writeError). \(actual)."
    }
}
