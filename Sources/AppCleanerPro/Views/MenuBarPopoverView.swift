import SwiftUI
import SharedCore

struct MenuBarPopoverView: View {
    @Bindable var battery: BatteryService
    @Bindable var store: ScannerStore
    @Bindable var memory: MemoryService
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let pct = battery.snapshot?.currentCapacity ?? 0
        let health = battery.snapshot?.healthPercent ?? 0
        let cycles = battery.snapshot?.cycleCount ?? 0

        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: battery.config.enabled ? "shield.fill" : "battery.75")
                    .foregroundStyle(battery.config.enabled ? .blue : .green)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 1) {
                    Text("AppCleaner Pro · \(pct)%")
                        .font(.headline)
                    Text("Здоровье \(health)% · \(cycles) циклов")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            Divider()

            Toggle("Лимит зарядки (\(battery.config.limitPercent)%)", isOn: Binding(
                get: { battery.config.enabled },
                set: { val in battery.updateConfig { $0.enabled = val } }
            ))
            .toggleStyle(.switch)

            Slider(
                value: Binding(
                    get: { Double(battery.config.limitPercent) },
                    set: { val in battery.updateConfig { $0.limitPercent = Int(val.rounded()) } }
                ),
                in: 80...100,
                step: 1
            )

            HStack(spacing: 6) {
                ForEach([80, 85, 90, 100], id: \.self) { p in
                    Button("\(p)%") {
                        battery.updateConfig {
                            $0.enabled = (p < 100)
                            $0.limitPercent = p
                        }
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                    .tint(battery.config.limitPercent == p ? .blue : .secondary)
                }
            }

            Button {
                battery.updateConfig { $0.topUpOnce = !$0.topUpOnce }
            } label: {
                Label(
                    battery.config.topUpOnce ? "Отменить дозарядку" : "Дозарядить до 100%",
                    systemImage: "bolt.badge.a.fill"
                )
                .frame(maxWidth: .infinity)
            }
            .controlSize(.small)

            Toggle("SmartDelete (следить за Корзиной)", isOn: Binding(
                get: { store.settings.smartDeleteEnabled },
                set: { val in store.updateSettings { $0.smartDeleteEnabled = val } }
            ))
            .toggleStyle(.switch)
            .font(.caption)

            if !battery.daemonRunning {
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
        .frame(width: 270)
    }
}
