import SwiftUI
import Charts
import AppKit
import SharedCore

struct DashboardView: View {
    @Bindable var store: ScannerStore
    var battery: BatteryService
    var memory: MemoryService
    @State private var showEmptyTrashConfirm: Bool = false
    @State private var showTrashInspector: Bool = false

    private var chartCategories: [(category: SafetyCategory, bytes: Int64)] {
        [SafetyCategory.mustDelete, .recommended, .review]
            .map { ($0, store.categoryBytes($0)) }
            .filter { $0.1 > 0 }
    }

    private var topSpaceHogs: [InstalledAppItem] {
        Array(store.apps.filter { !$0.isSystemApp }.sorted { $0.totalBytes > $1.totalBytes }.prefix(8))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                headerBanner

                if !store.hasFullDiskAccess {
                    fdaBanner
                }

                if store.isScanning {
                    ScanProgressCard(store: store)
                }

                storageHeroCard

                kpiRow

                if store.hasCompletedScan {
                    chartsRow
                    smartInsightsSection
                    if !store.growth.isEmpty { growthCard }
                } else if !store.isScanning && !store.isLoadingSavedScan {
                    emptyScanCallout
                }

                if battery.snapshot != nil {
                    batterySummaryCard
                }
                quickSystemRow
            }
            .padding(20)
        }
        .onAppear {
            battery.beginLiveUpdates()
            memory.beginLiveUpdates()
        }
        .onDisappear {
            battery.endLiveUpdates()
            memory.endLiveUpdates()
        }
        .sheet(isPresented: $store.showSafeCleanupConfirm) {
            SafeCleanupConfirmSheet(store: store)
        }
        .sheet(isPresented: $showTrashInspector) {
            TrashInspectorSheet(store: store)
        }
        .alert("Очистить Корзину навсегда?", isPresented: $showEmptyTrashConfirm) {
            Button("Отмена", role: .cancel) {}
            Button("Очистить (\(RUFormat.bytes(store.trashBytes)))", role: .destructive) {
                store.emptyTrash()
            }
        } message: {
            Text("Все файлы в Корзине macOS (\(RUFormat.bytes(store.trashBytes))) будут удалены безвозвратно.")
        }
    }

    private var headerBanner: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Обзор Mac")
                    .font(.system(size: 28, weight: .bold))
                HStack(spacing: 8) {
                    if let last = store.lastScanDate {
                        let durText = store.lastScanDuration.map { String(format: " · за %.1f сек", $0) } ?? ""
                        Text("\(store.loadedFromCache ? "Сохранённый скан" : "Проверено"): \(RUFormat.relativeTimestamp(last))\(durText)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Нажмите «Полное сканирование», чтобы проанализировать все приложения и файлы.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    if store.scanHistory.count >= 2 {
                        let delta = store.scanHistory[0].freeDiskBytes - store.scanHistory[1].freeDiskBytes
                        if abs(delta) >= 50_000_000 {
                            let label = delta > 0
                                ? "+\(RUFormat.bytes(delta)) свободно"
                                : "−\(RUFormat.bytes(-delta)) свободно"
                            Text(label)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .foregroundStyle(delta > 0 ? .green : .orange)
                                .background((delta > 0 ? Color.green : Color.orange).opacity(0.14), in: Capsule())
                        }
                    }
                }
            }
            Spacer()
            if store.isScanning {
                Button(role: .cancel) {
                    store.cancelScan()
                } label: {
                    Label("Остановить", systemImage: "stop.circle.fill")
                }
                .controlSize(.large)
                .disabled(store.isStoppingScan)
            } else {
                Button {
                    store.startFullScan()
                } label: {
                    Label(store.hasCompletedScan ? "Пересканировать" : "Полное сканирование", systemImage: "magnifyingglass.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
        }
    }

    private var fdaBanner: some View {
        CardSurface(padding: 12) {
            HStack(spacing: 12) {
                Image(systemName: "shield.lefthalf.filled.badge.checkmark")
                    .font(.title2)
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Рекомендуется «Доступ к диску» (Full Disk Access)")
                        .font(.subheadline.weight(.semibold))
                    Text("Чтобы видеть абсолютно все системные кэши, контейнеры и остатки в ~/Library, разрешите доступ в Настройках macOS.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Открыть настройки") {
                    SystemSettings.openFullDiskAccess()
                }
                .controlSize(.small)
            }
        }
    }

    /// What has grown since the previous scan. Answers the usual question "where did the space go?".
    private var growthCard: some View {
        CardSurface {
            VStack(alignment: .leading, spacing: 10) {
                Label("Что выросло с прошлого скана", systemImage: "chart.line.uptrend.xyaxis")
                    .font(.headline)
                ForEach(store.growth) { item in
                    HStack(spacing: 10) {
                        FileIconView(path: item.path, size: 22)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.title).font(.subheadline.weight(.medium)).lineLimit(1)
                            Text(item.path).font(.caption2).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 1) {
                            Text("+\(RUFormat.bytes(item.deltaBytes))")
                                .font(.subheadline.weight(.bold).monospacedDigit())
                                .foregroundStyle(.orange)
                            Text("сейчас \(RUFormat.bytes(item.currentBytes))")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Button { revealInFinder(URL(fileURLWithPath: item.path)) } label: { Image(systemName: "folder") }
                            .controlSize(.small)
                            .help("Показать в Finder")
                    }
                }
            }
        }
    }

    private var storageHeroCard: some View {
        let ov = store.diskOverview
        let total = max(1.0, Double(ov.totalBytes))
        let usedFraction = Double(ov.usedBytes) / total
        let mustFraction = Double(ov.reclaimableMustDeleteBytes) / total
        let recFraction = Double(ov.reclaimableRecommendedBytes) / total

        return CardSurface {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("Хранилище Mac", systemImage: "internaldrive.fill")
                        .font(.headline)
                    Spacer()
                    Text("Свободно \(RUFormat.systemBytes(ov.freeBytes)) из \(RUFormat.systemBytes(ov.totalBytes))")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                }

                GeometryReader { geo in
                    let w = geo.size.width
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.secondary.opacity(0.15))
                        HStack(spacing: 1) {
                            let usedOther = max(0.0, usedFraction - mustFraction - recFraction)
                            Rectangle().fill(Color.blue.opacity(0.7)).frame(width: max(0, w * usedOther))
                            if recFraction > 0 {
                                Rectangle().fill(Color.orange).frame(width: max(4, w * recFraction))
                            }
                            if mustFraction > 0 {
                                Rectangle().fill(Color.red).frame(width: max(4, w * mustFraction))
                            }
                        }
                        .clipShape(Capsule())
                    }
                }
                .frame(height: 16)

                HStack(spacing: 16) {
                    legendDot(.blue.opacity(0.7), "Занято: \(RUFormat.systemBytes(ov.usedBytes))")
                    legendDot(.red, "Обязательно удалить: \(RUFormat.bytes(ov.reclaimableMustDeleteBytes))")
                    legendDot(.orange, "Рекомендую: \(RUFormat.bytes(ov.reclaimableRecommendedBytes))")
                    legendDot(.secondary.opacity(0.3), "Свободно: \(RUFormat.systemBytes(ov.freeBytes))")
                }
                .font(.caption)
            }
        }
    }

    private func legendDot(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(text).foregroundStyle(.secondary)
        }
    }

    private var kpiRow: some View {
        let ov = store.diskOverview
        return LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
            kpiCard(
                title: "Обязательно удалить",
                value: RUFormat.bytes(ov.reclaimableMustDeleteBytes),
                subtitle: "\(store.categoryCount(.mustDelete)) объектов",
                icon: "flame.fill",
                color: .red
            ) { store.selectedDestination = .category(.mustDelete) }

            kpiCard(
                title: "Рекомендую убрать",
                value: RUFormat.bytes(ov.reclaimableRecommendedBytes),
                subtitle: "\(store.categoryCount(.recommended)) объектов",
                icon: "sparkles",
                color: .orange
            ) { store.selectedDestination = .category(.recommended) }

            kpiCard(
                title: "Найдено приложений",
                value: "\(store.apps.count)",
                subtitle: "\(store.apps.filter { !$0.isProtected }.count) сторонних",
                icon: "square.grid.2x2.fill",
                color: .blue
            ) { store.selectedDestination = .apps }

            let historySubtitle: String = {
                let permCount = store.historyTotals.permanentCount
                let trashed = store.totalMovedToTrashAllTime
                if trashed > 0 {
                    return "В Корзину: \(RUFormat.bytes(trashed))"
                }
                return "\(permCount > 0 ? permCount : store.history.count) очисток"
            }()

            kpiCard(
                title: "Освобождено на диске",
                value: RUFormat.bytes(store.totalFreedAllTime),
                subtitle: historySubtitle,
                icon: "leaf.fill",
                color: .green
            ) {}
        }
    }

    private func kpiCard(title: String, value: String, subtitle: String, icon: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            CardSurface(padding: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Image(systemName: icon)
                            .foregroundStyle(color)
                            .font(.system(size: 15, weight: .semibold))
                        Spacer()
                    }
                    Text(value)
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                        .foregroundStyle(.primary)
                    Text(title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .buttonStyle(.plain)
    }

    private var chartsRow: some View {
        HStack(alignment: .top, spacing: 14) {
            CardSurface {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Что можно освободить")
                        .font(.headline)
                    if chartCategories.isEmpty {
                        Text("Диск выглядит чисто!")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 180)
                    } else {
                        Chart(chartCategories, id: \.category) { entry in
                            SectorMark(
                                angle: .value("Размер", entry.bytes),
                                innerRadius: .ratio(0.6),
                                angularInset: 2
                            )
                            .cornerRadius(4)
                            .foregroundStyle(entry.category.color)
                        }
                        .frame(height: 180)

                        VStack(spacing: 6) {
                            ForEach(chartCategories, id: \.category) { entry in
                                HStack {
                                    Circle().fill(entry.category.color).frame(width: 8, height: 8)
                                    Text(entry.category.shortTitle).font(.caption)
                                    Spacer()
                                    Text(RUFormat.bytes(entry.bytes)).font(.caption.weight(.semibold).monospacedDigit())
                                }
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: 320)

            CardSurface {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Топ-8 самых «тяжёлых» программ (с данными)")
                        .font(.headline)
                    if topSpaceHogs.isEmpty {
                        Text("Сторонние приложения не найдены")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 220)
                    } else {
                        Chart(topSpaceHogs) { app in
                            BarMark(
                                x: .value("ГБ", Double(app.totalBytes) / 1_000_000_000.0),
                                y: .value("Приложение", app.name)
                            )
                            .foregroundStyle(app.category.color.gradient)
                            .cornerRadius(5)
                            .annotation(position: .trailing) {
                                Text(RUFormat.bytes(app.totalBytes))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .chartXAxisLabel("Гигабайт (ГБ)")
                        .frame(height: 220)
                    }
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var smartInsightsSection: some View {
        let installers = store.clutter.filter { $0.section == .installers }
        let orphans = store.clutter.filter { $0.section == .orphans }
        let unusedApps = store.apps.filter { !$0.isProtected && ($0.unusedDays ?? 0) >= 90 }
        let dupCopies = store.clutter.filter { $0.section == .duplicates && !$0.isOriginalCopy }
        let mustDeleteFiles = store.mustDeleteClutterItems()
        let mustDeleteBytes = mustDeleteFiles.reduce(Int64(0)) { $0 + $1.sizeBytes }

        return CardSurface {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Label("Умные рекомендации", systemImage: "lightbulb.fill")
                        .font(.headline)
                        .foregroundStyle(.yellow)
                    Spacer()
                    if !mustDeleteFiles.isEmpty {
                        Button {
                            store.showSafeCleanupConfirm = true
                        } label: {
                            Label("Безопасная очистка (\(RUFormat.bytes(mustDeleteBytes)))", systemImage: "trash.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                    }
                }

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    insightTile(
                        icon: "opticaldiscdrive.fill",
                        color: .red,
                        title: "Забытые установщики: \(installers.count)",
                        detail: "Файлы .dmg / .pkg / .zip на \(RUFormat.bytes(installers.reduce(0) { $0 + $1.sizeBytes }))"
                    ) { store.selectedDestination = .deepFiles(.installers) }

                    insightTile(
                        icon: "puzzlepiece.extension.fill",
                        color: .orange,
                        title: "Остатки программ: \(orphans.count)",
                        detail: "Хвосты в ~/Library на \(RUFormat.bytes(orphans.reduce(0) { $0 + $1.sizeBytes }))"
                    ) { store.selectedDestination = .deepFiles(.orphans) }

                    insightTile(
                        icon: "zzz",
                        color: .purple,
                        title: "Не открывались >90 дн.: \(unusedApps.count)",
                        detail: "Приложений на \(RUFormat.bytes(unusedApps.reduce(0) { $0 + $1.totalBytes }))"
                    ) { store.selectedDestination = .category(.recommended) }

                    insightTile(
                        icon: "doc.on.doc.fill",
                        color: .pink,
                        title: "Дубликаты файлов: \(dupCopies.count)",
                        detail: "Точные копии (SHA-256) на \(RUFormat.bytes(dupCopies.reduce(0) { $0 + $1.sizeBytes }))"
                    ) { store.selectedDestination = .deepFiles(.duplicates) }
                }
            }
        }
    }

    private func insightTile(icon: String, color: Color, title: String, detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(color)
                    .frame(width: 34, height: 34)
                    .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            .padding(10)
            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }

    private var emptyScanCallout: some View {
        CardSurface(padding: 28) {
            VStack(spacing: 12) {
                Image(systemName: "sparkles.rectangle.stack.fill")
                    .font(.system(size: 46))
                    .foregroundStyle(Color.accentColor)
                Text("Глубокий аудит всех файлов Mac")
                    .font(.title2.weight(.bold))
                Text("AppCleaner Pro просканирует все приложения, скрытые папки в Library, забытые установщики, дубликаты, кэши и автозапуск — и разложит всё по категориям безопасности.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 520)
                Button {
                    store.startFullScan()
                } label: {
                    Label("Начать полное сканирование", systemImage: "play.fill")
                        .padding(.horizontal, 12)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding(.top, 4)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var quickSystemRow: some View {
        HStack(spacing: 12) {
            CardSurface(padding: 14) {
                HStack(spacing: 12) {
                    Image(systemName: "memorychip.fill").font(.title2).foregroundStyle(.purple)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("RAM: \(memory.snapshot.usedPercent)% занято")
                            .font(.subheadline.weight(.bold))
                        Text("Swap: \(RUFormat.systemBytes(Int64(memory.snapshot.swapUsedBytes))) · Нагрузка: \(memory.snapshot.pressureLevel)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Оптимизировать") {
                        store.selectedDestination = .memory
                    }
                    .controlSize(.small)
                }
            }

            CardSurface(padding: 14) {
                HStack(spacing: 12) {
                    Image(systemName: "trash.fill").font(.title2).foregroundStyle(store.trashBytes > 100_000_000 ? .red : .secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Корзина: \(RUFormat.bytes(store.trashBytes))")
                            .font(.subheadline.weight(.bold))
                        Text("Файлы внутри ~/.Trash")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if store.trashBytes > 0 {
                        Button("Состав") {
                            showTrashInspector = true
                        }
                        .controlSize(.small)
                        Button("Очистить") {
                            showEmptyTrashConfirm = true
                        }
                        .controlSize(.small)
                        .tint(.red)
                    } else {
                        Text("Пусто").font(.caption2).foregroundStyle(.tertiary)
                    }
                }
            }
        }
    }

    private var batterySummaryCard: some View {
        CardSurface {
            HStack(spacing: 16) {
                let pct = battery.snapshot?.currentCapacity ?? 0
                let health = battery.snapshot?.healthPercent ?? 0
                let cycles = battery.snapshot?.cycleCount ?? 0

                ZStack {
                    Circle().stroke(Color.secondary.opacity(0.2), lineWidth: 6)
                    Circle()
                        .trim(from: 0, to: CGFloat(pct) / 100.0)
                        .stroke(pct <= 20 ? Color.red : Color.green, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text("\(pct)%")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                }
                .frame(width: 54, height: 54)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text("Защита батареи")
                            .font(.headline)
                        if battery.config.enabled {
                            Text("Лимит \(battery.config.limitPercent)%")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .foregroundStyle(.green)
                                .background(Color.green.opacity(0.15), in: Capsule())
                        }
                    }
                    Text("Здоровье: \(health)% · Циклов: \(cycles) · \(battery.statusMessage)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button("Настроить лимит") {
                    store.selectedDestination = .battery
                }
                .controlSize(.regular)
            }
        }
    }
}

struct SafeCleanupConfirmSheet: View {
    var store: ScannerStore
    @Environment(\.dismiss) private var dismiss
    @State private var plan: DeletionPlan?

    private var activePlan: DeletionPlan {
        plan ?? DeletionPlan.forClutterItems(
            DuplicateGroupReconciler.splitBySurvivingCopy(
                deleting: store.mustDeleteClutterItems(),
                all: store.clutter
            ).allowed,
            summary: "Безопасная очистка («Обязательно удалить»)",
            mode: .trash
        )
    }

    var body: some View {
        let snapshot = activePlan

        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "flame.fill").foregroundStyle(.red).font(.title2)
                Text("Безопасная очистка")
                    .font(.title3.weight(.bold))
                Spacer()
                Text("\(RUFormat.items(snapshot.items.count)) · \(RUFormat.bytes(snapshot.totalBytes))")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            Text("Эти файлы будут перемещены в **Корзину macOS** (можно вернуть через ⌘Z). Системные и защищённые файлы исключены.")
                .font(.caption)
                .foregroundStyle(.secondary)

            List(snapshot.items) { item in
                HStack(spacing: 10) {
                    FileIconView(path: item.url.path, size: 24)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.title).font(.subheadline.weight(.medium))
                        Text(item.reason).font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(RUFormat.bytes(item.sizeBytes))
                        .font(.caption.weight(.semibold).monospacedDigit())
                }
            }
            .frame(minHeight: 260, maxHeight: 380)

            HStack {
                Button("Отмена") { dismiss() }
                Spacer()
                Button(role: .destructive) {
                    store.execute(snapshot)
                    dismiss()
                } label: {
                    Label("Переместить в Корзину (\(RUFormat.bytes(snapshot.totalBytes)))", systemImage: "trash.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(snapshot.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 620)
        .onAppear {
            if plan == nil {
                let check = DuplicateGroupReconciler.splitBySurvivingCopy(
                    deleting: store.mustDeleteClutterItems(),
                    all: store.clutter
                )
                plan = DeletionPlan.forClutterItems(
                    check.allowed,
                    summary: "Безопасная очистка («Обязательно удалить»)",
                    mode: .trash
                )
            }
        }
    }
}

/// Separate from the dashboard, so ten progress updates a second redraw only this card and not the charts.
private struct TrashInspectorSheet: View {
    var store: ScannerStore
    @Environment(\.dismiss) private var dismiss

    @State private var items: [FolderChildItem] = []
    @State private var isLoading: Bool = true
    @State private var pendingDeleteItem: FolderChildItem?
    @State private var showEmptyAllConfirm: Bool = false

    private let trashURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")

    var body: some View {
        let displayedBytes = isLoading ? store.trashBytes : items.reduce(Int64(0)) { $0 + $1.sizeBytes }
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "trash.fill").foregroundStyle(.red).font(.title2)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Состав Корзины (~/.Trash)")
                        .font(.title3.weight(.bold))
                    Text("\(RUFormat.items(items.count)) · \(RUFormat.bytes(displayedBytes))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button { loadTrash() } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .controlSize(.small)
                .disabled(isLoading)
                .help("Обновить список Корзины")
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            Divider()

            if isLoading {
                LoadingRow(text: "Подсчёт размеров файлов в Корзине...")
                    .frame(maxWidth: .infinity, minHeight: 240)
            } else if items.isEmpty {
                VStack(spacing: 10) {
                    EmptyNote(icon: "checkmark.circle", text: "Корзина пуста или macOS запрещает её чтение.")
                    if !store.hasFullDiskAccess {
                        Button("Открыть «Доступ к диску»") {
                            SystemSettings.openFullDiskAccess()
                        }
                        .controlSize(.small)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 240)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(items) { item in
                            HStack(spacing: 10) {
                                FileIconView(path: item.url.path, size: 28)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.name)
                                        .font(.subheadline.weight(.medium))
                                        .lineLimit(1)
                                    ProgressView(value: min(100, item.percentOfParent), total: 100)
                                        .progressViewStyle(.linear)
                                        .tint(.red.opacity(0.75))
                                }
                                SizeText(bytes: item.sizeBytes, logicalBytes: item.logicalBytes)
                                    .frame(width: 110, alignment: .trailing)
                                Button { revealInFinder(item.url) } label: {
                                    Image(systemName: "folder")
                                }
                                .controlSize(.small)
                                .help("Показать в Finder")
                                Button(role: .destructive) {
                                    pendingDeleteItem = item
                                } label: {
                                    Image(systemName: "flame.fill")
                                }
                                .controlSize(.small)
                                .buttonStyle(.borderedProminent)
                                .tint(.red)
                                .help("Удалить навсегда")
                            }
                            .padding(8)
                            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
                .frame(minHeight: 260, maxHeight: 420)
            }

            Divider()

            HStack {
                Button("Закрыть") { dismiss() }
                Spacer()
                Button(role: .destructive) {
                    showEmptyAllConfirm = true
                } label: {
                    Label("Очистить всю Корзину (\(RUFormat.bytes(displayedBytes)))", systemImage: "trash.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(items.isEmpty || store.isDeleting)
            }
        }
        .padding(20)
        .frame(width: 660)
        .onAppear { loadTrash() }
        .onChange(of: store.isDeleting) { _, deleting in
            if !deleting { loadTrash() }
        }
        .alert("Удалить объект из Корзины навсегда?", isPresented: Binding(
            get: { pendingDeleteItem != nil },
            set: { if !$0 { pendingDeleteItem = nil } }
        )) {
            Button("Отмена", role: .cancel) { pendingDeleteItem = nil }
            if let item = pendingDeleteItem {
                Button("Удалить навсегда (\(RUFormat.bytes(item.sizeBytes)))", role: .destructive) {
                    store.deleteSubpaths([(item.url, item.sizeBytes)], summary: "Корзина: \(item.name)", permanent: true)
                    pendingDeleteItem = nil
                }
            }
        } message: {
            if let item = pendingDeleteItem {
                Text("«\(item.name)» будет удалён безвозвратно. Остальные файлы в Корзине останутся нетронутыми.")
            }
        }
        .alert("Очистить всю Корзину навсегда?", isPresented: $showEmptyAllConfirm) {
            Button("Отмена", role: .cancel) {}
            Button("Очистить (\(RUFormat.bytes(store.trashBytes)))", role: .destructive) {
                store.emptyTrash()
                dismiss()
            }
        } message: {
            Text("Все файлы в Корзине macOS (\(RUFormat.bytes(store.trashBytes))) будут удалены безвозвратно.")
        }
    }

    private func loadTrash() {
        isLoading = true
        let target = trashURL
        Task.detached(priority: .userInitiated) {
            DirectorySizeCache.shared.beginSession()
            defer { DirectorySizeCache.shared.endSession() }
            let scanned = HiddenDataScanner.scanDirectoryChildren(at: target, includeHidden: true, maxChildren: 80)
            await MainActor.run {
                items = scanned
                isLoading = false
            }
        }
    }
}

private struct ScanProgressCard: View {
    var store: ScannerStore

    var body: some View {
        CardSurface {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    ProgressView()
                        .scaleEffect(0.8)
                    Text(store.scanPhase)
                        .font(.headline)
                    Spacer()
                    Text("\(Int(store.scanProgress * 100))%")
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                ProgressView(value: store.scanProgress)
                    .tint(.accentColor)
                Text("Проверено объектов: \(store.scannedCount)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
