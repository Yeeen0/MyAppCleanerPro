import SwiftUI
import SharedCore

struct SidebarView: View {
    @Bindable var store: ScannerStore
    var battery: BatteryService
    var memory: MemoryService

    var body: some View {
        VStack(spacing: 0) {
            List(selection: Binding<SidebarDestination?>(
                get: { store.selectedDestination },
                set: { if let v = $0 { store.selectedDestination = v } }
            )) {
                Section("Главное") {
                    row(.dashboard, icon: "gauge.with.dots.needle.67percent", color: .blue, title: "Обзор",
                        badge: store.hasCompletedScan ? RUFormat.bytes(store.diskOverview.totalReclaimableBytes) : nil)
                    row(.apps, icon: "square.grid.2x2.fill", color: .indigo, title: "Приложения",
                        badge: store.apps.isEmpty ? nil : "\(store.apps.count)")
                    row(.hiddenAndSteam, icon: "eye.slash.circle.fill", color: .purple, title: "Скрытые данные", badge: hiddenBadge)
                    row(.diskExplorer, icon: "square.grid.3x3.topleft.filled", color: .teal, title: "Карта диска",
                        badge: store.basket.isEmpty ? nil : "\(store.basket.count)")
                    row(.absoluteDeleter, icon: "flame.circle.fill", color: .red, title: "Абсолютный удалильщик",
                        badge: store.absoluteQueue.isEmpty ? nil : "\(store.absoluteQueue.count)")
                }

                Section("Умные категории") {
                    ForEach([SafetyCategory.mustDelete, .recommended, .review, .protected]) { category in
                        row(.category(category), icon: category.symbolName, color: category.color,
                            title: category.shortTitle, badge: count(store.categoryCount(category)))
                    }
                }

                Section("Глубокий анализ") {
                    ForEach(ClutterSection.allCases) { section in
                        row(.deepFiles(section), icon: section.symbolName, color: section.accentColor,
                            title: section.title, badge: count(store.sectionCount(section)))
                    }
                    row(.devStorage, icon: "hammer.fill", color: .brown, title: "Dev и ИИ-модели", badge: nil)
                    row(.freeSpace, icon: "clock.arrow.circlepath", color: .cyan, title: "Снимки и iCloud", badge: nil)
                }

                Section("Система") {
                    if battery.snapshot != nil {
                        row(.battery, icon: battery.config.enabled ? "battery.100percent.bolt" : "battery.75", color: .green,
                            title: "Батарея и лимит", badge: batteryBadge)
                    }
                    row(.memory, icon: "memorychip.fill", color: .orange, title: "Память и обслуживание",
                        badge: "\(memory.snapshot.usedPercent)%")
                    row(.startupAudit, icon: "shield.lefthalf.filled", color: .mint, title: "Кто запускается сам", badge: nil)
                    row(.settings, icon: "gearshape.fill", color: .gray, title: "Настройки и защита",
                        badge: store.smartDeleteActive ? "SD" : nil)
                }
            }
            .listStyle(.sidebar)

            Divider()
            diskFooter
        }
    }

    private func count(_ value: Int) -> String? { value > 0 ? "\(value)" : nil }

    private var hiddenBadge: String? {
        store.totalSafeInternalBytes >= 10_000_000
            ? RUFormat.bytes(store.totalSafeInternalBytes)
            : count(store.steamAudit.games.count)
    }

    private var batteryBadge: String {
        let percent = battery.snapshot?.currentCapacity ?? 0
        return battery.config.enabled ? "\(percent)%/\(battery.config.limitPercent)%" : "\(percent)%"
    }

    private var diskFooter: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: "internaldrive").font(.caption2).foregroundStyle(.secondary)
                Text("Свободно \(RUFormat.systemBytes(store.diskOverview.freeBytes))")
                    .font(.caption2.weight(.medium))
                Spacer()
            }
            ProgressView(
                value: Double(store.diskOverview.usedBytes),
                total: max(1, Double(store.diskOverview.totalBytes))
            )
            .tint(.blue)
        }
        .padding(12)
        .accessibilityElement(children: .combine)
    }

    private func row(_ dest: SidebarDestination, icon: String, color: Color, title: String, badge: String?) -> some View {
        let isSelected = (store.selectedDestination == dest)
        return HStack {
            Label {
                Text(title).lineLimit(1)
            } icon: {
                Image(systemName: icon)
                    .foregroundStyle(isSelected ? .white : color)
            }
            Spacer()
            if let badge {
                Text(badge)
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .foregroundStyle(isSelected ? .white : .secondary)
                    .background(isSelected ? Color.white.opacity(0.24) : Color.secondary.opacity(0.14), in: Capsule())
            }
        }
        .tag(dest)
    }
}
