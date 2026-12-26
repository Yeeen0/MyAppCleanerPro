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
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
                            icon: "square.grid.2x2",
                            title: "Обзор",
                            badge: nil
                        )
                        row(
                            .apps,
                            isSelected: store.selectedDestination == .apps,
                            icon: "square.stack.3d.up",
                            title: "Приложения",
                            badge: store.apps.isEmpty ? nil : "\(store.apps.count)"
                        )
                        row(
                            .deepFiles(.installers),
                            isSelected: isDeepFilesSelected,
                            icon: "doc.on.doc",
                            title: "Файлы и мусор",
                            badge: count(deepFilesTotalCount)
                        )
                        row(
                            .hiddenAndSteam,
                            isSelected: store.selectedDestination == .hiddenAndSteam,
                            icon: "gamecontroller",
                            title: "Игры и скрытое",
                            badge: hiddenBadge
                        )

                        sectionHeader("Диск и удаление")
                        row(
                            .diskExplorer,
                            isSelected: store.selectedDestination == .diskExplorer,
                            icon: "square.split.2x2",
                            title: "Карта диска",
                            badge: store.basket.isEmpty ? nil : "\(store.basket.count)"
                        )
                        row(
                            .devStorage,
                            isSelected: store.selectedDestination == .devStorage,
                            icon: "hammer",
                            title: "Dev и ИИ-модели",
                            badge: nil
                        )
                        row(
                            .freeSpace,
                            isSelected: store.selectedDestination == .freeSpace,
                            icon: "icloud",
                            title: "Снимки и iCloud",
                            badge: nil
                        )
                        row(
                            .absoluteDeleter,
                            isSelected: store.selectedDestination == .absoluteDeleter,
                            icon: "lock.shield",
                            title: "Принудительное удаление",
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
                            icon: "power",
                            title: "Автозапуск",
                            badge: nil
                        )
                        row(
                            .settings,
                            isSelected: store.selectedDestination == .settings,
                            icon: "gearshape",
                            title: "Настройки и защита",
                            badge: nil
                        )
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 6)
                    .padding(.bottom, 10)
                }
                .scrollContentBackground(.hidden)
                .onChange(of: store.selectedDestination) { _, destination in
                    if reduceMotion || ProcessInfo.processInfo.isLowPowerModeEnabled {
                        proxy.scrollTo(destination)
                    } else {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            proxy.scrollTo(destination)
                        }
                    }
                }
            }

            Divider().opacity(0.45)
            SidebarDiskFooter(store: store)
        }
        .background(
            Group {
                if reduceTransparency {
                    AppPalette.resolve(scheme: scheme, contrast: contrast).sidebarSolid
                } else {
                    SidebarVibrancyBackground()
                }
            }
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
        title: String,
        badge: String?
    ) -> some View {
        SidebarNavButton(
            icon: icon,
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

/// Shared v4.0 monochrome sidebar button matching calm native macOS navigation.
private struct SidebarNavButton: View {
    let icon: String
    let title: String
    let badge: String?
    let isSelected: Bool
    let isHovered: Bool
    let isWindowActive: Bool
    let onSelect: () -> Void
    let onHover: (Bool) -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let palette = AppPalette.resolve(scheme: scheme, contrast: contrast)
        let rowFill: Color = isSelected
            ? (isWindowActive ? palette.selection : Color.primary.opacity(0.09))
            : (isHovered ? Color.primary.opacity(0.05) : Color.clear)
        let iconColor: Color = isSelected ? palette.actionInk : palette.muted
        let textColor: Color = isSelected ? palette.ink : palette.ink.opacity(0.88)

        Button(action: onSelect) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: isSelected ? .semibold : .regular))
                    .frame(width: 18, alignment: .center)
                    .foregroundStyle(iconColor)
                Text(title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(textColor)
                Spacer(minLength: 4)
                if let badge {
                    Text(badge)
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(isSelected ? palette.actionInk : palette.muted)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(rowFill, in: RoundedRectangle(cornerRadius: DesignMetrics.radiusRow, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: DesignMetrics.radiusRow, style: .continuous))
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
            let badge = "\(snap.currentCapacity) %"
            SidebarNavButton(
                icon: battery.config.enabled ? "battery.75percent" : "battery.50percent",
                title: "Батарея",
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
            icon: "memorychip",
            title: "Память",
            badge: "\(memory.snapshot.usedPercent) %",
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
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let palette = AppPalette.resolve(scheme: scheme, contrast: contrast)
        let usedFraction = min(1.0, max(0.0, Double(store.diskOverview.usedBytes) / max(1.0, Double(store.diskOverview.totalBytes))))

        VStack(alignment: .leading, spacing: 6) {
            Text(store.diskOverview.volumeName)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(palette.ink)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(palette.hairline)
                    Capsule()
                        .fill(palette.actionFill)
                        .frame(width: max(4, geo.size.width * usedFraction))
                }
            }
            .frame(height: 4)
            Text("Свободно \(RUFormat.bytes(store.diskOverview.freeBytes)) из \(RUFormat.bytes(store.diskOverview.totalBytes))")
                .font(.system(size: 11, weight: .regular).monospacedDigit())
                .foregroundStyle(palette.muted)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color.clear)
        .accessibilityElement(children: .combine)
    }
}
