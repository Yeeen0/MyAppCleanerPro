import SwiftUI
import AppKit
import SharedCore

struct DiskExplorerView: View {
    @Bindable var store: ScannerStore

    @State private var currentURL: URL = FileManager.default.homeDirectoryForCurrentUser
    @State private var children: [FolderChildItem] = []
    @State private var isLoading: Bool = false
    @State private var includeHidden: Bool = true
    @State private var searchText: String = ""
    @State private var backStack: [URL] = []
    @State private var folderCache: [String: [FolderChildItem]] = [:]
    @State private var folderCacheOrder: [String] = []
    /// Identifies the newest request: a slow answer for a folder the user has already left is ignored.
    @State private var activeLoad: CancelFlag?
    @State private var pendingBasketSnapshot: BasketSnapshot?

    private struct BasketSnapshot: Identifiable {
        let id = UUID()
        let trashPlan: DeletionPlan?
        let permanentTrashItemsPlan: DeletionPlan?

        var allPlans: [DeletionPlan] {
            [trashPlan, permanentTrashItemsPlan].compactMap { $0 }
        }
        var totalBytes: Int64 {
            (trashPlan?.totalBytes ?? 0) + (permanentTrashItemsPlan?.totalBytes ?? 0)
        }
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

    private var displayedChildren: [FolderChildItem] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return children }
        return children.filter { $0.name.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        let visible = displayedChildren
        let totalBytes = visible.reduce(Int64(0)) { $0 + $1.sizeBytes }

        VStack(spacing: 0) {
            header(count: visible.count, totalBytes: totalBytes)
            Divider()
            if isLoading {
                loadingState
            } else if children.isEmpty {
                emptyState
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        TreemapPanel(
                            items: visible,
                            isInBasket: { store.isInBasket($0.url) },
                            onOpen: { load($0.url) },
                            onToggleBasket: { handleToggleBasket($0) }
                        )
                        if visible.isEmpty {
                            EmptyNote(icon: "magnifyingglass", text: "По фильтру «\(searchText)» в этой папке ничего не найдено.")
                                .padding(.vertical, 12)
                        } else {
                            LazyVStack(spacing: 6) {
                                ForEach(visible) { child in
                                    DiskRow(
                                        child: child,
                                        isPicked: store.isInBasket(child.url),
                                        inTrash: isInsideTrash(child.url),
                                        store: store,
                                        onOpen: { load(child.url) },
                                        onToggleBasket: { handleToggleBasket(child) }
                                    )
                                }
                            }
                        }
                    }
                    .padding(18)
                }
            }
            if !store.basket.isEmpty { basketBar }
        }
        .onAppear {
            if children.isEmpty && !isLoading { load(currentURL, pushHistory: false) }
        }
        .onDisappear {
            activeLoad?.cancel()
            isLoading = false
        }
        .onChange(of: store.diskMutationVersion) { _, _ in
            // Refresh after any deletion or Undo, so the map shows what is really on disk.
            folderCache.removeAll()
            folderCacheOrder.removeAll()
            load(currentURL, pushHistory: false, forceRefresh: true, quietly: true)
        }
        .sheet(item: $pendingBasketSnapshot) { snapshot in
            BasketConfirmSheet(
                trashPlan: snapshot.trashPlan,
                permanentPlan: snapshot.permanentTrashItemsPlan
            ) {
                pendingBasketSnapshot = nil
                store.executePlans(snapshot.allPlans)
            }
        }
    }

    // MARK: - Header

    private func header(count: Int, totalBytes: Int64) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Карта диска")
                        .font(.system(size: 24, weight: .bold))
                    Text("Папка: \(RUFormat.bytes(totalBytes)) · \(RUFormat.items(count)) · Клик по папке открывает, по файлу или ⌘-клик — в корзину сбора")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                HStack(spacing: 10) {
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
                if FileManager.default.fileExists(atPath: home.appendingPathComponent("Games").path) {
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
        .padding(.vertical, 14)
    }

    private var breadcrumbs: [URL] {
        DiskPathBreadcrumbs.urls(for: currentURL)
    }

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
        var tokens: [CrumbToken] = [
            .url(parts[0], isLast: false),
            .url(parts[1], isLast: false),
            .ellipsis
        ]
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
                } label: {
                    Image(systemName: "chevron.left")
                }
                .controlSize(.small)
                .disabled(backStack.isEmpty)
                .help("Назад")

                Button {
                    let parent = currentURL.standardizedFileURL.deletingLastPathComponent()
                    load(parent.path.hasPrefix("/") && !parent.path.contains("..") ? parent : URL(fileURLWithPath: "/"))
                } label: {
                    Image(systemName: "arrow.up")
                }
                .controlSize(.small)
                .disabled(isAtRoot)
                .help("На уровень выше")

                Button {
                    let key = cacheKey(for: currentURL, includeHidden: includeHidden)
                    folderCache.removeValue(forKey: key)
                    folderCacheOrder.removeAll { $0 == key }
                    store.diskExplorerCache.invalidate(path: currentURL.standardizedFileURL.path)
                    load(currentURL, pushHistory: false, forceRefresh: true)
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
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
                        Text("…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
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

    // MARK: - Content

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
                isLoading = false
                if let prev = backStack.popLast() {
                    load(prev, pushHistory: false)
                }
            }
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "folder").font(.system(size: 40)).foregroundStyle(.secondary)
            Text("Папка пуста или macOS не разрешает её читать").foregroundStyle(.secondary)
            if !store.hasFullDiskAccess {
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
            ? "Удалить навсегда"
            : (isMixed ? "Выполнить раздельно" : "В Корзину")
        let actionIcon = onlyTrash ? "flame.fill" : "trash.fill"
        return VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                Image(systemName: "basket.fill").foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Корзина сбора: \(RUFormat.items(store.basket.count)) · \(RUFormat.bytes(store.basketBytes))")
                        .font(.subheadline.weight(.semibold))
                    Text(store.basket.map(\.title).joined(separator: ", "))
                        .font(.caption2)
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
                .frame(width: 100)
                Button("Очистить") { store.basket.removeAll() }
                Button(role: .destructive) {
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
                    Label(actionLabel, systemImage: actionIcon)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(store.isDeleting)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .background(.regularMaterial)
        }
    }

    // MARK: - Loading

    private func cacheKey(for url: URL, includeHidden: Bool) -> String {
        "\(url.standardizedFileURL.path)|\(includeHidden)"
    }

    private func handleToggleBasket(_ item: FolderChildItem) {
        if item.isHardProtected {
            store.showToast("«\(item.name)» защищена — её нельзя добавить в корзину сбора")
            return
        }
        store.toggleBasket(item)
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
        }

        currentURL = stdTarget
        let showHidden = includeHidden
        let key = cacheKey(for: stdTarget, includeHidden: showHidden)

        if !forceRefresh, let cached = folderCache[key] {
            children = cached
            isLoading = false
            return
        }

        let flag = CancelFlag()
        let sizeCache = store.diskExplorerCache
        activeLoad = flag
        if !quietly { isLoading = true }
        Task.detached(priority: .userInitiated) {
            let items = HiddenDataScanner.scanDirectoryChildren(
                at: stdTarget, includeHidden: showHidden, maxChildren: 120, cache: sizeCache, isCancelled: { flag.isCancelled }
            )
            await MainActor.run {
                guard !flag.isCancelled else { return }
                folderCache[key] = items
                folderCacheOrder.removeAll { $0 == key }
                folderCacheOrder.append(key)
                while folderCacheOrder.count > 40 {
                    let evicted = folderCacheOrder.removeFirst()
                    folderCache.removeValue(forKey: evicted)
                }
                children = items
                isLoading = false
            }
        }
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.showsHiddenFiles = true
        if panel.runModal() == .OK, let url = panel.url { load(url) }
    }
}

/// Isolated hover container so moving the pointer across treemap tiles does not redraw the list below.
private struct TreemapPanel: View {
    let items: [FolderChildItem]
    let isInBasket: (FolderChildItem) -> Bool
    let onOpen: (FolderChildItem) -> Void
    let onToggleBasket: (FolderChildItem) -> Void

    @State private var hovered: FolderChildItem?

    private var presentKinds: [DiskItemKind] {
        let present = Set(items.map { DiskItemKind($0) })
        return DiskItemKind.allCases.filter { present.contains($0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if items.contains(where: { $0.sizeBytes > 0 }) {
                TreemapView(
                    items: items,
                    isInBasket: isInBasket,
                    onOpen: onOpen,
                    onToggleBasket: onToggleBasket,
                    hovered: $hovered
                )
                .frame(height: 340)
            }
            infoLine
        }
    }

    private var infoLine: some View {
        Group {
            if let hovered {
                HStack(spacing: 12) {
                    Text(hovered.url.path)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    Text(hoveredHint(hovered))
                        .foregroundStyle(.tertiary)
                    Text("\(RUFormat.bytes(hovered.sizeBytes)) · \(String(format: "%.1f%%", hovered.percentOfParent))")
                        .fontWeight(.semibold)
                        .monospacedDigit()
                }
            } else {
                FlowLayout(spacing: 12) {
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

    private func hoveredHint(_ item: FolderChildItem) -> String {
        if item.isHardProtected { return "Защищено" }
        return item.isDirectory ? "Клик — открыть · ⌘-клик — в сбор" : "Клик — в сбор"
    }
}

private struct DiskRow: View {
    let child: FolderChildItem
    let isPicked: Bool
    let inTrash: Bool
    var store: ScannerStore
    let onOpen: () -> Void
    let onToggleBasket: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            FileIconView(path: child.url.path, size: 28)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(child.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if child.isHardProtected {
                        Image(systemName: "lock.shield.fill")
                            .font(.caption2)
                            .foregroundStyle(.blue)
                            .help("Защищено: компонент macOS или папка верхнего уровня")
                    }
                    Spacer(minLength: 6)
                    Text(String(format: "%.1f%%", child.percentOfParent))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                ProgressView(value: min(100, child.percentOfParent), total: 100)
                    .progressViewStyle(.linear)
                    .tint(DiskItemKind(child).color)
            }
            SizeText(bytes: child.sizeBytes, logicalBytes: child.logicalBytes)
                .frame(width: 125, alignment: .trailing)
            HStack(spacing: 5) {
                Button(action: onOpen) { Image(systemName: "arrow.right.circle") }
                    .help("Открыть папку")
                    .disabled(!child.isDirectory)
                Button { revealInFinder(child.url) } label: { Image(systemName: "folder") }
                    .help("Показать в Finder")
                Button(action: onToggleBasket) {
                    Image(systemName: isPicked ? "basket.fill" : "basket")
                        .foregroundStyle(isPicked ? .red : .primary)
                }
                .help(isPicked ? "Убрать из корзины сбора" : "Добавить в корзину сбора")
                .disabled(child.isHardProtected)
            }
            .controlSize(.small)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(isPicked ? Color.red.opacity(0.08) : Color.primary.opacity(0.03))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(isPicked ? Color.red.opacity(0.35) : Color.clear, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { if child.isDirectory { onOpen() } }
        .contextMenu {
            Button("Показать в Finder") { revealInFinder(child.url) }
            Button("Скопировать путь") { copyPathToClipboard(child.url) }
            if !child.isHardProtected {
                Divider()
                if inTrash {
                    Button("Удалить навсегда", role: .destructive) {
                        store.deleteSubpaths([(child.url, child.sizeBytes)], summary: "Корзина: \(child.name)", permanent: true)
                    }
                } else {
                    Button("Переместить в Корзину", role: .destructive) {
                        store.deleteSubpaths([(child.url, child.sizeBytes)], summary: "Карта диска: \(child.name)")
                    }
                    Button("Открыть в Абсолютном удалильщике", role: .destructive) {
                        store.addAbsoluteURLs([child.url])
                        store.selectedDestination = .absoluteDeleter
                    }
                }
            }
        }
    }
}

private struct BasketConfirmSheet: View {
    let trashPlan: DeletionPlan?
    let permanentPlan: DeletionPlan?
    let onConfirm: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: permanentPlan != nil ? "exclamationmark.triangle.fill" : "trash.fill")
                    .font(.title2)
                    .foregroundStyle(permanentPlan != nil ? .orange : .red)
                VStack(alignment: .leading, spacing: 2) {
                    Text(permanentPlan != nil && trashPlan != nil
                         ? "Раздельное удаление корзины сбора"
                         : (permanentPlan != nil ? "Удалить объекты из ~/.Trash навсегда?" : "Переместить собранное в Корзину?"))
                        .font(.title3.weight(.bold))
                    Text("Обычные файлы и объекты внутри ~/.Trash никогда не объединяются в одно безвозвратное удаление.")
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
            .frame(minHeight: 200, maxHeight: 360)

            HStack {
                Button("Отмена") { dismiss() }
                Spacer()
                Button(role: .destructive) {
                    onConfirm()
                    dismiss()
                } label: {
                    let total = (trashPlan?.totalBytes ?? 0) + (permanentPlan?.totalBytes ?? 0)
                    let label = permanentPlan != nil && trashPlan != nil
                        ? "Выполнить оба действия (\(RUFormat.bytes(total)))"
                        : (permanentPlan != nil ? "Удалить навсегда (\(RUFormat.bytes(total)))" : "В Корзину (\(RUFormat.bytes(total)))")
                    Label(label, systemImage: permanentPlan != nil && trashPlan == nil ? "flame.fill" : "trash.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
            }
        }
        .padding(20)
        .frame(width: 620)
    }
}
