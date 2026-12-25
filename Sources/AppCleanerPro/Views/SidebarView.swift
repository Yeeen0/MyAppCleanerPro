import SwiftUI
import SharedCore

struct SidebarView: View {
    var store: ScannerStore
    var battery: BatteryService
    var memory: MemoryService

    @Environment(\.controlActiveState) private var activeState
    @State private var hoveredDestination: SidebarDestination?

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 2) {
                        sectionHeader("Главное", isFirst: true)
                        row(.dashboard, icon: "gauge.with.dots.needle.67percent", color: .blue, title: "Обзор",
                            badge: store.hasCompletedScan ? RUFormat.bytes(store.diskOverview.totalReclaimableBytes) : nil)
                        row(.apps, icon: "square.grid.2x2.fill", color: .indigo, title: "Приложения",
                            badge: store.apps.isEmpty ? nil : "\(store.apps.count)")
                        row(.hiddenAndSteam, icon: "eye.slash.circle.fill", color: .purple, title: "Скрытые данные", badge: hiddenBadge)
                        row(.diskExplorer, icon: "square.grid.3x3.topleft.filled", color: .teal, title: "Карта диска",
                            badge: store.basket.isEmpty ? nil : "\(store.basket.count)")
                        row(.absoluteDeleter, icon: "flame.circle.fill", color: .red, title: "Абсолютный удалильщик",
                            badge: store.absoluteQueue.isEmpty ? nil : "\(store.absoluteQueue.count)")

                        sectionHeader("Умные категории")
                        ForEach([SafetyCategory.mustDelete, .recommended, .review, .protected]) { category in
                            row(.category(category), icon: category.symbolName, color: category.color,
                                title: category.shortTitle, badge: count(store.categoryCount(category)))
                        }

                        sectionHeader("Глубокий анализ")
                        ForEach(ClutterSection.allCases) { section in
                            row(.deepFiles(section), icon: section.symbolName, color: section.accentColor,
                                title: section.title, badge: count(store.sectionCount(section)))
                        }
                        row(.devStorage, icon: "hammer.fill", color: .brown, title: "Dev и ИИ-модели", badge: nil)
                        row(.freeSpace, icon: "clock.arrow.circlepath", color: .cyan, title: "Снимки и iCloud", badge: nil)

                        sectionHeader("Система")
                        if battery.snapshot != nil {
                            row(.battery, icon: battery.config.enabled ? "battery.100percent.bolt" : "battery.75", color: .green,
                                title: "Батарея и лимит", badge: batteryBadge)
                        }
                        row(.memory, icon: "memorychip.fill", color: .orange, title: "Память и RAM",
                            badge: "\(memory.snapshot.usedPercent)%")
                        row(.startupAudit, icon: "shield.lefthalf.filled", color: .mint, title: "Кто запускается сам", badge: nil)
                        row(.settings, icon: "gearshape.fill", color: .gray, title: "Настройки и защита",
                            badge: store.smartDeleteActive ? "SD" : nil)
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 6)
                    .padding(.bottom, 10)
                }
                .onChange(of: store.selectedDestination) { _, destination in
                    withAnimation(.easeInOut(duration: 0.15)) {
                        proxy.scrollTo(destination)
                    }
                }
            }

            Divider()
            diskFooter
        }
    }

    private func sectionHeader(_ title: String, isFirst: Bool = false) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.top, isFirst ? 4 : 12)
            .padding(.bottom, 3)
    }

    private func count(_ value: Int) -> String? { value > 0 ? "\(value)" : nil }

    private var hiddenBadge: String? {
        store.totalSafeInternalBytes >= 10_000_000
            ? RUFormat.bytes(store.totalSafeInternalBytes)
            : count(store.steamAudit.games.count + store.localGames.count)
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
        let isHovered = (hoveredDestination == dest)
        let isWindowActive = (activeState != .inactive)
        let useLightForeground = isSelected && isWindowActive
        let rowFill: Color = isSelected
            ? (isWindowActive ? Color.accentColor : Color.primary.opacity(0.11))
            : (isHovered ? Color.primary.opacity(0.055) : Color.clear)

        return Button {
            store.selectedDestination = dest
        } label: {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 18, alignment: .center)
                    .foregroundStyle(useLightForeground ? .white : color)
                Text(title)
                    .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(useLightForeground ? .white : .primary)
                Spacer(minLength: 4)
                if let badge {
                    Text(badge)
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .foregroundStyle(useLightForeground ? .white : .secondary)
                        .background(useLightForeground ? Color.white.opacity(0.24) : Color.secondary.opacity(0.14), in: Capsule())
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(rowFill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .id(dest)
        .onHover { hovering in
            if hovering {
                hoveredDestination = dest
            } else if hoveredDestination == dest {
                hoveredDestination = nil
            }
        }
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}
