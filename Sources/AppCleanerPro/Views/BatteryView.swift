import SwiftUI
import SharedCore

struct BatteryView: View {
    var battery: BatteryService

    @State private var extendedRange: Bool = false
    @State private var showSMCDiagnostics: Bool = false

    private var sliderMin: Double { extendedRange ? 50 : 80 }
    private var presets: [Int] { extendedRange ? [50, 60, 70, 80, 90, 100] : [80, 85, 90, 95, 100] }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                if battery.daemonNeedsUpdate {
                    daemonUpdateBanner
                }
                heroChargeCard
                PowerFlowCard(battery: battery)
                controlCard
                telemetryGrid
                BatteryHistoryCard(battery: battery)
                daemonCard
                smcDiagnosticsCard
            }
            .padding(20)
        }
        .onAppear {
            // A limit below 80% needs the wide slider, otherwise the knob would show 80%.
            if battery.config.limitPercent < 80 { extendedRange = true }
            battery.beginLiveUpdates()
        }
        .onDisappear { battery.endLiveUpdates() }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("Батарея и лимит зарядки")
                    .font(.system(size: 28, weight: .bold))
                Text("Аппаратное ограничение зарядки AppleSMC для продления ресурса аккумулятора MacBook.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                battery.refresh()
            } label: {
                Label("Обновить", systemImage: "arrow.clockwise")
            }
        }
    }

    private var daemonUpdateBanner: some View {
        CardSurface(padding: 14) {
            HStack(spacing: 12) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Обновите фоновый сервис (протокол v\(BatteryDaemonStatus.currentProtocolVersion))")
                        .font(.headline)
                    Text("Новая версия закрывает права конфига (0600 вместо 0666), проверяет чтение ключей AppleSMC после записи, снимает тепловую паузу перед сном и самоочищается при удалении приложения.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    battery.installDaemon()
                } label: {
                    Label("Обновить фоновый сервис", systemImage: "lock.open.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .disabled(battery.isWorking)
            }
        }
    }

    private var heroChargeCard: some View {
        let pct = battery.snapshot?.currentCapacity ?? 0
        let limit = battery.config.limitPercent
        let hystFloor = battery.config.resumePercent
        let ext = battery.snapshot?.externalConnected ?? false
        let chg = battery.snapshot?.isCharging ?? false
        let inhibited = battery.smcState.chargingInhibited

        let stateColor: Color = {
            if battery.isHeatPaused { return .orange }
            if inhibited { return .blue }
            if chg { return .green }
            if pct <= 20 { return .red }
            return .orange
        }()

        let powerFlowText: String = {
            if battery.smcState.adapterInhibited {
                return "Питание от батареи (адаптер временно отключён для разрядки до \(limit)%)"
            }
            if battery.isHeatPaused {
                return "Батарея остывает, зарядка продолжится позже"
            }
            if ext && inhibited {
                return "Адаптер ⟶ Mac напрямую (батарея на паузе \(pct)%)"
            }
            if ext && chg {
                return "Адаптер ⟶ Зарядка батареи (\(pct)% → \(limit)%)"
            }
            if ext {
                return "Подключён адаптер питания"
            }
            return "Работа от батареи"
        }()

        return CardSurface {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center, spacing: 18) {
                    ZStack {
                        Circle()
                            .stroke(Color.secondary.opacity(0.18), lineWidth: 10)
                        Circle()
                            .trim(from: 0, to: CGFloat(pct) / 100.0)
                            .stroke(stateColor, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        VStack(spacing: 1) {
                            Text("\(pct)%")
                                .font(.system(size: 26, weight: .bold, design: .rounded))
                            Image(systemName: chg ? "bolt.fill" : (ext ? "powerplug.fill" : "battery.75"))
                                .font(.caption)
                                .foregroundStyle(stateColor)
                        }
                    }
                    .frame(width: 96, height: 96)

                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text(powerFlowText)
                                .font(.headline)
                        }
                        Text(battery.statusMessage)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        FlowLayout(spacing: 8) {
                            if battery.config.enabled {
                                statusPill("Лимит: \(limit)%", color: .blue, icon: "shield.fill")
                            } else {
                                statusPill("Лимит выключен", color: .secondary, icon: "shield.slash")
                            }
                            if battery.config.topUpOnce {
                                statusPill("Дозарядка до 100%", color: .green, icon: "bolt.circle.fill")
                            }
                            if battery.smcState.supportsMagSafeLED {
                                let ledColor: Color = switch battery.smcState.magsafeLEDMode {
                                case .green: .green
                                case .amber: .orange
                                default: .secondary
                                }
                                statusPill("MagSafe LED: \(battery.smcState.magsafeLEDMode.displayName)", color: ledColor, icon: "lightbulb.fill")
                            }
                            if let minS = battery.snapshot?.dailyMinSoc, let maxS = battery.snapshot?.dailyMaxSoc {
                                statusPill("Сегодня: \(minS)%–\(maxS)%", color: .secondary, icon: "chart.line.uptrend.xyaxis")
                            }
                        }
                    }
                    Spacer()
                }

                // Linear bar showing current charge, hysteresis band, and target limit marker.
                GeometryReader { geo in
                    let w = geo.size.width
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.secondary.opacity(0.15))

                        if battery.config.enabled && limit < 100 {
                            let startX = w * CGFloat(hystFloor) / 100.0
                            let bandW = max(2, w * CGFloat(limit - hystFloor) / 100.0)
                            Rectangle()
                                .fill(Color.blue.opacity(0.22))
                                .frame(width: bandW, height: 14)
                                .offset(x: startX)
                        }

                        Capsule()
                            .fill(stateColor.gradient)
                            .frame(width: max(8, w * CGFloat(pct) / 100.0), height: 14)

                        if battery.config.enabled {
                            Rectangle()
                                .fill(Color.primary)
                                .frame(width: 2.5, height: 22)
                                .offset(x: min(w - 3, max(0, w * CGFloat(limit) / 100.0)))
                        }
                    }
                }
                .frame(height: 22)

                HStack {
                    Text("0%").font(.caption2).foregroundStyle(.tertiary)
                    Spacer()
                    if battery.config.enabled && limit < 100 {
                        Text("Зона гистерезиса: \(hystFloor)%–\(limit)%")
                            .font(.caption2)
                            .foregroundStyle(.blue)
                    }
                    Spacer()
                    Text("100%").font(.caption2).foregroundStyle(.tertiary)
                }
            }
        }
    }

    private var controlCard: some View {
        let limitBinding = Binding<Double>(
            get: { Double(battery.config.limitPercent) },
            set: { val in
                let rounded = Int(val.rounded())
                battery.updateConfig { $0.limitPercent = rounded }
            }
        )
        let enabledBinding = Binding<Bool>(
            get: { battery.config.enabled },
            set: { val in battery.updateConfig { $0.enabled = val } }
        )
        let dischargeBinding = Binding<Bool>(
            get: { battery.config.allowDischargeToLimit },
            set: { val in battery.updateConfig { $0.allowDischargeToLimit = val } }
        )
        let greenLedBinding = Binding<Bool>(
            get: { battery.config.magsafeGreenLedWhenPaused },
            set: { val in battery.updateConfig { $0.magsafeGreenLedWhenPaused = val } }
        )
        let sleepLimitBinding = Binding<Bool>(
            get: { battery.config.keepLimitDuringSleep },
            set: { val in battery.updateConfig { $0.keepLimitDuringSleep = val } }
        )
        let shutdownLimitBinding = Binding<Bool>(
            get: { battery.config.keepLimitOnShutdown },
            set: { val in battery.updateConfig { $0.keepLimitOnShutdown = val } }
        )
        let preventSleepBinding = Binding<Bool>(
            get: { battery.config.preventSleepUntilLimit },
            set: { val in battery.updateConfig { $0.preventSleepUntilLimit = val } }
        )
        let hystBinding = Binding<Int>(
            get: { battery.config.hysteresisPercent },
            set: { val in battery.updateConfig { $0.hysteresisPercent = val } }
        )

        return CardSurface {
            VStack(alignment: .leading, spacing: 16) {
                if battery.capabilityProfile.supportsNativeOSChargeLimit {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Режим управления на macOS 26.4+")
                            .font(.subheadline.weight(.semibold))
                        Picker("", selection: Binding(
                            get: { battery.config.controlMode },
                            set: { mode in battery.updateConfig { $0.controlMode = mode } }
                        )) {
                            ForEach(BatteryControlMode.allCases, id: \.self) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        Text(battery.config.controlMode == .appleNative
                             ? "Рекомендуется, если вам хватает встроенного лимита 80–100% в Системных настройках → Аккумулятор (без вмешательства в AppleSMC)."
                             : "Осознанный расширенный режим: 50–100%, защита от перегрева, MagSafe LED и Auto-Discharge. Отключите встроенный лимит macOS, чтобы избежать конфликтов.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Divider()
                }

                HStack {
                    Toggle(isOn: enabledBinding) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Ограничить максимальный заряд батареи")
                                .font(.headline)
                            Text("При достижении лимита зарядка аппаратно останавливается, и Mac питается напрямую от сети.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .toggleStyle(.switch)
                }

                Divider()

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Порог зарядки:")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Text("\(battery.config.limitPercent)%")
                            .font(.system(size: 24, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(.blue)
                    }

                    Slider(value: limitBinding, in: sliderMin...100, step: 1)
                        .tint(.blue)

                    HStack(spacing: 8) {
                        ForEach(presets, id: \.self) { p in
                            let selected = battery.config.limitPercent == p
                            Button("\(p)%") {
                                battery.updateConfig {
                                    $0.limitPercent = p
                                    $0.enabled = (p < 100)
                                }
                            }
                            .buttonStyle(.bordered)
                            .tint(selected ? .blue : .secondary)
                        }
                        Spacer()
                        Toggle("Диапазон 50–100%", isOn: $extendedRange)
                            .font(.caption)
                            .toggleStyle(.checkbox)
                    }
                }

                Divider()

                HStack(spacing: 14) {
                    Button {
                        battery.updateConfig { $0.topUpOnce = !$0.topUpOnce }
                    } label: {
                        Label(
                            battery.config.topUpOnce ? "Отменить дозарядку" : "Дозарядить до 100% (1 раз)",
                            systemImage: battery.config.topUpOnce ? "xmark.circle" : "bolt.badge.a.fill"
                        )
                    }
                    .buttonStyle(.bordered)
                    .tint(battery.config.topUpOnce ? .orange : .green)

                    Spacer()

                    HStack(spacing: 8) {
                        Text("Гистерезис:")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Picker("", selection: hystBinding) {
                            Text("2%").tag(2)
                            Text("3%").tag(3)
                            Text("5%").tag(5)
                        }
                        .frame(width: 80)
                        .help("Не даёт батарее постоянно дёргаться между 79% и 80% — подзарядка возобновляется только после снижения на указанный процент.")
                    }
                }

                Toggle(isOn: dischargeBinding) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Разряжать до лимита при подключённом адаптере (Auto-Discharge)")
                            .font(.subheadline.weight(.medium))
                        Text("Если заряд выше лимита (например 92% при лимите 80%), временно переключает питание на батарею до достижения порога. Защита: не работает при ≤ 25%.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Divider()

                HeatProtectionControl(battery: battery)

                Toggle(isOn: greenLedBinding) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Зелёный свет на адаптере MagSafe при достижении лимита")
                            .font(.subheadline.weight(.medium))
                        Text("Принудительно включает зелёный LED (SMC ключ ACLC = 0x03), когда зарядка остановлена на лимите, и возвращает авто-режим при зарядке.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Toggle(isOn: sleepLimitBinding) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Останавливать зарядку во сне (Sleep Protection)")
                            .font(.subheadline.weight(.medium))
                        Text("Перед засыпанием (закрытием крышки) аппаратно блокирует зарядку и включает зелёный LED, а при пробуждении (включая Power Nap) мгновенно проверяет лимит.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Toggle(isOn: shutdownLimitBinding) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Удерживать запрет зарядки при выключении Mac")
                            .font(.subheadline.weight(.medium))
                        Text("Не сбрасывает SMC-блокировку при выключении Mac. Важно: на Apple Silicon без запущенной macOS контроллер не следит за процентом с нуля — пауза сохраняется, только если Mac уже заряжен до лимита. Если заряд ниже, выключенный Mac будет заряжаться до 100%.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Toggle(isOn: preventSleepBinding) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Не давать Mac уснуть, пока идёт зарядка до лимита")
                            .font(.subheadline.weight(.medium))
                        Text("Удерживает Mac активным, пока батарея дойдёт до \(battery.config.limitPercent)%, затем фиксирует лимит + зелёный LED и разрешает сон.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var telemetryGrid: some View {
        let s = battery.snapshot
        return LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
            telemetryTile(
                icon: "heart.fill",
                color: .green,
                title: "Здоровье батареи",
                value: s.map { "\($0.healthPercent)%" } ?? "—",
                detail: s.map { "\($0.nominalChargeCapacity) / \($0.designCapacity) мАч" } ?? "—"
            )
            telemetryTile(
                icon: "arrow.triangle.2.circlepath",
                color: .blue,
                title: "Циклов зарядки",
                value: s.map { "\($0.cycleCount)" } ?? "—",
                detail: s.map { "Контроллер: \($0.deviceName)" } ?? "—"
            )
            telemetryTile(
                icon: "thermometer.medium",
                color: (s?.temperatureCelsius ?? 30) > 38 ? .red : .orange,
                title: "Температура",
                value: s.map { String(format: "%.1f °C", $0.temperatureCelsius) } ?? "—",
                detail: "Оптимально: 15–35 °C"
            )
            telemetryTile(
                icon: "bolt.fill",
                color: .yellow,
                title: "Мощность и ток",
                value: s.map { String(format: "%.1f Вт", $0.watts) } ?? "—",
                detail: s.map { "\($0.amperageMilliamps) мА" } ?? "—"
            )
            telemetryTile(
                icon: "waveform.path.ecg",
                color: .purple,
                title: "Напряжение",
                value: s.map { String(format: "%.2f В", $0.voltageVolts) } ?? "—",
                detail: s.map { "Сырой SoC: \($0.rawStateOfCharge)%" } ?? "—"
            )
            telemetryTile(
                icon: "clock.fill",
                color: .teal,
                title: "Время / Адаптер",
                value: s?.timeRemainingMinutes.map { RUFormat.durationMinutes($0) } ?? (s?.externalConnected == true ? "От сети" : "—"),
                detail: s?.adapterWatts.map { "Адаптер: \($0) Вт" } ?? (s?.externalConnected == true ? "Адаптер подключён" : "Адаптер отключён")
            )
        }
    }

    private func telemetryTile(icon: String, color: Color, title: String, value: String, detail: String) -> some View {
        CardSurface(padding: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: icon).foregroundStyle(color)
                    Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer()
                }
                Text(value)
                    .font(.system(size: 22, weight: .bold, design: .rounded).monospacedDigit())
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private var daemonCard: some View {
        CardSurface {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Image(systemName: battery.daemonRunning ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                        .font(.title2)
                        .foregroundStyle(battery.daemonRunning ? .green : .orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(battery.daemonRunning
                             ? "Фоновый сервис активен (пароль больше не нужен)"
                             : "Требуется фоновый сервис для постоянного удержания лимита")
                            .font(.headline)
                        Text(battery.daemonRunning
                             ? "Сервис com.appcleanerpro.batteryd (PID \(battery.daemonPID)) следит за зарядом каждые 5 секунд, а когда делать нечего, реже."
                             : "Нажмите «Установить фоновый сервис» и один раз введите пароль macOS — после этого лимит работает и при закрытом окне.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                if let err = battery.lastError, !err.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                        Text(err).font(.caption).foregroundStyle(.red)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                }

                if let ledErr = battery.ledError, !ledErr.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "lightbulb.slash.fill").foregroundStyle(.orange)
                        Text("MagSafe LED: \(ledErr)").font(.caption).foregroundStyle(.orange)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                }

                HStack(spacing: 10) {
                    if !battery.daemonInstalled {
                        Button {
                            battery.installDaemon()
                        } label: {
                            Label("Установить фоновый сервис", systemImage: "lock.open.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(battery.isWorking)
                    } else if battery.daemonNeedsUpdate {
                        Button {
                            battery.installDaemon()
                        } label: {
                            Label("Обновить сервис (v\(BatteryDaemonStatus.currentDaemonVersion))", systemImage: "arrow.up.circle.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                        .disabled(battery.isWorking)

                        Button(role: .destructive) {
                            battery.uninstallDaemon()
                        } label: {
                            Label("Удалить сервис", systemImage: "trash")
                        }
                        .disabled(battery.isWorking)
                    } else {
                        Button {
                            battery.installDaemon()
                        } label: {
                            Label("Переустановить сервис", systemImage: "arrow.triangle.2.circlepath")
                        }
                        .disabled(battery.isWorking)

                        Button(role: .destructive) {
                            battery.uninstallDaemon()
                        } label: {
                            Label("Удалить сервис", systemImage: "trash")
                        }
                        .disabled(battery.isWorking)
                    }

                    Button("Применить разово") {
                        battery.applyLimitOnce()
                    }
                    .disabled(battery.isWorking)

                    Spacer()

                    Button(role: .destructive) {
                        battery.resetSMC()
                    } label: {
                        Label("Сбросить SMC", systemImage: "arrow.uturn.backward.circle")
                    }
                    .help("Аварийно снимает все ограничения зарядки и возвращает обычное поведение батареи.")
                    .disabled(battery.isWorking)
                }
            }
        }
    }

    private var smcDiagnosticsCard: some View {
        CardSurface(padding: 14) {
            DisclosureGroup("SMC Диагностика (ключи AppleSMC)", isExpanded: $showSMCDiagnostics) {
                VStack(alignment: .leading, spacing: 8) {
                    if let err = battery.smcState.openError {
                        Text(err).font(.caption).foregroundStyle(.red)
                    } else {
                        if !battery.fanSpeeds.isEmpty {
                            Text("Вентиляторы: " + battery.fanSpeeds.map { "\($0) об/мин" }.joined(separator: ", "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Text("Модель: \(battery.capabilityProfile.hardwareModel) · macOS \(battery.capabilityProfile.osVersion) (\(battery.capabilityProfile.osBuild))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("Доступные методы: \(battery.smcState.supportedMethods.joined(separator: ", "))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ForEach(battery.smcState.keys) { key in
                            HStack {
                                Text(key.key)
                                    .font(.system(.caption, design: .monospaced).weight(.bold))
                                    .frame(width: 50, alignment: .leading)
                                if key.exists {
                                    Text("\(key.dataType) (\(key.dataSize)B)")
                                        .font(.system(.caption, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 90, alignment: .leading)
                                    Text("attr \(key.attributesHex)")
                                        .font(.system(.caption, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 80, alignment: .leading)
                                    Text("[\(key.valueHex)]")
                                        .font(.system(.caption, design: .monospaced))
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    Text(key.isWritable ? "R/W" : "R")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(key.isWritable ? .green : .secondary)
                                } else {
                                    Text("не найден (kr=\(key.kernReturn), smc=\(key.smcResult))")
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                    Spacer()
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
                .padding(.top, 8)
            }
            .font(.subheadline.weight(.semibold))
        }
    }

    private func statusPill(_ text: String, color: Color, icon: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 10))
            Text(text).font(.caption.weight(.semibold))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .foregroundStyle(color)
        .background(color.opacity(0.14), in: Capsule())
    }
}
