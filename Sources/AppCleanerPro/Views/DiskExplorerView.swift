import SwiftUI
import AppKit
import SharedCore

enum DiskMapMode: String, CaseIterable, Identifiable {
    case treemap = "Плитки"
    case sunburst = "Кольца"
    var id: String { rawValue }
}

struct DiskExplorerView: View {
    @Bindable var store: ScannerStore

    @State private var currentURL: URL = FileManager.default.homeDirectoryForCurrentUser
    @State private var nodes: [DiskTreeNode] = []
    @State private var fullFolderBytes: Int64 = 0
    @State private var overflowTailCount: Int = 0
    @State private var overflowTailBytes: Int64 = 0
    @State private var unreadableCount: Int = 0
    @State private var showAllOverflow: Bool = false
    @State private var showSliceComparison: Bool = true
    @State private var selectedBaselineDayKey: String? = nil
    @State private var treeVersion: Int = 0
    @State private var isRootUnreadable: Bool = false
    @State private var isLoading: Bool = false
    @State private var includeHidden: Bool = true
    @State private var searchText: String = ""
    @State private var mode: DiskMapMode = .treemap
    @State private var hoveredID: String?
    @State private var showOtherExpanded: Bool = false
    @State private var hasGamesFolder: Bool = false
    @State private var backStack: [URL] = []
    @State private var folderCache: [String: DiskTreeScanResult] = [:]
    @State private var folderCacheOrder: [String] = []
    @State private var activeLoad: CancelFlag?
    @State private var lastLoadedURL: URL?
    @State private var pendingBasketSnapshot: BasketSnapshot?

    private struct BasketSnapshot: Identifiable {
        let id = UUID()
        let trashPlan: DeletionPlan?
        let permanentTrashItemsPlan: DeletionPlan?

        var allPlans: [DeletionPlan] { [trashPlan, permanentTrashItemsPlan].compactMap { $0 } }
    }

    private let home = FileManager.default.homeDirectoryForCurrentUser
    private var trashPrefix: String {
        home.appendingPathComponent(".Trash").standardizedFileURL.path + "/"
    }

    private func isInsideTrash(_ url: URL) -> Bool {
        url.standardizedFileURL.path.hasPrefix(trashPrefix)
    }

    private var basketContainsTrashItems: Bool {
        store.basket.contains { isInsideTrash($0.url) }
    }

    private var basketContainsNormalItems: Bool {
        store.basket.contains { !isInsideTrash($0.url) }
    }

    private var trimmedSearch: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var displayedNodes: [DiskTreeNode] {
        let q = trimmedSearch
        guard !q.isEmpty else { return nodes }
        return nodes.filter { $0.name.localizedCaseInsensitiveContains(q) }
    }

    private var aggregatedPreview: (primary: [DiskTreeNode], other: [DiskTreeNode]) {
        let visible = displayedNodes
        guard trimmedSearch.isEmpty else { return (visible, []) }
        let tiles = TreemapAggregator.aggregate(visible)
        var primary: [DiskTreeNode] = []
        var other: [DiskTreeNode] = []
        for t in tiles {
            switch t {
            case .node(let n): primary.append(n)
            case .other(let tail, _): other.append(contentsOf: tail)
            }
        }
        // Include unreadable/zero-byte entries at the bottom so they remain inspectable.
        let zeroOrUnreadable = visible.filter { $0.allocatedBytes == 0 }
        primary.append(contentsOf: zeroOrUnreadable)
        return (primary, other)
    }

    private var activeSliceResult: (comparisons: [String: DiskSliceComparison], scopeMismatchNote: String?) {
        if let dayKey = selectedBaselineDayKey {
            return store.timelineComparisons(baselineDayKey: dayKey, forNodes: nodes)
        }
        if let mismatch = store.growthScopeMismatchNote {
            return ([:], mismatch)
        }
        var map: [String: DiskSliceComparison] = [:]
        for g in store.growth {
            let std = URL(fileURLWithPath: g.path).standardizedFileURL.path
            let before = max(0, g.currentBytes - g.deltaBytes)
            if before > 0 && g.currentBytes > before {
                map[std] = DiskSliceComparison(
                    path: std,
                    beforeBytes: before,
                    afterBytes: g.currentBytes,
                    baselineLabel: "прошлый скан"
                )
            }
        }
        return (map, nil)
    }

    private var activeSliceComparisons: [String: DiskSliceComparison] {
        activeSliceResult.comparisons
    }

    var body: some View {
        let visible = displayedNodes
        let visibleTotalBytes = visible.reduce(Int64(0)) { $0 + $1.allocatedBytes }
        let folderTotalBytes = max(fullFolderBytes, nodes.reduce(Int64(0)) { $0 + $1.allocatedBytes })
        let isSearching = !trimmedSearch.isEmpty

        VStack(spacing: 0) {
            header(
                visibleCount: visible.count,
                folderTotalBytes: folderTotalBytes,
                visibleTotalBytes: visibleTotalBytes,
                isSearching: isSearching
            )
            Divider()
            if isLoading {
                loadingState
            } else if nodes.isEmpty {
                emptyState
            } else {
                splitContent(visible: visible, visibleTotalBytes: visibleTotalBytes, isSearching: isSearching)
                if store.timelineSnapshots.count >= 2 || !store.growth.isEmpty {
                    storageReplayStrip
                }
            }
            if !store.basket.isEmpty { basketBar }
        }
        .onAppear {
            hasGamesFolder = FileManager.default.fileExists(atPath: home.appendingPathComponent("Games").path)
            if let target = store.diskExplorerTargetURL {
                store.diskExplorerTargetURL = nil
                load(target, pushHistory: false)
            } else if nodes.isEmpty && !isLoading {
                load(currentURL, pushHistory: false)
            }
        }
        .onChange(of: store.diskExplorerTargetURL) { _, target in
            guard let target else { return }
            store.diskExplorerTargetURL = nil
            load(target, pushHistory: true)
        }
        .onDisappear {
            activeLoad?.cancel()
            isLoading = false
        }
        .onChange(of: store.diskMutationVersion) { _, _ in
            folderCache.removeAll()
            folderCacheOrder.removeAll()
            load(currentURL, pushHistory: false, forceRefresh: true, quietly: true)
        }
        .sheet(item: $pendingBasketSnapshot) { snapshot in
            BasketConfirmSheet(
                trashPlan: snapshot.trashPlan,
                permanentPlan: snapshot.permanentTrashItemsPlan,
                onConfirmPlans: { plans in
                    pendingBasketSnapshot = nil
                    store.executePlans(plans)
                }
            )
        }
    }

    // MARK: - Split Map + Inspector

    private func splitContent(visible: [DiskTreeNode], visibleTotalBytes: Int64, isSearching: Bool) -> some View {
        let split = aggregatedPreview
        let presentKinds: [DiskItemKind] = {
            let present = Set(visible.map { DiskItemKind($0) })
            return DiskItemKind.allCases.filter { present.contains($0) }
        }()
        let hoveredNode = visible.first { $0.id == hoveredID }
        let isAtRoot = currentURL.standardizedFileURL.path == "/"

        return HStack(spacing: 0) {
            // Left: interactive visualization (Treemap or Sunburst)
            VStack(alignment: .leading, spacing: 10) {
                if visible.contains(where: { $0.allocatedBytes > 0 }) {
                    Group {
                        switch mode {
                        case .treemap:
                            TreemapView(
                                nodes: visible,
                                treeVersion: treeVersion,
                                filterKey: trimmedSearch,
                                comparisons: activeSliceComparisons,
                                showSliceOverlay: showSliceComparison,
                                isInBasket: { store.isInBasket($0.url) },
                                onOpen: { openNode($0) },
                                onToggleBasket: { handleToggleBasket($0) },
                                onExpandOther: { showOtherExpanded.toggle() },
                                hoveredID: $hoveredID
                            )
                        case .sunburst:
                            SunburstView(
                                rootTitle: currentURL.path == "/" ? "Mac" : currentURL.lastPathComponent,
                                totalBytes: isSearching ? visibleTotalBytes : max(fullFolderBytes, visibleTotalBytes),
                                canGoUp: !isAtRoot,
                                nodes: visible,
                                treeVersion: treeVersion,
                                filterKey: trimmedSearch,
                                comparisons: activeSliceComparisons,
                                showSliceOverlay: showSliceComparison,
                                isInBasket: { store.isInBasket($0.url) },
                                onGoUp: { goUp() },
                                onOpen: { openNode($0) },
                                onToggleBasket: { handleToggleBasket($0) },
                                onExpandOther: { showOtherExpanded.toggle() },
                                hoveredID: $hoveredID
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    EmptyNote(icon: "magnifyingglass", text: "По фильтру «\(searchText)» нет непустых объектов для отображения на карте.")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                // Bottom info / legend bar
                Group {
                    if let hoveredNode {
                        HStack(spacing: 10) {
                            Text(hoveredNode.url.path)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 6)
                            Text(hoveredHint(hoveredNode))
                                .foregroundStyle(.tertiary)
                            Text("\(RUFormat.bytes(hoveredNode.allocatedBytes)) · \(String(format: "%.1f%%", displayPercent(for: hoveredNode, visibleTotal: visibleTotalBytes, isSearching: isSearching)))")
                                .fontWeight(.semibold)
                                .monospacedDigit()
                        }
                    } else if hoveredID == "__other_bucket__" {
                        HStack(spacing: 10) {
                            Text("Прочее (\(split.other.count) мелких объектов)")
                                .fontWeight(.semibold)
                            Spacer()
                            Text("Клик — раскрыть в инспекторе справа")
                                .foregroundStyle(.tertiary)
                        }
                    } else {
                        FlowLayout(spacing: 10) {
                            ForEach(presentKinds, id: \.self) { kind in
                                HStack(spacing: 4) {
                                    Circle().fill(kind.color).frame(width: 8, height: 8)
                                    Text(kind.title)
                                }
                            }
                        }
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(16)
            .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            // Right: Inspector list with bidirectional hover & expandable "Прочее"
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Text(isSearching ? "Найдено: \(visible.count)" : "Содержимое (\(nodes.count))")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    if unreadableCount > 0 {
                        Text("Недоступно: \(unreadableCount)")
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .foregroundStyle(.orange)
                            .background(Color.orange.opacity(0.14), in: Capsule())
                            .help("Часть папок не удалось прочитать из-за прав macOS (не равны 0 Б)")
                    }
                    Spacer()
                    Text(RUFormat.bytes(visibleTotalBytes))
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                Divider()

                if visible.isEmpty {
                    EmptyNote(icon: "magnifyingglass", text: "По фильтру «\(searchText)» ничего не найдено.")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 6) {
                            ForEach(split.primary) { node in
                                inspectorRow(node, visibleTotalBytes: visibleTotalBytes, isSearching: isSearching)
                            }
                            if !split.other.isEmpty {
                                otherGroupRow(otherNodes: split.other, visibleTotalBytes: visibleTotalBytes, isSearching: isSearching)
                            }
                            if !isSearching && overflowTailCount > 0 {
                                Button {
                                    showAllOverflow = true
                                    load(currentURL, pushHistory: false, forceRefresh: true)
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: "ellipsis.circle")
                                            .foregroundStyle(.blue)
                                        Text("Показать ещё \(RUFormat.items(overflowTailCount)) за пределами топ-120")
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(.primary)
                                        Spacer()
                                        Text(RUFormat.bytes(overflowTailBytes))
                                            .font(.caption.weight(.semibold).monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(10)
                                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                                }
                                .buttonStyle(.plain)
                                .help("Загрузить весь список папки для просмотра и поиска")
                            }
                        }
                        .padding(12)
                    }
                }
            }
            .frame(minWidth: 300, idealWidth: 340, maxWidth: 440, maxHeight: .infinity)
        }
    }

    private func otherGroupRow(otherNodes: [DiskTreeNode], visibleTotalBytes: Int64, isSearching: Bool) -> some View {
        let otherBytes = otherNodes.reduce(Int64(0)) { $0 + $1.allocatedBytes }
        let isHovered = (hoveredID == "__other_bucket__")
        return VStack(spacing: 6) {
            Button {
                showOtherExpanded.toggle()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: showOtherExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption2.weight(.bold))
                        .frame(width: 14)
                    Image(systemName: "square.stack.3d.down.right")
                        .foregroundStyle(.secondary)
                    Text("Прочее (\(otherNodes.count) объектов)")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text(RUFormat.bytes(otherBytes))
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 9)
                        .fill(isHovered ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.04))
                )
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                hoveredID = hovering ? "__other_bucket__" : (hoveredID == "__other_bucket__" ? nil : hoveredID)
            }

            if showOtherExpanded {
                ForEach(otherNodes) { node in
                    inspectorRow(node, visibleTotalBytes: visibleTotalBytes, isSearching: isSearching)
                        .padding(.leading, 10)
                }
            }
        }
    }

    private func inspectorRow(_ node: DiskTreeNode, visibleTotalBytes: Int64, isSearching: Bool) -> some View {
        let pct = displayPercent(for: node, visibleTotal: visibleTotalBytes, isSearching: isSearching)
        return DiskInspectorRow(
            node: node,
            displayPercent: pct,
            isPicked: store.isInBasket(node.url),
            isHovered: hoveredID == node.id,
            inTrash: isInsideTrash(node.url),
            store: store,
            onOpen: { openNode(node) },
            onToggleBasket: { handleToggleBasket(node) },
            onRequestPermanentTrashDelete: { targetNode in
                let planItem = DeletionPlanItem(
                    url: targetNode.url,
                    title: targetNode.name,
                    kindLabel: targetNode.isDirectory ? "Папка в Корзине" : "Файл в Корзине",
                    provenance: .proven("Объект находится в ~/.Trash"),
                    riskCategory: .userFile,
                    mode: .permanentDelete,
                    sizeBytes: targetNode.allocatedBytes,
                    reason: "Необратимое удаление из ~/.Trash (отменить через ⌘Z нельзя)"
                )
                let plan = DeletionPlan(
                    summary: "Удаление из ~/.Trash: \(targetNode.name)",
                    mode: .permanentDelete,
                    quitRunning: false,
                    items: [planItem]
                )
                guard !plan.isEmpty else {
                    if let reason = plan.blockedConflicts.first?.reason { store.showToast(reason) }
                    return
                }
                pendingBasketSnapshot = BasketSnapshot(trashPlan: nil, permanentTrashItemsPlan: plan)
            }
        )
        .onHover { hovering in
            if hovering {
                hoveredID = node.id
            } else if hoveredID == node.id {
                hoveredID = nil
            }
        }
    }

    private func displayPercent(for node: DiskTreeNode, visibleTotal: Int64, isSearching: Bool) -> Double {
        if isSearching {
            return (Double(node.allocatedBytes) / max(1.0, Double(visibleTotal))) * 100.0
        }
        return node.percentOfParent
    }

    // MARK: - Header

    private func header(visibleCount: Int, folderTotalBytes: Int64, visibleTotalBytes: Int64, isSearching: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Карта диска")
                        .font(.system(size: 24, weight: .bold))
                    let sizeLabel = isSearching
                        ? "Фильтр: \(RUFormat.bytes(visibleTotalBytes)) из \(RUFormat.bytes(folderTotalBytes)) · \(RUFormat.items(visibleCount))"
                        : "Папка: \(RUFormat.bytes(folderTotalBytes)) · \(RUFormat.items(visibleCount)) · Клик открывает папку, ⌘-клик — в корзину сбора"
                    Text(sizeLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                HStack(spacing: 10) {
                    Picker("", selection: $mode) {
                        ForEach(DiskMapMode.allCases) { m in
                            Text(m.rawValue).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 146)

                    Toggle("Скрытые", isOn: $includeHidden)
                        .toggleStyle(.checkbox)
                        .controlSize(.small)
                        .onChange(of: includeHidden) { _, _ in load(currentURL, pushHistory: false) }

                    Button("Выбрать папку...") { pickFolder() }
                        .controlSize(.small)
                }
            }

            FlowLayout(spacing: 6) {
                quickChip("Дом (~)", home)
                if hasGamesFolder {
                    quickChip("Игры", home.appendingPathComponent("Games"))
                }
                quickChip("~/Library", home.appendingPathComponent("Library"))
                quickChip("Application Support", home.appendingPathComponent("Library/Application Support"))
                quickChip("Загрузки", home.appendingPathComponent("Downloads"))
                quickChip("Программы", URL(fileURLWithPath: "/Applications"))
                quickChip("Корзина", home.appendingPathComponent(".Trash"))
                quickChip("Весь диск", URL(fileURLWithPath: "/"))
            }

            HStack(spacing: 10) {
                breadcrumbBar
                Spacer(minLength: 8)
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass").font(.caption2).foregroundStyle(.secondary)
                    TextField("Фильтр в папке...", text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.caption)
                    if !searchText.isEmpty {
                        Button { searchText = "" } label: {
                            Image(systemName: "xmark.circle.fill").font(.caption2).foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .frame(width: 190)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private var breadcrumbs: [URL] { DiskPathBreadcrumbs.urls(for: currentURL) }

    private enum CrumbToken: Identifiable {
        case url(URL, isLast: Bool)
        case ellipsis

        var id: String {
            switch self {
            case .url(let u, _): return u.path
            case .ellipsis: return "ellipsis"
            }
        }
    }

    private var crumbTokens: [CrumbToken] {
        let parts = breadcrumbs
        guard parts.count > 5 else {
            return parts.enumerated().map { .url($0.element, isLast: $0.offset == parts.count - 1) }
        }
        var tokens: [CrumbToken] = [.url(parts[0], isLast: false), .url(parts[1], isLast: false), .ellipsis]
        for (idx, u) in parts.suffix(3).enumerated() {
            tokens.append(.url(u, isLast: idx == 2))
        }
        return tokens
    }

    private var breadcrumbBar: some View {
        let isAtRoot = currentURL.standardizedFileURL.path == "/"
        return HStack(spacing: 8) {
            HStack(spacing: 4) {
                Button {
                    guard let prev = backStack.popLast() else { return }
                    load(prev, pushHistory: false)
                } label: { Image(systemName: "chevron.left") }
                .controlSize(.small)
                .disabled(backStack.isEmpty)
                .help("Назад")

                Button { goUp() } label: { Image(systemName: "arrow.up") }
                .controlSize(.small)
                .disabled(isAtRoot)
                .help("На уровень выше")

                Button {
                    let key = cacheKey(for: currentURL, includeHidden: includeHidden)
                    folderCache.removeValue(forKey: key)
                    folderCacheOrder.removeAll { $0 == key }
                    store.diskExplorerCache.invalidate(path: currentURL.standardizedFileURL.path)
                    load(currentURL, pushHistory: false, forceRefresh: true)
                } label: { Image(systemName: "arrow.clockwise") }
                .controlSize(.small)
                .disabled(isLoading)
                .help("Пересчитать размеры в текущей папке")
            }

            HStack(spacing: 4) {
                ForEach(Array(crumbTokens.enumerated()), id: \.element.id) { index, token in
                    if index > 0 {
                        Image(systemName: "chevron.right").font(.system(size: 9)).foregroundStyle(.tertiary)
                    }
                    switch token {
                    case .ellipsis:
                        Text("…").font(.caption).foregroundStyle(.secondary)
                    case .url(let url, let isLast):
                        Button(url.path == "/" ? "Mac" : url.lastPathComponent) { load(url) }
                            .buttonStyle(.plain)
                            .font(.caption.weight(isLast ? .bold : .regular))
                            .foregroundStyle(isLast ? .primary : .secondary)
                            .lineLimit(1)
                    }
                }
            }
        }
    }

    private func quickChip(_ title: String, _ url: URL) -> some View {
        let isActive = currentURL.standardizedFileURL.path == url.standardizedFileURL.path
        return Button(title) { load(url) }
            .font(.caption.weight(.medium))
            .controlSize(.small)
            .buttonStyle(.bordered)
            .tint(isActive ? .blue : .secondary)
    }

    // MARK: - States

    private var loadingState: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text(currentURL.standardizedFileURL.path == "/"
                 ? "Подсчёт размеров на диске Mac..."
                 : "Подсчёт размеров в «\(currentURL.lastPathComponent)»...")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button("Отмена") {
                activeLoad?.cancel()
                activeLoad = nil
                isLoading = false
                if let prev = backStack.popLast() {
                    currentURL = prev
                    let key = cacheKey(for: prev, includeHidden: includeHidden)
                    if let cached = folderCache[key] {
                        nodes = cached.nodes
                        fullFolderBytes = cached.totalFolderBytes
                        overflowTailCount = cached.tailCount
                        overflowTailBytes = cached.tailBytes
                        isRootUnreadable = cached.isRootUnreadable
                        treeVersion += 1
                    }
                } else if let last = lastLoadedURL, last.path != currentURL.path {
                    currentURL = last
                }
            }
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            if isRootUnreadable {
                Image(systemName: "lock.slash")
                    .font(.system(size: 38))
                    .foregroundStyle(.orange)
            } else {
                AppArtworkView(id: "03-MapBlank", fallbackSymbol: "folder", size: 96)
            }
            Text(isRootUnreadable
                 ? "Нет прав доступа к этой папке (не равно 0 Б)"
                 : "Папка пуста")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
            if isRootUnreadable && !store.hasFullDiskAccess {
                Button("Открыть «Доступ к диску»") { SystemSettings.openFullDiskAccess() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Basket

    private var basketBar: some View {
        let onlyTrash = basketContainsTrashItems && !basketContainsNormalItems
        let isMixed = basketContainsTrashItems && basketContainsNormalItems
        let actionLabel = onlyTrash
            ? "Удалить навсегда…"
            : (isMixed ? "Проверить раздельно…" : "Проверить…")
        return FloatingGlassSurface(cornerRadius: 18, paddingHorizontal: 18, paddingVertical: 11) {
            HStack(spacing: 12) {
                Image(systemName: "tray.full")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("В подборке \(RUFormat.items(store.basket.count))")
                        .font(.subheadline.weight(.semibold))
                    Text("\(RUFormat.bytes(store.basketBytes)) · Файлы остаются на месте")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Menu("Состав") {
                    ForEach(store.basket) { item in
                        Button("Убрать «\(item.title)» (\(RUFormat.bytes(item.sizeBytes)))") {
                            store.basket.removeAll { $0.id == item.id }
                        }
                    }
                }
                .frame(width: 96)
                Button("Очистить") { store.basket.removeAll() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Button {
                    let split = DeletionPlan.splitBasketByTrash(
                        store.basket.map { (url: $0.url, title: $0.title, kindLabel: $0.kindLabel, sizeBytes: $0.sizeBytes) },
                        trashDirectory: home.appendingPathComponent(".Trash")
                    )
                    if split.trashPlan != nil || split.permanentTrashItemsPlan != nil {
                        pendingBasketSnapshot = BasketSnapshot(
                            trashPlan: split.trashPlan,
                            permanentTrashItemsPlan: split.permanentTrashItemsPlan
                        )
                    }
                } label: {
                    Text(actionLabel)
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(onlyTrash ? .red : .blue)
                .controlSize(.regular)
                .disabled(store.isDeleting)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: - Navigation & Loading

    private func goUp() {
        let parent = currentURL.standardizedFileURL.deletingLastPathComponent()
        load(parent.path.hasPrefix("/") && !parent.path.contains("..") ? parent : URL(fileURLWithPath: "/"))
    }

    private func openNode(_ node: DiskTreeNode) {
        if node.isUnreadable {
            store.showToast("Нет прав доступа к «\(node.name)». Включите «Доступ к диску».")
            return
        }
        guard node.isDirectory else {
            handleToggleBasket(node)
            return
        }
        load(node.url)
    }

    private func hoveredHint(_ node: DiskTreeNode) -> String {
        if node.isUnreadable { return "Нет доступа" }
        if node.isHardProtected { return "Защищено" }
        return node.isDirectory ? "Клик — открыть · ⌘-клик — в сбор" : "Клик — в сбор"
    }

    private func cacheKey(for url: URL, includeHidden: Bool) -> String {
        "\(url.standardizedFileURL.path)|\(includeHidden)"
    }

    private func handleToggleBasket(_ node: DiskTreeNode) {
        if node.isHardProtected {
            store.showToast("«\(node.name)» защищена — её нельзя добавить в корзину сбора")
            return
        }
        let wasInBasket = store.isInBasket(node.url)
        store.toggleBasket(node.toFolderChildItem())
        if !wasInBasket {
            SoundEngine.shared.trigger(.collect, operationID: "collect-\(UUID().uuidString)", settings: store.settings)
        }
    }

    private func load(_ url: URL, pushHistory: Bool = true, forceRefresh: Bool = false, quietly: Bool = false) {
        let stdTarget = url.standardizedFileURL
        let stdCurrent = currentURL.standardizedFileURL
        activeLoad?.cancel()

        if pushHistory && stdCurrent.path != stdTarget.path {
            backStack.append(stdCurrent)
            if backStack.count > 40 { backStack.removeFirst() }
        }
        if stdCurrent.path != stdTarget.path {
            searchText = ""
            showOtherExpanded = false
            showAllOverflow = false
            hoveredID = nil
        }

        currentURL = stdTarget
        let showHidden = includeHidden
        let maxItems = showAllOverflow ? 5000 : 120
        let key = cacheKey(for: stdTarget, includeHidden: showHidden) + "|\(maxItems)"

        if !forceRefresh, let cached = folderCache[key] {
            nodes = cached.nodes
            fullFolderBytes = cached.totalFolderBytes
            overflowTailCount = cached.tailCount
            overflowTailBytes = cached.tailBytes
            unreadableCount = cached.unreadableCount
            isRootUnreadable = cached.isRootUnreadable
            lastLoadedURL = stdTarget
            treeVersion += 1
            isLoading = false
            return
        }

        let flag = CancelFlag()
        let sizeCache = store.diskExplorerCache
        let populateSubs = !showAllOverflow
        activeLoad = flag
        if !quietly { isLoading = true }
        Task.detached(priority: .userInitiated) {
            let scanned = DiskTreeScanner.scanDetailed(
                at: stdTarget,
                includeHidden: showHidden,
                maxChildren: maxItems,
                populateSubchildren: populateSubs,
                cache: sizeCache,
                isCancelled: { flag.isCancelled }
            )
            await MainActor.run {
                guard !flag.isCancelled else { return }
                folderCache[key] = scanned
                folderCacheOrder.removeAll { $0 == key }
                folderCacheOrder.append(key)
                while folderCacheOrder.count > 40 {
                    let evicted = folderCacheOrder.removeFirst()
                    folderCache.removeValue(forKey: evicted)
                }
                nodes = scanned.nodes
                fullFolderBytes = scanned.totalFolderBytes
                overflowTailCount = scanned.tailCount
                overflowTailBytes = scanned.tailBytes
                unreadableCount = scanned.unreadableCount
                isRootUnreadable = scanned.isRootUnreadable
                lastLoadedURL = stdTarget
                treeVersion += 1
                isLoading = false
            }
        }
    }

    private var storageReplayStrip: some View {
        let note = activeSliceResult.scopeMismatchNote
        return HStack(spacing: 12) {
            Toggle(isOn: $showSliceComparison) {
                Label("Срез роста", systemImage: "line.diagonal")
                    .font(.caption.weight(.semibold))
            }
            .toggleStyle(.checkbox)

            if store.timelineSnapshots.count >= 2 {
                Divider().frame(height: 14)
                Text("Сравнить с:")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Button("Прошлый скан") { selectedBaselineDayKey = nil }
                            .buttonStyle(.bordered)
                            .tint(selectedBaselineDayKey == nil ? .blue : .secondary)
                            .controlSize(.mini)
                        ForEach(Array(store.timelineSnapshots.dropLast().reversed())) { snap in
                            Button(snap.dayKey) { selectedBaselineDayKey = snap.dayKey }
                                .buttonStyle(.bordered)
                                .tint(selectedBaselineDayKey == snap.dayKey ? .blue : .secondary)
                                .controlSize(.mini)
                        }
                    }
                }
            }

            Spacer()
            if let note {
                Text(note)
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .lineLimit(1)
            } else if !activeSliceComparisons.isEmpty && showSliceComparison {
                Text("Совпало папок со срезом: \(activeSliceComparisons.count)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.03))
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.showsHiddenFiles = true
        if panel.runModal() == .OK, let url = panel.url { load(url) }
    }
}

private struct DiskInspectorRow: View {
    let node: DiskTreeNode
    let displayPercent: Double
    let isPicked: Bool
    let isHovered: Bool
    let inTrash: Bool
    var store: ScannerStore
    let onOpen: () -> Void
    let onToggleBasket: () -> Void
    let onRequestPermanentTrashDelete: (DiskTreeNode) -> Void

    private var accessibilityValueText: String {
        var parts: [String] = []
        parts.append(node.isUnreadable ? "Нет доступа для чтения" : RUFormat.bytes(node.allocatedBytes))
        if node.isHardProtected { parts.append("Защищено системой") }
        if isPicked { parts.append("В корзине сбора") }
        return parts.joined(separator: ", ")
    }

    private var accessibilityHintText: String {
        if node.isHardProtected { return "Защищённый объект нельзя добавить в корзину" }
        return node.isDirectory
            ? "Enter — открыть папку, Пробел — добавить в корзину сбора"
            : "Пробел — добавить в корзину сбора"
    }

    private var rowContent: some View {
        HStack(spacing: 10) {
            FileIconView(path: node.url.path, size: 24)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(node.name)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    if node.isHardProtected {
                        Image(systemName: "lock.shield.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.blue)
                            .help("Защищено: компонент macOS или папка верхнего уровня")
                    } else if node.isUnreadable {
                        Text("Нет доступа")
                            .font(.system(size: 9, weight: .semibold))
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .foregroundStyle(.orange)
                            .background(Color.orange.opacity(0.14), in: Capsule())
                    } else if node.isDataless {
                        Text("iCloud")
                            .font(.system(size: 9, weight: .semibold))
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .foregroundStyle(.cyan)
                            .background(Color.cyan.opacity(0.14), in: Capsule())
                    }
                    Spacer(minLength: 4)
                    if !node.isUnreadable {
                        Text(String(format: "%.1f%%", displayPercent))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                ProgressView(value: min(100, displayPercent), total: 100)
                    .progressViewStyle(.linear)
                    .tint(DiskItemKind(node).color)
            }
            if node.isUnreadable {
                Text("—")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.orange)
                    .frame(width: 72, alignment: .trailing)
            } else {
                SizeText(bytes: node.allocatedBytes, logicalBytes: node.isNoticeablySparse ? node.logicalBytes : nil, size: 12)
                    .frame(width: 82, alignment: .trailing)
            }
            HStack(spacing: 4) {
                if node.isDirectory && !node.isUnreadable {
                    Button(action: onOpen) { Image(systemName: "arrow.right.circle") }
                        .help("Открыть папку")
                }
                Button(action: onToggleBasket) {
                    Image(systemName: isPicked ? "basket.fill" : "basket")
                        .foregroundStyle(isPicked ? .red : .primary)
                }
                .help(isPicked ? "Убрать из корзины сбора" : "Добавить в корзину сбора")
                .disabled(node.isHardProtected)
            }
            .controlSize(.mini)
        }
    }

    @ViewBuilder
    private var rowContextMenu: some View {
        Button("Показать в Finder") { revealInFinder(node.url) }
        Button("Скопировать путь") { copyPathToClipboard(node.url) }
        if !node.isHardProtected {
            Divider()
            if inTrash {
                Button("Удалить навсегда…", role: .destructive) {
                    onRequestPermanentTrashDelete(node)
                }
            } else {
                Button("Переместить в Корзину", role: .destructive) {
                    store.deleteSubpaths([(node.url, node.allocatedBytes)], summary: "Карта диска: \(node.name)")
                }
                Button("Открыть в Абсолютном удалильщике", role: .destructive) {
                    store.addAbsoluteURLs([node.url])
                    store.selectedDestination = .absoluteDeleter
                }
            }
        }
    }

    var body: some View {
        let fillColor: Color = isPicked
            ? Color.red.opacity(0.09)
            : (isHovered ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.03))
        let strokeColor: Color = isPicked
            ? Color.red.opacity(0.35)
            : (isHovered ? Color.accentColor.opacity(0.45) : Color.clear)

        rowContent
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 9).fill(fillColor))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(strokeColor, lineWidth: 1))
            .contentShape(Rectangle())
            .focusable()
            .onKeyPress(.return) {
                if node.isDirectory && !node.isUnreadable {
                    onOpen()
                    return .handled
                }
                return .ignored
            }
            .onKeyPress(.space) {
                if !node.isHardProtected {
                    onToggleBasket()
                    return .handled
                }
                return .ignored
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(node.name)
            .accessibilityValue(accessibilityValueText)
            .accessibilityHint(accessibilityHintText)
            .onTapGesture(count: 2) { if node.isDirectory { onOpen() } }
            .contextMenu { rowContextMenu }
    }
}

private struct BasketConfirmSheet: View {
    let trashPlan: DeletionPlan?
    let permanentPlan: DeletionPlan?
    let onConfirmPlans: ([DeletionPlan]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var confirmPermanentIrreversible: Bool = false

    private var hasBoth: Bool { trashPlan != nil && permanentPlan != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: permanentPlan != nil ? "exclamationmark.triangle.fill" : "trash.fill")
                    .font(.title2)
                    .foregroundStyle(permanentPlan != nil ? .orange : .red)
                VStack(alignment: .leading, spacing: 2) {
                    Text(hasBoth
                         ? "Раздельное удаление корзины сбора"
                         : (permanentPlan != nil ? "Удалить объекты из ~/.Trash навсегда?" : "Переместить собранное в Корзину?"))
                        .font(.title3.weight(.bold))
                    Text("Обычные файлы и объекты внутри ~/.Trash разделены на независимые планы. Если первый план завершится ошибкой, необратимая часть не запустится.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            List {
                if let trashPlan {
                    Section("В Корзину macOS — можно вернуть через ⌘Z (\(RUFormat.items(trashPlan.items.count)), \(RUFormat.bytes(trashPlan.totalBytes)))") {
                        ForEach(trashPlan.items) { item in
                            HStack(spacing: 10) {
                                FileIconView(path: item.url.path, size: 22)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.title).font(.subheadline.weight(.medium)).lineLimit(1)
                                    Text(item.url.path).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                }
                                Spacer()
                                Text(RUFormat.bytes(item.sizeBytes)).font(.caption.weight(.semibold).monospacedDigit())
                            }
                        }
                    }
                }
                if let permanentPlan {
                    Section("Удалить навсегда из ~/.Trash — необратимо (\(RUFormat.items(permanentPlan.items.count)), \(RUFormat.bytes(permanentPlan.totalBytes)))") {
                        ForEach(permanentPlan.items) { item in
                            HStack(spacing: 10) {
                                FileIconView(path: item.url.path, size: 22)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.title).font(.subheadline.weight(.medium)).lineLimit(1)
                                    Text(item.url.path).font(.caption2).foregroundStyle(.red.opacity(0.8)).lineLimit(1).truncationMode(.middle)
                                }
                                Spacer()
                                Text(RUFormat.bytes(item.sizeBytes)).font(.caption.weight(.semibold).monospacedDigit())
                            }
                        }
                    }
                }
            }
            .frame(minHeight: 200, maxHeight: 340)

            if let permanentPlan {
                Toggle(isOn: $confirmPermanentIrreversible) {
                    Text("Понимаю, что удаление \(RUFormat.items(permanentPlan.items.count)) (\(RUFormat.bytes(permanentPlan.totalBytes))) из ~/.Trash необратимо и не отменяется через ⌘Z.")
                        .font(.caption.weight(.medium))
                }
                .toggleStyle(.checkbox)
            }

            HStack {
                Button("Отмена") { dismiss() }
                Spacer()
                if hasBoth, let trashPlan {
                    Button {
                        onConfirmPlans([trashPlan])
                        dismiss()
                    } label: {
                        Label("Только в Корзину (\(RUFormat.bytes(trashPlan.totalBytes)))", systemImage: "trash")
                    }
                }
                Button(role: .destructive) {
                    var chosen: [DeletionPlan] = []
                    if let t = trashPlan { chosen.append(t) }
                    if let p = permanentPlan { chosen.append(p) }
                    onConfirmPlans(chosen)
                    dismiss()
                } label: {
                    let total = (trashPlan?.totalBytes ?? 0) + (permanentPlan?.totalBytes ?? 0)
                    let label = hasBoth
                        ? "В Корзину и удалить из ~/.Trash (\(RUFormat.bytes(total)))"
                        : (permanentPlan != nil ? "Удалить навсегда (\(RUFormat.bytes(total)))" : "В Корзину (\(RUFormat.bytes(total)))")
                    Label(label, systemImage: permanentPlan != nil && trashPlan == nil ? "flame.fill" : "trash.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(permanentPlan != nil && !confirmPermanentIrreversible)
            }
        }
        .padding(20)
        .frame(width: 640)
    }
}
