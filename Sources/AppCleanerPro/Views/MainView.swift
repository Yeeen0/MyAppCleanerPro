import SwiftUI
import UniformTypeIdentifiers
import SharedCore

struct MainView: View {
    @Bindable var store: ScannerStore
    var battery: BatteryService
    var memory: MemoryService
    let services: OnDemandServices

    @State private var isWindowDropTarget: Bool = false
    @State private var motionPolicy = MotionPolicy()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    // Progress, toasts and the sidebar are separate views on purpose: each redraws alone, while the open
    // screen stays untouched.
    var body: some View {
        NavigationSplitView {
            SidebarView(store: store, battery: battery, memory: memory)
                .navigationSplitViewColumnWidth(
                    min: DesignMetrics.sidebarMin,
                    ideal: DesignMetrics.sidebarCompactIdeal,
                    max: DesignMetrics.sidebarMax
                )
        } detail: {
            detailContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(CanvasBackground())
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    StatusOverlay(store: store, motionPolicy: motionPolicy)
                }
        }
        .toolbar { MainToolbar(store: store) }
        .overlay { if isWindowDropTarget { dropHint } }
        .onDrop(of: [.fileURL], isTargeted: $isWindowDropTarget) { providers in
            FileDrop.load(providers) { store.inspectDroppedURLs([$0]) }
        }
        .sheet(item: $store.inspectedApp) { app in
            AppDetailSheet(app: app, store: store, services: services)
        }
        .sheet(item: $store.smartDeleteApp) { app in
            AppDetailSheet(app: app, store: store, services: services)
        }
        .sheet(isPresented: $store.isPaletteOpen) {
            CommandPaletteView(store: store, battery: battery, memory: memory)
        }
        .sheet(item: $store.presentedReceipt) { receipt in
            VStack(spacing: 0) {
                ScrollView {
                    ReceiptCardView(
                        receipt: receipt,
                        canUndoThisReceipt: store.canUndoReceipt(receipt),
                        showSoftLandingArtwork: store.receipts.first?.id == receipt.id && receipt.isFullyReversible,
                        onUndo: { store.undoReceipt(receipt) },
                        onRefreshMeasurement: { store.resampleReceipt(receipt) },
                        onDismiss: { store.presentedReceipt = nil },
                        onOpenFDA: { SystemSettings.openFullDiskAccess() }
                    )
                    .padding(20)
                }
                Divider()
                HStack {
                    Button("Закрыть") { store.presentedReceipt = nil }
                        .keyboardShortcut(.cancelAction)
                    Spacer()
                    if store.canUndoReceipt(receipt) {
                        Button("Вернуть \(RUFormat.items(receipt.movedToTrash + receipt.quarantined))  ⌘Z") {
                            store.undoReceipt(receipt)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
            .frame(width: 620)
            .frame(minHeight: 320, maxHeight: 620)
            .background(CanvasBackground())
        }
        .alert(
            store.pendingURLRequest?.command.confirmationTitle ?? "Подтверждение действия",
            isPresented: Binding(
                get: { store.pendingURLRequest != nil },
                set: { if !$0 { store.cancelPendingURLRequest() } }
            ),
            presenting: store.pendingURLRequest
        ) { request in
            Button("Отмена", role: .cancel) { store.cancelPendingURLRequest(id: request.id) }
            Button("Выполнить") { store.confirmPendingURLRequest(id: request.id) }
        } message: { request in
            Text(request.command.confirmationMessage)
        }
        .alert("Не всё удалось удалить", isPresented: Binding(
            get: { store.lastTrashError != nil },
            set: { if !$0 { clearError() } }
        )) {
            if store.lastTrashNeedsFDA {
                Button("Открыть «Доступ к диску»") {
                    SystemSettings.openFullDiskAccess()
                    clearError()
                }
            }
            Button("OK") { clearError() }
        } message: {
            Text(store.lastTrashError ?? "")
        }
        .environment(motionPolicy)
    }

    private func clearError() {
        store.lastTrashError = nil
        store.lastTrashNeedsFDA = false
    }

    private var dropHint: some View {
        let palette = AppPalette.resolve(scheme: scheme)
        return RoundedRectangle(cornerRadius: DesignMetrics.radiusPanel, style: .continuous)
            .strokeBorder(palette.actionFill, style: StrokeStyle(lineWidth: 2.5, dash: [10, 6]))
            .background(palette.selection.opacity(0.55).clipShape(RoundedRectangle(cornerRadius: DesignMetrics.radiusPanel, style: .continuous)))
            .overlay {
                VStack(spacing: 12) {
                    AppArtworkView(id: "07-DropGuide", fallbackSymbol: "arrow.down.app.fill", size: 84, enableHoverTilt: false)
                    Text("Отпустите .app для полного разбора файлов")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(palette.ink)
                    Text("Удаление не начнётся автоматически — сначала откроется таблица связей и последствий.")
                        .font(.caption)
                        .foregroundStyle(palette.muted)
                }
                .padding(24)
            }
            .padding(isWindowDropTarget ? 8 : 14)
            .animation(motionPolicy.spring(duration: 0.21, bounce: 0.06, reduceMotion: reduceMotion), value: isWindowDropTarget)
            .allowsHitTesting(false)
    }

    @ViewBuilder
    private var detailContent: some View {
        switch store.selectedDestination {
        case .dashboard:
            DashboardView(store: store, battery: battery, memory: memory)
        case .apps:
            AppsListView(store: store, services: services)
        case .hiddenAndSteam:
            HiddenAndSteamView(store: store)
        case .diskExplorer:
            DiskExplorerView(store: store)
        case .devStorage:
            DevStorageView(store: store, service: services.devStorage)
        case .freeSpace:
            FreeSpaceView(service: services.freeSpace)
        case .memory:
            MemoryView(memory: memory)
        case .absoluteDeleter:
            AbsoluteDeleterView(store: store)
        case .category(let cat):
            DeepFilesView(store: store, fixedCategory: cat)
        case .deepFiles:
            DeepFilesView(store: store, fixedCategory: nil)
        case .startupAudit:
            StartupAuditView(service: services.startup)
        case .battery:
            BatteryView(battery: battery, store: store)
        case .settings:
            SettingsView(store: store, battery: battery)
        }
    }
}

// MARK: - Toolbar

private struct MainToolbar: ToolbarContent {
    @Bindable var store: ScannerStore
    @State private var showHistory: Bool = false

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if store.canUndo {
                Button {
                    store.undoLastDeletion()
                } label: {
                    Label("Отменить", systemImage: "arrow.uturn.backward")
                }
                .help("Вернуть последнее удалённое из Корзины (⌘Z)")
            }
            ScanToolbarItem(store: store)
            Button {
                store.isPaletteOpen = true
            } label: {
                Label("Быстрый поиск", systemImage: "command")
            }
            .help("Быстрый поиск по разделам, приложениям и действиям (⌘K)")
            Button {
                showHistory.toggle()
            } label: {
                Label("История", systemImage: "clock.arrow.circlepath")
            }
            .help("История очисток")
            .popover(isPresented: $showHistory) { HistoryPopover(store: store) }
        }
    }
}

private struct ScanToolbarItem: View {
    var store: ScannerStore

    var body: some View {
        if store.isScanning {
            HStack(spacing: 8) {
                ProgressView().scaleEffect(0.6)
                Text("\(Int(store.scanProgress * 100))%")
                    .font(.caption.monospacedDigit())
                Button("Стоп") { store.cancelScan() }
                    .controlSize(.small)
                    .disabled(store.isStoppingScan)
            }
        } else {
            Button {
                store.startFullScan()
            } label: {
                Label("Сканировать", systemImage: "magnifyingglass")
            }
            .help("Полное сканирование (⌘R)")
        }
    }
}

// MARK: - Deletion progress and toasts

private struct StatusOverlay: View {
    var store: ScannerStore
    var motionPolicy: MotionPolicy
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let hasBanner = store.isDeleting || store.latestReceipt != nil || store.toast != nil
        if hasBanner {
            Group {
                if store.isDeleting {
                    DeletionCard(store: store)
                } else if let receipt = store.latestReceipt {
                    CompactReceiptBanner(
                        receipt: receipt,
                        canUndoThisReceipt: store.canUndoReceipt(receipt),
                        onInspect: { store.presentedReceipt = receipt },
                        onUndo: { store.undoReceipt(receipt) },
                        onDismiss: { store.latestReceipt = nil }
                    )
                    .transition(motionPolicy.allowsSpatialMotion(reduceMotion: reduceMotion) ? .move(edge: .bottom).combined(with: .opacity) : .opacity)
                } else if let toast = store.toast {
                    ToastView(toast: toast, store: store)
                        .transition(motionPolicy.allowsSpatialMotion(reduceMotion: reduceMotion) ? .move(edge: .bottom).combined(with: .opacity) : .opacity)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .animation(motionPolicy.spring(duration: 0.30, bounce: 0.08, reduceMotion: reduceMotion), value: store.latestReceipt?.id)
            .animation(motionPolicy.easeOut(duration: 0.2, reduceMotion: reduceMotion), value: store.toast)
        }
    }
}

private struct ToastView: View {
    let toast: ScannerStore.Toast
    var store: ScannerStore

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "info.circle.fill").foregroundStyle(Color.accentColor)
            Text(toast.text).font(.subheadline.weight(.medium))
            if toast.canUndo && store.canUndo {
                Button("Отменить") { store.undoLastDeletion() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThickMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.8))
        .shadow(radius: 10)
    }
}

private struct DeletionCard: View {
    var store: ScannerStore

    var body: some View {
        let state = store.deletion
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                ProgressView().scaleEffect(0.75)
                Text(state.label)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if state.totalCount > 0 {
                    Text("\(state.currentIndex) / \(state.totalCount)")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Button("Остановить") { store.cancelActiveDeletion() }
                    .controlSize(.small)
                    .disabled(store.isStoppingDeletion)
            }
            ProgressView(value: state.fraction)
                .tint(.red)
            HStack {
                Text(state.currentItem)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                if state.completedBytes > 0 {
                    Text("Освобождено: \(RUFormat.bytes(state.completedBytes))")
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
    }
}

// MARK: - History

private struct HistoryPopover: View {
    var store: ScannerStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("История очисток").font(.headline)
                Spacer()
                VStack(alignment: .trailing, spacing: 1) {
                    Text("Освобождено: \(RUFormat.bytes(store.totalFreedAllTime))")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.green)
                    if store.totalMovedToTrashAllTime > 0 {
                        Text("В Корзину: \(RUFormat.bytes(store.totalMovedToTrashAllTime))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Divider()
            if store.receipts.isEmpty && store.history.isEmpty {
                Text("Пока нет выполненных очисток.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 12)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        if !store.receipts.isEmpty {
                            Text("Квитанции операций")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                            ForEach(store.receipts.prefix(12)) { receipt in
                                Button {
                                    store.presentedReceipt = receipt
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack {
                                            Text(receipt.headlineTitle)
                                                .font(.caption.weight(.semibold))
                                                .lineLimit(1)
                                            Spacer()
                                            Text(OperationReceipt.formattedSignedDelta(receipt.primaryObservation?.delta))
                                                .font(.caption.monospacedDigit())
                                                .foregroundStyle(receipt.permanentlyDeleted > 0 ? .green : .secondary)
                                        }
                                        Text("\(RUFormat.shortDate(receipt.date)) · \(receipt.subtitleMetrics)")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .buttonStyle(.plain)
                                Divider()
                            }
                        }
                        ForEach(store.history.prefix(10)) { entry in
                            historyRow(entry)
                            Divider()
                        }
                    }
                }
                .frame(maxHeight: 320)
            }
        }
        .padding(14)
        .frame(width: 320)
    }

    private func historyRow(_ entry: CleanupHistoryEntry) -> some View {
        let modeNote: String = {
            switch entry.actionKind {
            case .movedToTrash:
                return "· Корзина"
            case .quarantined:
                return "· Карантин"
            case .permanentlyDeleted:
                if let delta = entry.volumeDeltaBytes {
                    return "· на диске \(OperationReceipt.formattedSignedDelta(delta))"
                }
                return "· навсегда"
            case .legacy:
                return ""
            }
        }()
        let sizeColor: Color = (entry.actionKind == .movedToTrash || entry.actionKind == .quarantined) ? .secondary : .green

        return VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(entry.summary)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                Text(RUFormat.bytes(entry.freedBytes))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(sizeColor)
            }
            Text("\(RUFormat.shortDate(entry.date)) · \(RUFormat.items(entry.itemCount)) \(modeNote)")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}
