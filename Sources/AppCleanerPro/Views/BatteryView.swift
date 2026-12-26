import SwiftUI
import SharedCore

/// AppCleaner Pro v4.0 Battery screen matching Astra's `Power-Dark.png` and `Monitor-Light.png`:
/// calm headline + single primary action, horizontal power-flow instrument, real-dot history chart,
/// compact Health/Status card, and clean read-only Observation mode whenever SMC charging keys are absent.
struct BatteryView: View {
    var battery: BatteryService
    var store: ScannerStore

    @State private var showLimitSheet: Bool = false
    @State private var showDiagnostics: Bool = false
    @State private var showPowerCompare: Bool = false
    @State private var extendedRange: Bool = false

    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var sliderMin: Double { extendedRange ? 50 : 80 }
    private var presets: [Int] { extendedRange ? [50, 60, 70, 80, 90, 100] : [80, 85, 90, 95, 100] }

    var body: some View {
        let palette = AppPalette.resolve(scheme: scheme, contrast: contrast)

        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header(palette: palette)

                if let err = battery.lastError, !err.isEmpty {
                    banner(icon: "exclamationmark.triangle.fill", color: palette.irreversible, text: err)
                } else if let ledErr = battery.ledError, !ledErr.isEmpty {
                    banner(icon: "lightbulb.slash", color: palette.review, text: "Индикатор MagSafe: \(ledErr)")
                }

                // #06: ALWAYS show incompatible/stale daemon banner even in read-only observation mode!
                if battery.daemonInstalled && battery.daemonCompatibility.requiresUserAction {
                    daemonUpdateBanner(palette: palette)
                }

                // #20: Keep macOS 26.4+ Apple Native / Advanced SMC switcher ABOVE the conditional drawer
                // so switching to Native never hides the way back to Advanced SMC!
                if battery.capabilityProfile.supportsNativeOSChargeLimit && battery.assessment.mode != .noBattery {
                    controlModeCard(palette: palette)
                }

                if battery.assessment.mode == .noBattery {
                    noBatteryCard(palette: palette)
                } else {
                    PowerFlowCard(battery: battery)

                    HStack(alignment: .top, spacing: 16) {
                        BatteryHistoryCard(battery: battery)
                            .frame(maxWidth: .infinity)
                        statusCard(palette: palette)
                            .frame(width: 286)
                    }

                    if showLimitSheet && battery.canControlBattery {
                        advancedControlDrawer(palette: palette)
                    }

                    if showDiagnostics {
                        diagnosticsDrawer(palette: palette)
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 1080, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .onAppear {
            if battery.config.limitPercent < 80 { extendedRange = true }
            battery.beginLiveUpdates()
        }
        .onDisappear { battery.endLiveUpdates() }
        .sheet(isPresented: $showPowerCompare) {
            PowerComparisonSheet(battery: battery)
        }
    }

    // MARK: - Header

    private func header(palette: AppPalette) -> some View {
        let pct = battery.snapshot?.currentCapacity ?? 0
        let headline: String = {
            switch battery.assessment.mode {
            case .noBattery:
                return "Нет встроенной батареи"
            case .checking:
                return battery.snapshot != nil ? "\(pct) % · Проверка SMC" : "Проверка батареи"
            case .lostKeysTransition:
                return "\(pct) % · Проверяем питание"
            case .observation, .appleNative, .advancedSMC:
                if battery.isHeatPaused { return "\(pct) % · Тепловая пауза" }
                if battery.smcState.adapterInhibited { return "\(pct) % · Разрядка до \(battery.config.limitPercent) %" }
                if battery.smcState.chargingInhibited { return "\(pct) % · Пауза на \(battery.config.limitPercent) %" }
                if battery.snapshot?.isCharging == true { return "\(pct) % · Заряжается" }
                if battery.snapshot?.externalConnected == true { return "\(pct) % · От сети" }
                return "\(pct) % · От батареи"
            }
        }()

        return HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text(headline)
                    .font(DesignMetrics.screenTitleFont.monospacedDigit())
                    .foregroundStyle(palette.ink)
                Text(battery.assessment.modeSubtitle)
                    .font(.subheadline)
                    .foregroundStyle(palette.muted)
            }
            Spacer()
            HStack(spacing: 10) {
                if battery.assessment.mode != .noBattery {
                    Button("Сравнить адаптеры…") {
                        showPowerCompare = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .help("Парный замер двух блоков питания по 60 с (только чтение)")
                }
                if battery.canControlBattery {
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            showLimitSheet.toggle()
                        }
                    } label: {
                        Text(showLimitSheet ? "Скрыть настройки" : "Изменить лимит…")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                } else if battery.assessment.mode != .noBattery {
                    Button("Настройки батареи…") {
                        SystemSettings.openBattery()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                }
            }
        }
    }

    private func banner(icon: String, color: Color, text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(color)
            Text(text).font(.caption.weight(.medium))
            Spacer()
        }
        .padding(12)
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: DesignMetrics.radiusControl, style: .continuous))
    }

    private func daemonUpdateBanner(palette: AppPalette) -> some View {
        let title: String
        let detail: String
        switch battery.daemonCompatibility {
        case .incompatibleProtocol(let proto, let ver):
            title = "Несовместимый фоновый сервис (протокол \(proto ?? "старый"), версия \(ver ?? "?"))"
            detail = "Управление заблокировано до обновления сервиса до протокола v\(BatteryDaemonStatus.currentProtocolVersion) (SHA-256 staging, единый SMC-авторизатор и read-only защита)."
        case .staleOrUnresponsive:
            title = "Фоновый сервис батареи установлен, но не отвечает"
            detail = "Управление лимитом заблокировано до подтверждения свежего статуса сервиса v\(BatteryDaemonStatus.currentProtocolVersion). Переустановите или удалите службу."
        case .notInstalled, .compatibleV3:
            title = "Требуется обновление фонового сервиса (v\(BatteryDaemonStatus.currentProtocolVersion))"
            detail = "Проверяет SHA-256 перед установкой и соблюдает read-only режим."
        }
        return CardSurface(padding: 14, highlightColor: palette.review) {
            HStack(spacing: 12) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.title3)
                    .foregroundStyle(palette.review)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                    Text(detail)
                        .font(DesignMetrics.metaFont)
                        .foregroundStyle(palette.muted)
                }
                Spacer()
                Button("Удалить сервис", role: .destructive) { battery.uninstallDaemon() }
                    .controlSize(.small)
                    .disabled(battery.isWorking)
                if battery.assessment.allowsSMCWrites {
                    Button("Обновить сервис") { battery.installDaemon() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(battery.isWorking)
                }
            }
        }
    }

    private func controlModeCard(palette: AppPalette) -> some View {
        CardSurface(padding: 14) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Режим управления зарядкой на macOS 26.4+")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.ink)
                    Text("Можно свободно переключаться между системным лимитом Apple Native и расширенным режимом SMC.")
                        .font(DesignMetrics.metaFont)
                        .foregroundStyle(palette.muted)
                }
                Spacer()
                Picker("", selection: Binding(
                    get: { battery.config.controlMode },
                    set: { mode in
                        battery.updateConfig(allowModeSwitchOnly: true) { $0.controlMode = mode }
                    }
                )) {
                    ForEach(BatteryControlMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 280)
                .disabled(!battery.canSwitchControlMode)
            }
        }
    }

    private func noBatteryCard(palette: AppPalette) -> some View {
        CardSurface(padding: 24) {
            HStack(spacing: 20) {
                AppArtworkView(id: "04-Cell", fallbackSymbol: "powerplug", size: 88)
                VStack(alignment: .leading, spacing: 6) {
                    Text("На этом Mac нет встроенной батареи")
                        .font(.headline)
                        .foregroundStyle(palette.ink)
                    Text(battery.assessment.explanation)
                        .font(.subheadline)
                        .foregroundStyle(palette.muted)
                }
                Spacer()
            }
        }
    }

    // MARK: - Status Card (Right Column)

    private func statusCard(palette: AppPalette) -> some View {
        let snap = battery.snapshot
        return CardSurface(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Состояние")
                    .font(.headline)
                    .foregroundStyle(palette.ink)

                if let snap {
                    let preciseHealth: Double = snap.designCapacity > 0
                        ? min(100.0, Double(snap.nominalChargeCapacity) / Double(snap.designCapacity) * 100.0)
                        : Double(snap.healthPercent)
                    VStack(spacing: 10) {
                        statusRow("Ёмкость", String(format: "%.1f %%", preciseHealth), palette: palette)
                        statusRow("Циклы", "\(snap.cycleCount)", palette: palette)
                        statusRow("Температура", snap.temperatureCelsius > 0 ? String(format: "%.1f °C", snap.temperatureCelsius) : "—", palette: palette)
                        if let aw = snap.adapterWatts, aw > 0 {
                            statusRow("Адаптер", "\(aw) Вт", palette: palette)
                        }
                        if battery.assessment.allowsSMCWrites && battery.daemonRunning {
                            statusRow("Сервис", "Активен (PID \(battery.daemonPID))", palette: palette)
                        }
                    }
                }

                Spacer(minLength: 8)
                Divider()

                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        showDiagnostics.toggle()
                    }
                } label: {
                    HStack {
                        Text(battery.assessment.allowsSMCWrites ? "Диагностика зарядки" : "Что доступно на этом Mac")
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Image(systemName: showDiagnostics ? "chevron.up" : "arrow.right")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(palette.actionInk)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func statusRow(_ label: String, _ value: String, palette: AppPalette) -> some View {
        HStack {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(palette.muted)
            Spacer()
            Text(value)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(palette.ink)
        }
    }

    // MARK: - Advanced SMC Control Drawer (ONLY shown when allowsSMCWrites == true)

    private func advancedControlDrawer(palette: AppPalette) -> some View {
        let limitBinding = Binding<Double>(
            get: { Double(battery.config.limitPercent) },
            set: { val in battery.updateConfig { $0.limitPercent = Int(val.rounded()) } }
        )

        return CardSurface(padding: 20) {
            VStack(alignment: .leading, spacing: 16) {
                Toggle(isOn: Binding(
                    get: { battery.config.enabled },
                    set: { val in battery.updateConfig { $0.enabled = val } }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Ограничить максимальный заряд батареи").font(.headline)
                        Text("При достижении порога зарядка аппаратно останавливается, и Mac питается напрямую от сети.")
                            .font(DesignMetrics.metaFont).foregroundStyle(palette.muted)
                    }
                }
                .toggleStyle(.switch)

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Порог зарядки:").font(.subheadline.weight(.semibold))
                        Spacer()
                        Text("\(battery.config.limitPercent) %")
                            .font(.system(size: 20, weight: .bold).monospacedDigit())
                            .foregroundStyle(palette.actionInk)
                    }
                    Slider(value: limitBinding, in: sliderMin...100, step: 1) { editing in
                        if !editing {
                            SoundEngine.shared.trigger(
                                .limit,
                                operationID: "limit-slider:\(battery.config.limitPercent):\(Int(Date().timeIntervalSince1970))",
                                settings: store.settings
                            )
                        }
                    }
                    .disabled(!battery.config.enabled)

                    HStack(spacing: 8) {
                        ForEach(presets, id: \.self) { preset in
                            Button("\(preset) %") {
                                battery.updateConfig {
                                    $0.enabled = preset < 100
                                    $0.limitPercent = preset
                                    $0.topUpOnce = false
                                }
                                SoundEngine.shared.trigger(
                                    .limit,
                                    operationID: "limit-preset:\(preset):\(Int(Date().timeIntervalSince1970))",
                                    settings: store.settings
                                )
                            }
                            .buttonStyle(.bordered)
                            .tint(battery.config.limitPercent == preset && battery.config.enabled ? palette.actionFill : nil)
                            .controlSize(.small)
                        }
                        Spacer()
                        Toggle("50–79 %", isOn: $extendedRange)
                            .font(.caption)
                            .toggleStyle(.checkbox)
                    }
                }

                Divider()

                HStack(spacing: 12) {
                    Button {
                        battery.updateConfig { $0.topUpOnce.toggle() }
                    } label: {
                        Label(battery.config.topUpOnce ? "Отменить дозарядку до 100 %" : "Дозарядить до 100 % один раз", systemImage: "bolt.circle")
                    }
                    .buttonStyle(.bordered)
                    .disabled(!battery.config.enabled)

                    Spacer()

                    if !battery.daemonInstalled {
                        Button("Установить фоновый сервис") { battery.installDaemon() }
                            .buttonStyle(.borderedProminent)
                            .disabled(battery.isWorking)
                    } else {
                        Button("Применить сейчас") { battery.applyLimitOnce() }
                            .buttonStyle(.bordered)
                            .disabled(battery.isWorking)
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: 10) {
                    HeatProtectionControl(battery: battery)

                    if battery.assessment.allowsAdapterControl {
                        Toggle("Auto-Discharge: разряжать батарею до лимита (отключается ≤ \(SMCSafetyPolicy.adapterCutoffPercent) %)", isOn: Binding(
                            get: { battery.config.allowDischargeToLimit },
                            set: { val in battery.updateConfig { $0.allowDischargeToLimit = val } }
                        ))
                        .font(.subheadline)
                    }

                    if battery.assessment.allowsMagSafeLED {
                        Toggle("Зелёный индикатор MagSafe при удержании заряда", isOn: Binding(
                            get: { battery.config.magsafeGreenLedWhenPaused },
                            set: { val in battery.updateConfig { $0.magsafeGreenLedWhenPaused = val } }
                        ))
                        .font(.subheadline)
                    }

                    Toggle("Сохранять лимит во время сна", isOn: Binding(
                        get: { battery.config.keepLimitDuringSleep },
                        set: { val in battery.updateConfig { $0.keepLimitDuringSleep = val } }
                    ))
                    .font(.subheadline)

                    Toggle("Сохранять паузу при выключении Mac (если лимит уже достигнут)", isOn: Binding(
                        get: { battery.config.keepLimitOnShutdown },
                        set: { val in battery.updateConfig { $0.keepLimitOnShutdown = val } }
                    ))
                    .font(.subheadline)
                }
            }
        }
    }

    // MARK: - Capabilities & SMC Diagnostics Drawer (shows 04-Cell 3D artwork!)

    private func diagnosticsDrawer(palette: AppPalette) -> some View {
        CardSurface(padding: 20) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .center, spacing: 18) {
                    AppArtworkView(id: "04-Cell", fallbackSymbol: "cpu", size: 88)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Что доступно на этом Mac")
                            .font(.headline)
                            .foregroundStyle(palette.ink)
                        Text(battery.assessment.explanation)
                            .font(.subheadline)
                            .foregroundStyle(palette.muted)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("Модель: \(battery.capabilityProfile.hardwareModel) · macOS \(battery.capabilityProfile.osVersion) (\(battery.capabilityProfile.osBuild))")
                            .font(DesignMetrics.metaFont)
                            .foregroundStyle(palette.muted)
                    }
                    Spacer()
                }

                Divider()

                HStack(spacing: 10) {
                    if battery.daemonInstalled {
                        Button("Переустановить сервис") { battery.installDaemon() }
                            .controlSize(.small)
                            .disabled(battery.isWorking)
                        Button("Удалить фоновый сервис", role: .destructive) { battery.uninstallDaemon() }
                            .controlSize(.small)
                            .disabled(battery.isWorking)
                    } else if battery.assessment.allowsSMCWrites {
                        Button("Установить фоновый сервис") { battery.installDaemon() }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(battery.isWorking)
                    }
                    if battery.assessment.allowsSMCWrites {
                        Button("Сбросить SMC") { battery.resetSMC() }
                            .controlSize(.small)
                            .disabled(battery.isWorking)
                    }
                    Spacer()
                    Button("Обновить чтение") { battery.refresh() }
                        .controlSize(.small)
                }

                if !battery.smcState.keys.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Ключи AppleSMC (только чтение)")
                            .font(DesignMetrics.metaFont.weight(.semibold))
                            .foregroundStyle(palette.muted)
                        ForEach(battery.smcState.keys) { key in
                            HStack {
                                Text(key.key)
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                    .frame(width: 54, alignment: .leading)
                                Text(key.exists ? "\(key.dataType) · \(key.dataSize) B" : "не найден")
                                    .font(DesignMetrics.metaFont)
                                    .foregroundStyle(palette.muted)
                                Spacer()
                                Text(key.exists ? "0x\(key.valueHex)" : "—")
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(key.exists ? palette.ink : palette.muted)
                            }
                        }
                    }
                }
            }
        }
    }
}
