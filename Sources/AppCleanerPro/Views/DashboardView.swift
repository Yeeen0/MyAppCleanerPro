import SwiftUI
import AppKit
import SharedCore

/// AppCleaner Pro v4.0 Overview matching Astra's `Overview-Dark.png` / `Overview-Light.png`:
/// one calm free-space hero metric, single primary CTA («Мне нужно место…»), honest volume capacity bar,
/// «Что выросло» list jumping straight into the Disk Map Slice, and one recovery-cost card («Можно пересобрать»).
struct DashboardView: View {
    @Bindable var store: ScannerStore
    var battery: BatteryService
    var memory: MemoryService

    @State private var showEmptyTrashConfirm: Bool = false
    @State private var showTrashInspector: Bool = false
    @State private var showNeedSpacePlanner: Bool = false
    /// Cached rebuildable projection computed outside SwiftUI `body` (`#40`).
    @State private var cachedRebuildableCount: Int = 0
    @State private var cachedRebuildableBytes: Int64 = 0

    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    private func refreshRebuildableProjection() {
        let items = CleanupPlanner.buildPlan(
            targetBytes: Int64.max / 2,
            apps: store.apps,
            clutter: store.clutter,
            audits: store.appInternalAudits,
            localGames: store.localGames,
            unusedThresholdDays: store.settings.unusedAppDaysThreshold
        ).candidates.filter { $0.tier != .manualPersonalData }
        cachedRebuildableCount = items.count
        cachedRebuildableBytes = items.reduce(0) { $0 + $1.sizeBytes }
    }

    var body: some View {
        let palette = AppPalette.resolve(scheme: scheme, contrast: contrast)

        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if !store.hasFullDiskAccess {
                    fdaBanner(palette: palette)
                }

                heroVolumeSection(palette: palette)

                if store.isScanning {
                    ScanProgressCard(store: store)
                }

                if store.hasCompletedScan {
                    HStack(alignment: .top, spacing: 22) {
                        growthSection(palette: palette)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        rebuildableCard(palette: palette)
                            .frame(width: 310)
                    }
                } else if !store.isScanning && !store.isLoadingSavedScan {
                    emptyScanCallout(palette: palette)
                }

                footerRow(palette: palette)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
            .frame(maxWidth: 1200, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .onAppear { refreshRebuildableProjection() }
        .onChange(of: store.diskMutationVersion) { _, _ in refreshRebuildableProjection() }
        .onChange(of: store.lastScanDate) { _, _ in refreshRebuildableProjection() }
        .onChange(of: store.settings.unusedAppDaysThreshold) { _, _ in refreshRebuildableProjection() }
        .sheet(isPresented: $store.showSafeCleanupConfirm) {
            SafeCleanupConfirmSheet(store: store)
        }
        .sheet(isPresented: $showTrashInspector) {
            TrashInspectorSheet(store: store)
        }
        .sheet(isPresented: $showNeedSpacePlanner) {
            NeedSpacePlannerSheet(store: store)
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

    // MARK: - Hero Volume Section

    private func heroVolumeSection(palette: AppPalette) -> some View {
        let ov = store.diskOverview
        let total = max(1.0, Double(ov.totalBytes))
        let usedFraction = min(1.0, max(0.0, Double(ov.usedBytes) / total))

        return VStack(alignment: .leading, spacing: 16) {
            Text("\(ov.volumeName)  /  APFS")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(palette.muted)

            HStack(alignment: .firstTextBaseline, spacing: 12) {
                if ov.totalBytes > 0 && ov.isFreeSpaceKnown {
                    Text(RUFormat.bytes(ov.freeBytes))
                        .font(DesignMetrics.heroNumberFont)
                        .foregroundStyle(palette.ink)
                    Text("свободно")
                        .font(.system(size: 20, weight: .regular))
                        .foregroundStyle(palette.muted)
                } else {
                    Text("Не удалось измерить свободное место")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(palette.muted)
                }

                Spacer()

                Button {
                    showNeedSpacePlanner = true
                } label: {
                    Text("Мне нужно место…")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.actionFill)
                .controlSize(.large)
                .disabled(!store.hasCompletedScan && store.apps.isEmpty)
            }

            if let important = ov.importantAvailableBytes, important > ov.freeBytes + 500_000_000 {
                Text("Доступно macOS для важных операций (с очищаемым кэшем): \(RUFormat.bytes(important))")
                    .font(DesignMetrics.metaFont.monospacedDigit())
                    .foregroundStyle(palette.muted)
            }

            // Honest strictly-proportional volume bar: Occupied (cobalt) + Safe-reclaimable Slice (mint) vs Free (`#18`).
            // Never caps the reclaimable slice at 35% and never inflates tiny slices inside the scale.
            GeometryReader { geo in
                let w = geo.size.width
                let usedW = ov.isFreeSpaceKnown ? max(0, min(w, w * usedFraction)) : 0
                let reclaimFrac = ov.totalBytes > 0 ? min(usedFraction, max(0.0, Double(ov.totalReclaimableBytes) / Double(ov.totalBytes))) : 0
                let showSlice = store.hasCompletedScan && ov.isFreeSpaceKnown && ov.totalReclaimableBytes > 0
                let rawSliceW: CGFloat = showSlice ? CGFloat(w * reclaimFrac) : 0
                let renderInBarSlice = rawSliceW >= 3
                let sliceW: CGFloat = renderInBarSlice ? min(usedW, rawSliceW) : 0
                let gap: CGFloat = (sliceW > 0 && usedW > sliceW + 3) ? 2 : 0
                let coreUsedW = max(0, usedW - sliceW - gap)
                let freeW = max(0, w - usedW - (usedW > 0 ? 4 : 0))

                ZStack(alignment: .topLeading) {
                    HStack(spacing: 4) {
                        if usedW > 0 {
                            HStack(spacing: gap) {
                                if coreUsedW > 0 {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(palette.actionFill)
                                        .frame(width: coreUsedW)
                                }

                                if sliceW > 0 {
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(palette.evidence)
                                        .frame(width: sliceW)
                                        .help("Безопасно к очистке: \(RUFormat.bytes(ov.totalReclaimableBytes))")
                                }
                            }
                            .frame(width: usedW)
                        }

                        if freeW > 4 {
                            ZStack {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(palette.panel)
                                Canvas { ctx, size in
                                    var lines = Path()
                                    var x: CGFloat = 10
                                    while x < size.width - 8 {
                                        lines.move(to: CGPoint(x: x, y: 12))
                                        lines.addLine(to: CGPoint(x: x, y: size.height - 12))
                                        x += 10
                                    }
                                    ctx.stroke(lines, with: .color(palette.hairline), lineWidth: 1.5)
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(palette.hairline, lineWidth: 0.8)
                            )
                            .frame(width: freeW)
                        }
                    }

                    // Outside-scale precision marker when safe-reclaimable > 0 but proportionally narrower than 3 pt.
                    if showSlice && !renderInBarSlice && usedW > 2 {
                        Rectangle()
                            .fill(palette.evidence)
                            .frame(width: 2, height: 8)
                            .offset(x: max(0, usedW - 2), y: -6)
                            .help("Безопасно к очистке: \(RUFormat.bytes(ov.totalReclaimableBytes))")
                    }
                }
            }
            .frame(height: 52)

            // Honest legend + Trash quick indicator
            HStack(spacing: 28) {
                legendItem("Занято на томе", value: ov.isFreeSpaceKnown ? RUFormat.bytes(ov.usedBytes) : "—", color: palette.actionFill, palette: palette)
                legendItem("Свободно", value: ov.isFreeSpaceKnown ? RUFormat.bytes(ov.freeBytes) : "—", color: palette.hairline, palette: palette)
                if store.hasCompletedScan {
                    legendItem("Безопасно к очистке", value: RUFormat.bytes(ov.totalReclaimableBytes), color: palette.evidence, palette: palette)
                }
                if store.trashBytes > 0 {
                    Button {
                        showTrashInspector = true
                    } label: {
                        legendItem("В Корзине", value: RUFormat.bytes(store.trashBytes), color: palette.review, palette: palette)
                    }
                    .buttonStyle(.plain)
                    .help("Открыть состав Корзины macOS")
                }
                Spacer()
            }
        }
    }

    private func legendItem(_ title: String, value: String, color: Color, palette: AppPalette) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(title).font(DesignMetrics.metaFont).foregroundStyle(palette.muted)
            }
            Text(value)
                .font(.system(size: 14, weight: .semibold).monospacedDigit())
                .foregroundStyle(palette.ink)
        }
    }

    // MARK: - Growth Section ("Что выросло")

    private func growthSection(palette: AppPalette) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Что выросло")
                    .font(DesignMetrics.sectionTitleFont)
                    .foregroundStyle(palette.ink)
                Spacer()
                Text(store.scanHistory.count >= 2 ? "С прошлого скана" : "После 2-го скана")
                    .font(DesignMetrics.metaFont)
                    .foregroundStyle(palette.muted)
            }

            if store.growth.isEmpty {
                CardSurface(padding: 18) {
                    HStack(spacing: 14) {
                        AppArtworkView(id: "12-StorageReplay", fallbackSymbol: "clock.arrow.trianglehead.counterclockwise.rotate.90", size: 48)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(store.scanHistory.count < 2
                                 ? "Сравнение появится после следующей проверки"
                                 : "Заметного роста папок с прошлого скана не найдено")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(palette.ink)
                            Text("Мы сравниваем реальный размер папок между сканированиями и отмечаем рост от 100 МБ.")
                                .font(DesignMetrics.metaFont)
                                .foregroundStyle(palette.muted)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                let maxDelta = max(Int64(1), store.growth.map(\.deltaBytes).max() ?? 1)
                VStack(spacing: 0) {
                    ForEach(Array(store.growth.prefix(5).enumerated()), id: \.element.id) { idx, item in
                        Button {
                            let target = URL(fileURLWithPath: item.path)
                            let dir = isDirectoryAtPath(target) ? target.deletingLastPathComponent() : target.deletingLastPathComponent()
                            store.diskExplorerTargetURL = dir
                            store.selectedDestination = .diskExplorer
                        } label: {
                            HStack(spacing: 12) {
                                FileIconView(path: item.path, size: 22)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title)
                                        .font(DesignMetrics.rowTitleFont)
                                        .foregroundStyle(palette.ink)
                                        .lineLimit(1)
                                    Text(item.path.replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~"))
                                        .font(DesignMetrics.metaFont)
                                        .foregroundStyle(palette.muted)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                .frame(minWidth: 120, maxWidth: .infinity, alignment: .leading)

                                // Proportional cobalt mini-bar
                                GeometryReader { barGeo in
                                    let ratio = min(1.0, max(0.08, Double(item.deltaBytes) / Double(maxDelta)))
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(palette.hairline.opacity(0.65))
                                        Capsule().fill(palette.actionFill).frame(width: barGeo.size.width * ratio)
                                    }
                                }
                                .frame(width: 96, height: 5)

                                Text("+\(RUFormat.bytes(item.deltaBytes))")
                                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(palette.ink)
                                    .frame(width: 82, alignment: .trailing)
                            }
                            .padding(.vertical, 11)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Открыть участок роста на Карте диска со Срезом")

                        if idx < min(5, store.growth.count) - 1 {
                            Divider().opacity(0.6)
                        }
                    }
                }

                Button {
                    store.selectedDestination = .diskExplorer
                } label: {
                    HStack(spacing: 5) {
                        Text("Открыть историю на карте")
                        Image(systemName: "arrow.right")
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(palette.actionInk)
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            }
        }
    }

    // MARK: - Single Recovery-Cost Proposal Card ("Можно пересобрать")

    private func rebuildableCard(palette: AppPalette) -> some View {
        let count = cachedRebuildableCount
        let bytes = cachedRebuildableBytes

        return CardSurface(padding: 20) {
            VStack(alignment: .leading, spacing: 14) {
                if count == 0 {
                    HStack {
                        Spacer()
                        AppArtworkView(id: "16-ZeroClutter", fallbackSymbol: "checkmark.circle", size: 84)
                        Spacer()
                    }
                    Text("Всё чисто")
                        .font(.headline)
                        .foregroundStyle(palette.ink)
                    Text("Автоматически пересобираемых кэшей и установочных хвостов не найдено.")
                        .font(DesignMetrics.metaFont)
                        .foregroundStyle(palette.muted)
                } else {
                    Image(systemName: "arrow.counterclockwise.circle")
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(palette.evidence)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Можно пересобрать")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.ink)
                        Text(RUFormat.bytes(bytes))
                            .font(.system(size: 32, weight: .bold).monospacedDigit())
                            .foregroundStyle(palette.ink)
                    }

                    Text("Кэши и продукты сборки. Следующая сборка или запуск займёт чуть дольше, личные файлы не затрагиваются.")
                        .font(DesignMetrics.metaFont)
                        .foregroundStyle(palette.muted)
                        .fixedSize(horizontal: false, vertical: true)

                    Button {
                        showNeedSpacePlanner = true
                    } label: {
                        Text("Проверить \(RUFormat.items(count))")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
            }
        }
    }

    // MARK: - Empty First-Run Callout (02-FirstSlice 3D ceramic artwork)

    private func emptyScanCallout(palette: AppPalette) -> some View {
        CardSurface(padding: 24) {
            HStack(spacing: 24) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Куда ушло место на этом Mac?")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(palette.ink)
                    Text("Проверим приложения, системные кэши, скрытые папки, Steam и остатки — полностью локально, без отправки данных в сеть.")
                        .font(.subheadline)
                        .foregroundStyle(palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    Button {
                        store.startFullScan()
                    } label: {
                        Label("Проверить Mac", systemImage: "magnifyingglass")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.actionFill)
                    .controlSize(.large)
                    .padding(.top, 4)
                }
                Spacer()
                AppArtworkView(id: "02-FirstSlice", fallbackSymbol: "internaldrive", size: 128)
            }
        }
    }

    // MARK: - FDA Banner & Quiet Footer

    private func fdaBanner(palette: AppPalette) -> some View {
        CardSurface(padding: 12, highlightColor: palette.review) {
            HStack(spacing: 12) {
                Image(systemName: "lock.shield")
                    .font(.title3)
                    .foregroundStyle(palette.review)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Для полной картины нужен «Доступ к диску» (Full Disk Access)")
                        .font(.subheadline.weight(.semibold))
                    Text("Без него часть контейнеров в ~/Library недоступна для чтения.")
                        .font(DesignMetrics.metaFont)
                        .foregroundStyle(palette.muted)
                }
                Spacer()
                Button("Открыть настройки") { SystemSettings.openFullDiskAccess() }
                    .controlSize(.small)
            }
        }
    }

    private func footerRow(palette: AppPalette) -> some View {
        HStack {
            if store.trashBytes > 0 {
                Button("Очистить Корзину (\(RUFormat.bytes(store.trashBytes)))…") {
                    showEmptyTrashConfirm = true
                }
                .buttonStyle(.plain)
                .font(DesignMetrics.metaFont)
                .foregroundStyle(palette.muted)
            }
            Spacer()
            if let last = store.lastScanDate {
                let dur = store.lastScanDuration.map { String(format: " · %.1f с", $0) } ?? ""
                Text("Последний скан: \(RUFormat.relativeTimestamp(last))\(dur)")
                    .font(DesignMetrics.metaFont)
                    .foregroundStyle(palette.muted)
            }
        }
        .padding(.top, 6)
    }
}
