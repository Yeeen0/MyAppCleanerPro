import SwiftUI
import AppKit
import SharedCore

/// Native AppKit sidebar vibrancy covering both the scroll area and the bottom disk footer,
/// preventing the opaque white strip behind the footer in Light, Dark, and Fullscreen modes.
private struct SidebarVibrancyBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = .sidebar
        nsView.blendingMode = .behindWindow
        nsView.state = .followsWindowActiveState
    }
}

struct SidebarView: View {
    var store: ScannerStore
    var battery: BatteryService
    var memory: MemoryService

    @Environment(\.controlActiveState) private var activeState
    @State private var hoveredDestination: SidebarDestination?

    private var isDeepFilesSelected: Bool {
        switch store.selectedDestination {
        case .deepFiles, .category: return true
        default: return false
        }
    }

    private var deepFilesTotalCount: Int {
        store.clutter.filter { $0.section != .launchItems }.count
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 2) {
                        sectionHeader("Очистка", isFirst: true)
                        row(
                            .dashboard,
                            isSelected: store.selectedDestination == .dashboard,
                            icon: "gauge.with.dots.needle.67percent",
                            color: .blue,
                            title: "Обзор",
                            badge: store.hasCompletedScan ? RUFormat.bytes(store.diskOverview.totalReclaimableBytes) : nil
                        )
                        row(
                            .apps,
                            isSelected: store.selectedDestination == .apps,
                            icon: "square.grid.2x2.fill",
                            color: .indigo,
                            title: "Приложения",
                            badge: store.apps.isEmpty ? nil : "\(store.apps.count)"
                        )
                        row(
                            .deepFiles(.installers),
                            isSelected: isDeepFilesSelected,
                            icon: "sparkles.rectangle.stack.fill",
                            color: .orange,
                            title: "Файлы и мусор",
                            badge: count(deepFilesTotalCount)
                        )
                        row(
                            .hiddenAndSteam,
                            isSelected: store.selectedDestination == .hiddenAndSteam,
                            icon: "eye.slash.circle.fill",
                            color: .purple,
                            title: "Игры и скрытое",
                            badge: hiddenBadge
                        )

                        sectionHeader("Диск и удаление")
                        row(
                            .diskExplorer,
                            isSelected: store.selectedDestination == .diskExplorer,
                            icon: "square.grid.3x3.topleft.filled",
                            color: .teal,
                            title: "Карта диска",
                            badge: store.basket.isEmpty ? nil : "\(store.basket.count)"
                        )
                        row(
                            .devStorage,
                            isSelected: store.selectedDestination == .devStorage,
                            icon: "hammer.fill",
                            color: .brown,
                            title: "Dev и ИИ-модели",
                            badge: nil
                        )
                        row(
                            .freeSpace,
                            isSelected: store.selectedDestination == .freeSpace,
                            icon: "clock.arrow.circlepath",
                            color: .cyan,
                            title: "Снимки и iCloud",
                            badge: nil
                        )
                        row(
                            .absoluteDeleter,
                            isSelected: store.selectedDestination == .absoluteDeleter,
                            icon: "flame.circle.fill",
                            color: .red,
                            title: "Абсолютный удалильщик",
                            badge: store.absoluteQueue.isEmpty ? nil : "\(store.absoluteQueue.count)"
                        )

                        sectionHeader("Система")
                        SidebarBatteryRow(
                            battery: battery,
                            isSelected: store.selectedDestination == .battery,
                            isHovered: hoveredDestination == .battery,
                            isWindowActive: activeState != .inactive,
                            onSelect: { store.selectedDestination = .battery },
                            onHover: { setHover($0, for: .battery) }
                        )
                        SidebarMemoryRow(
                            memory: memory,
                            isSelected: store.selectedDestination == .memory,
                            isHovered: hoveredDestination == .memory,
                            isWindowActive: activeState != .inactive,
                            onSelect: { store.selectedDestination = .memory },
                            onHover: { setHover($0, for: .memory) }
                        )
                        row(
                            .startupAudit,
                            isSelected: store.selectedDestination == .startupAudit,
                            icon: "shield.lefthalf.filled",
                            color: .mint,
                            title: "Автозапуск",
                            badge: nil
                        )
                        row(
                            .settings,
                            isSelected: store.selectedDestination == .settings,
                            icon: "gearshape.fill",
                            color: .gray,
                            title: "Настройки и защита",
                            badge: store.smartDeleteActive ? "SD" : nil
                        )
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 6)
                    .padding(.bottom, 10)
                }
                .scrollContentBackground(.hidden)
                .onChange(of: store.selectedDestination) { _, destination in
                    withAnimation(.easeInOut(duration: 0.15)) {
                        proxy.scrollTo(destination)
                    }
                }
            }

            Divider().opacity(0.45)
            SidebarDiskFooter(store: store)
        }
        .background(
            SidebarVibrancyBackground()
                .ignoresSafeArea(.container, edges: [.top, .bottom])
        )
    }

    private func setHover(_ hovering: Bool, for dest: SidebarDestination) {
        if hovering {
            hoveredDestination = dest
        } else if hoveredDestination == dest {
            hoveredDestination = nil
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

    private func row(
        _ dest: SidebarDestination,
        isSelected: Bool,
        icon: String,
        color: Color,
        title: String,
        badge: String?
    ) -> some View {
        SidebarNavButton(
            icon: icon,
            color: color,
            title: title,
            badge: badge,
            isSelected: isSelected,
            isHovered: hoveredDestination == dest,
            isWindowActive: activeState != .inactive,
            onSelect: { store.selectedDestination = dest },
            onHover: { setHover($0, for: dest) }
        )
        .id(dest)
    }
}

/// Shared sidebar button presentation.
private struct SidebarNavButton: View {
    let icon: String
    let color: Color
    let title: String
    let badge: String?
    let isSelected: Bool
    let isHovered: Bool
    let isWindowActive: Bool
    let onSelect: () -> Void
    let onHover: (Bool) -> Void

    var body: some View {
        let useLightForeground = isSelected && isWindowActive
        let rowFill: Color = isSelected
            ? (isWindowActive ? Color.accentColor : Color.primary.opacity(0.11))
            : (isHovered ? Color.primary.opacity(0.055) : Color.clear)

        Button(action: onSelect) {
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
        .onHover(perform: onHover)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

/// Isolated subview so battery telemetry ticks redraw only this row and never the full sidebar.
private struct SidebarBatteryRow: View {
    var battery: BatteryService
    let isSelected: Bool
    let isHovered: Bool
    let isWindowActive: Bool
    let onSelect: () -> Void
    let onHover: (Bool) -> Void

    var body: some View {
        if let snap = battery.snapshot {
            let badge = battery.config.enabled
                ? "\(snap.currentCapacity)%/\(battery.config.limitPercent)%"
                : "\(snap.currentCapacity)%"
            SidebarNavButton(
                icon: battery.config.enabled ? "battery.100percent.bolt" : "battery.75",
                color: .green,
                title: "Батарея и лимит",
                badge: badge,
                isSelected: isSelected,
                isHovered: isHovered,
                isWindowActive: isWindowActive,
                onSelect: onSelect,
                onHover: onHover
            )
            .id(SidebarDestination.battery)
        }
    }
}

/// Isolated subview so RAM stats ticks redraw only this row and never the full sidebar.
private struct SidebarMemoryRow: View {
    var memory: MemoryService
    let isSelected: Bool
    let isHovered: Bool
    let isWindowActive: Bool
    let onSelect: () -> Void
    let onHover: (Bool) -> Void

    var body: some View {
        SidebarNavButton(
            icon: "memorychip.fill",
            color: .orange,
            title: "Память и обслуживание",
            badge: "\(memory.snapshot.usedPercent)%",
            isSelected: isSelected,
            isHovered: isHovered,
            isWindowActive: isWindowActive,
            onSelect: onSelect,
            onHover: onHover
        )
        .id(SidebarDestination.memory)
    }
}

/// Isolated footer subview over unified vibrancy background (no opaque white strip).
private struct SidebarDiskFooter: View {
    var store: ScannerStore

    var body: some View {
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
        .background(Color.clear)
        .accessibilityElement(children: .combine)
    }
}
