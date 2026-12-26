import SwiftUI
import AppKit
import SharedCore

struct MenuBarPopoverView: View {
    var battery: BatteryService
    var store: ScannerStore
    var memory: MemoryService
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if battery.snapshot != nil {
                batterySection
            } else {
                Text("AppCleaner Pro").font(.headline)
            }

            Toggle("SmartDelete (следить за Корзиной)", isOn: Binding(
                get: { store.settings.smartDeleteEnabled },
                set: { val in store.updateSettings { $0.smartDeleteEnabled = val } }
            ))
            .toggleStyle(.switch)
            .font(.caption)

            if battery.snapshot != nil && !battery.daemonRunning {
                Text("Для удержания лимита установите фоновый сервис во вкладке «Батарея».")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }

            Divider()

            HStack {
                Label("RAM: \(memory.snapshot.usedPercent)%", systemImage: "memorychip")
                    .font(.caption.weight(.semibold))
                Spacer()
                Label("SSD: \(RUFormat.systemBytes(store.diskOverview.freeBytes))", systemImage: "internaldrive")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }

            Button {
                store.toggleFinderHiddenFiles()
            } label: {
                Label(store.finderShowsHiddenFiles ? "Спрятать скрытые файлы в Finder" : "Показать скрытые файлы в Finder", systemImage: "eye")
                    .frame(maxWidth: .infinity)
            }
            .controlSize(.small)

            Divider()

            HStack {
                Button("Открыть окно") {
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Spacer()

                Button("Выход") {
                    NSApp.terminate(nil)
                }
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 290)
        .onAppear {
            battery.beginLiveUpdates()
            memory.beginLiveStats()
        }
        .onDisappear {
            battery.endLiveUpdates()
            memory.endLiveStats()
        }
    }

    /// The slider covers the saved limit even when it is below the usual 80%.
    private var sliderRange: ClosedRange<Double> {
        Double(min(80, battery.config.limitPercent))...100
    }

    @ViewBuilder
    private var batterySection: some View {
        let snapshot = battery.snapshot
        HStack {
            Image(systemName: battery.config.enabled ? "shield.fill" : "battery.75")
                .foregroundStyle(battery.config.enabled ? .blue : .green)
                .font(.title3)
            VStack(alignment: .leading, spacing: 1) {
                Text("Батарея \(snapshot?.currentCapacity ?? 0)%")
                    .font(.headline)
                Text("Здоровье \(snapshot?.healthPercent ?? 0)% · циклов: \(snapshot?.cycleCount ?? 0)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        HStack(spacing: 12) {
            if let flow = snapshot?.powerFlow {
                Label(String(format: "%.1f Вт", flow.systemWatts), systemImage: "laptopcomputer")
                    .help("Потребление Mac")
                Label(String(format: "%+.1f Вт", flow.batteryWatts), systemImage: "battery.75")
                    .help("Плюс: батарея заряжается, минус: отдаёт энергию")
            }
            if let temperature = snapshot?.temperatureCelsius, temperature > 0 {
                Label(String(format: "%.0f °C", temperature), systemImage: "thermometer.medium")
            }
            if let fan = battery.fanSpeeds.max() {
                Label("\(fan)", systemImage: "fan").help("Обороты вентилятора в минуту")
            }
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)

        Divider()

        if battery.canControlBattery {
            Toggle("Лимит зарядки (\(battery.config.limitPercent)%)", isOn: Binding(
                get: { battery.config.enabled },
                set: { value in battery.updateConfig { $0.enabled = value } }
            ))
            .toggleStyle(.switch)

            Slider(
                value: Binding(
                    get: { Double(battery.config.limitPercent) },
                    set: { value in battery.updateConfig { $0.limitPercent = Int(value.rounded()) } }
                ),
                in: sliderRange,
                step: 1
            )
            .accessibilityLabel("Лимит зарядки")

            Button {
                battery.updateConfig { $0.topUpOnce = !$0.topUpOnce }
            } label: {
                Label(battery.config.topUpOnce ? "Отменить дозарядку" : "Дозарядить до 100%", systemImage: "bolt.badge.a.fill")
                    .frame(maxWidth: .infinity)
            }
            .controlSize(.small)
        } else {
            Text(battery.daemonCompatibility.requiresUserAction
                 ? "Обновите фоновый сервис батареи во вкладке «Батарея» для управления лимитом."
                 : battery.assessment.modeSubtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}
