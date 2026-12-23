import SwiftUI
import UniformTypeIdentifiers
import SharedCore

struct MainView: View {
    @Bindable var store: ScannerStore
    @Bindable var battery: BatteryService
    @Bindable var memory: MemoryService

    @State private var showHistory: Bool = false
    @State private var isWindowDropTarget: Bool = false

    var body: some View {
        ZStack(alignment: .bottom) {
            NavigationSplitView {
                sidebar
                    .navigationSplitViewColumnWidth(min: 230, ideal: 255, max: 300)
            } detail: {
                detailContent
            }
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    if store.canUndo {
                        Button {
                            store.undoLastDeletion()
                        } label: {
                            Label("Отменить", systemImage: "arrow.uturn.backward")
                        }
                        .help("Восстановить последнее удаление из Корзины (⌘Z)")
                    }
                    if store.isScanning {
                        HStack(spacing: 8) {
                            ProgressView().scaleEffect(0.6)
                            Text("\(Int(store.scanProgress * 100))%")
                                .font(.caption.monospacedDigit())
                            Button("Стоп") { store.cancelScan() }
                                .controlSize(.small)
                        }
                    } else {
                        Button {
                            store.startFullScan()
                        } label: {
                            Label("Сканировать", systemImage: "magnifyingglass")
                        }
                    }
                    Button {
                        showHistory.toggle()
                    } label: {
                        Label("История", systemImage: "clock.arrow.circlepath")
                    }
                    .popover(isPresented: $showHistory) {
                        historyPopover
                    }
                }
            }

            if store.isDeleting {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        ProgressView().scaleEffect(0.75)
                        Text(store.deletingLabel.isEmpty ? "Удаление..." : store.deletingLabel)
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        if store.deleteTotalCount > 0 {
                            Text("\(store.deleteCurrentIndex) / \(store.deleteTotalCount) · \(Int(store.deleteProgress * 100))%")
                                .font(.caption.weight(.bold).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Button("Остановить") {
                            store.cancelActiveDeletion()
                        }
                        .controlSize(.small)
                    }
                    ProgressView(value: store.deleteProgress, total: 1.0)
                        .tint(.red)
                    HStack {
                        Text(store.deleteCurrentItem.isEmpty ? "Ожидание подтверждения..." : store.deleteCurrentItem)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        if store.deleteCompletedBytes > 0 {
                            Text("Освобождено: \(RUFormat.bytes(store.deleteCompletedBytes))")
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.green)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(width: 440)
                .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.8))
                .shadow(radius: 14)
                .padding(.bottom, 22)
            } else if let toast = store.toastMessage {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text(toast).font(.subheadline.weight(.medium))
                    if store.toastCanUndo && store.canUndo {
                        Button("Отменить") {
                            store.undoLastDeletion()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.ultraThickMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.8))
                .shadow(radius: 10)
                .padding(.bottom, 22)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if isWindowDropTarget {
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
                    .background(Color.accentColor.opacity(0.08).clipShape(RoundedRectangle(cornerRadius: 16)))
                    .overlay {
                        VStack(spacing: 8) {
                            Image(systemName: "arrow.down.app.fill").font(.system(size: 52)).foregroundStyle(Color.accentColor)
                            Text("Отпустите .app для полного разбора файлов")
                                .font(.title2.weight(.bold))
                        }
                    }
                    .padding(14)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isWindowDropTarget) { providers in
            for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    let url: URL? = (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) } ?? (item as? URL)
                    if let url {
                        Task { @MainActor in store.inspectDroppedURLs([url]) }
                    }
                }
                return true
            }
            return false
        }
        .sheet(item: $store.inspectedApp) { app in
            AppDetailSheet(app: app, store: store)
        }
        .sheet(item: $store.smartDeleteApp) { app in
            AppDetailSheet(app: app, store: store)
        }
        .alert("Не удалось удалить часть файлов", isPresented: Binding(
            get: { store.lastTrashError != nil },
            set: {
                if !$0 {
                    store.lastTrashError = nil
                    store.lastTrashNeedsFDA = false
                }
            }
        )) {
            if store.lastTrashNeedsFDA {
                Button("Открыть «Доступ к диску»") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                        NSWorkspace.shared.open(url)
                    }
                    store.lastTrashError = nil
                    store.lastTrashNeedsFDA = false
                }
            }
            Button("OK") {
                store.lastTrashError = nil
                store.lastTrashNeedsFDA = false
            }
        } message: {
            Text(store.lastTrashError ?? "")
        }
        .animation(.easeInOut(duration: 0.2), value: store.toastMessage)
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            List(selection: Binding<SidebarDestination?>(
                get: { store.selectedDestination },
                set: { if let v = $0 { store.selectedDestination = v } }
            )) {
                Section("Главное") {
                    sidebarRow(.dashboard, icon: "gauge.with.dots.needle.67percent", color: .blue, title: "Обзор", badge: store.hasCompletedScan ? RUFormat.bytes(store.diskOverview.totalReclaimableBytes) : nil)
                    sidebarRow(.apps, icon: "square.grid.2x2.fill", color: .indigo, title: "Приложения", badge: store.apps.isEmpty ? nil : "\(store.apps.count)")
                    let hiddenBadge: String? = store.totalSafeInternalBytes >= 10_000_000
                        ? RUFormat.bytes(store.totalSafeInternalBytes)
                        : (store.steamAudit.games.isEmpty ? nil : "\(store.steamAudit.games.count)")
                    sidebarRow(.hiddenAndSteam, icon: "eye.slash.circle.fill", color: .purple, title: "Скрытые данные", badge: hiddenBadge)
                    sidebarRow(.diskExplorer, icon: "chart.pie.fill", color: .teal, title: "Карта диска", badge: nil)
                    sidebarRow(.memory, icon: "memorychip.fill", color: .orange, title: "Память (RAM)", badge: "\(memory.snapshot.usedPercent)%")
                    sidebarRow(.absoluteDeleter, icon: "flame.circle.fill", color: .red, title: "Абсолютный удалильщик", badge: store.absoluteQueue.isEmpty ? nil : "\(store.absoluteQueue.count)")
                }

                Section("Умные категории") {
                    ForEach([SafetyCategory.mustDelete, .recommended, .review, .protected]) { cat in
                        let cnt = store.categoryCount(cat)
                        sidebarRow(
                            .category(cat),
                            icon: cat.symbolName,
                            color: cat.color,
                            title: cat.shortTitle,
                            badge: cnt > 0 ? "\(cnt)" : nil
                        )
                    }
                }

                Section("Глубокий анализ") {
                    ForEach(ClutterSection.allCases) { sec in
                        let cnt = store.sectionCount(sec)
                        sidebarRow(
                            .deepFiles(sec),
                            icon: sec.symbolName,
                            color: sec.accentColor,
                            title: sec.title,
                            badge: cnt > 0 ? "\(cnt)" : nil
                        )
                    }
                }

                Section("Питание") {
                    let pct = battery.snapshot?.currentCapacity ?? 0
                    sidebarRow(
                        .battery,
                        icon: battery.config.enabled ? "battery.100percent.bolt" : "battery.75",
                        color: .green,
                        title: "Батарея и лимит",
                        badge: battery.config.enabled ? "\(pct)%/\(battery.config.limitPercent)%" : "\(pct)%"
                    )
                }

                Section("Система") {
                    sidebarRow(
                        .settings,
                        icon: "gearshape.fill",
                        color: .gray,
                        title: "Настройки и защита",
                        badge: store.smartDeleteActive ? "SD" : nil
                    )
                }
            }
            .listStyle(.sidebar)

            Divider()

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
        }
    }

    private func sidebarRow(_ dest: SidebarDestination, icon: String, color: Color, title: String, badge: String?) -> some View {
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

    @ViewBuilder
    private var detailContent: some View {
        switch store.selectedDestination {
        case .dashboard:
            DashboardView(store: store, battery: battery, memory: memory)
        case .apps:
            AppsListView(store: store)
        case .hiddenAndSteam:
            HiddenAndSteamView(store: store)
        case .diskExplorer:
            DiskExplorerView(store: store)
        case .memory:
            MemoryView(memory: memory)
        case .absoluteDeleter:
            AbsoluteDeleterView(store: store)
        case .category(let cat):
            DeepFilesView(store: store, fixedCategory: cat)
        case .deepFiles:
            DeepFilesView(store: store, fixedCategory: nil)
        case .battery:
            BatteryView(battery: battery)
        case .settings:
            SettingsView(store: store)
        }
    }

    private var historyPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("История очисток").font(.headline)
                Spacer()
                Text("Всего: \(RUFormat.bytes(store.totalFreedAllTime))")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.green)
            }
            Divider()
            if store.history.isEmpty {
                Text("Пока нет выполненных очисток.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 12)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(store.history.prefix(20)) { entry in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(entry.summary).font(.caption.weight(.semibold)).lineLimit(1)
                                    Spacer()
                                    Text(RUFormat.bytes(entry.freedBytes)).font(.caption.monospacedDigit()).foregroundStyle(.green)
                                }
                                Text("\(RUFormat.shortDate(entry.date)) · \(RUFormat.items(entry.itemCount))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Divider()
                        }
                    }
                }
                .frame(maxHeight: 280)
            }
        }
        .padding(14)
        .frame(width: 320)
    }
}
