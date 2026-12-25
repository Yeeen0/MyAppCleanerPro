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
    @State private var hasCacheSession: Bool = false
    @State private var backStack: [URL] = []
    @State private var folderCache: [String: [FolderChildItem]] = [:]
    /// Identifies the newest request: a slow answer for a folder the user has already left is ignored.
    @State private var activeLoad: CancelFlag?
    @State private var showBasketConfirm: Bool = false

    private let home = FileManager.default.homeDirectoryForCurrentUser

    private var displayedChildren: [FolderChildItem] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return children }
        return children.filter { $0.name.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        let visible = displayedChildren
        return VStack(spacing: 0) {
            header
            Divider()
            if isLoading {
                loadingState
            } else if children.isEmpty {
                emptyState
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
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
            if !hasCacheSession {
                DirectorySizeCache.shared.beginSession()
                hasCacheSession = true
            }
            if children.isEmpty && !isLoading { load(currentURL, pushHistory: false) }
        }
        .onDisappear {
            activeLoad?.cancel()
            isLoading = false
            if hasCacheSession {
                DirectorySizeCache.shared.endSession()
                hasCacheSession = false
            }
        }
        .onChange(of: store.isDeleting) { _, isDeleting in
            // Refresh after a deletion, so the map shows what is really on the disk.
            if !isDeleting {
                folderCache.removeAll()
                load(currentURL, pushHistory: false, forceRefresh: true, quietly: true)
            }
        }
        .alert("Переместить собранное в Корзину?", isPresented: $showBasketConfirm) {
            Button("Отмена", role: .cancel) {}
            Button("В Корзину (\(RUFormat.bytes(store.basketBytes)))", role: .destructive) { store.trashBasket() }
        } message: {
            Text("\(RUFormat.items(store.basket.count)) общим объёмом \(RUFormat.bytes(store.basketBytes)). Отменить можно через ⌘Z.")
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScreenHeader(
                title: "Карта диска",
                subtitle: "Площадь плитки показывает место на диске. Клик открывает папку, ⌘-клик кладёт её в корзину сбора."
            ) {
                HStack {
                    Toggle("Скрытые файлы", isOn: $includeHidden)
                        .toggleStyle(.checkbox)
                        .onChange(of: includeHidden) { _, _ in load(currentURL, pushHistory: false) }
                    Button("Выбрать папку...") { pickFolder() }
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    quickChip("Дом (~)", home)
                    if FileManager.default.fileExists(atPath: home.appendingPathComponent("Games").path) {
                        quickChip("Игры", home.appendingPathComponent("Games"))
                    }
                    quickChip("~/Library", home.appendingPathComponent("Library"))
                    quickChip("Application Support", home.appendingPathComponent("Library/Application Support"))
                    quickChip("Загрузки", home.appendingPathComponent("Downloads"))
                    quickChip("Программы", URL(fileURLWithPath: "/Applications"))
                    quickChip("Весь диск", URL(fileURLWithPath: "/"))
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                breadcrumbBar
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
                .frame(width: 180)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
            }
        }
        .padding(18)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var breadcrumbs: [URL] {
        DiskPathBreadcrumbs.urls(for: currentURL)
    }

    private var breadcrumbBar: some View {
        let parts = breadcrumbs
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
                    DirectorySizeCache.shared.invalidate(path: currentURL.standardizedFileURL.path)
                    load(currentURL, pushHistory: false, forceRefresh: true)
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .controlSize(.small)
                .disabled(isLoading)
                .help("Пересчитать размеры в текущей папке")
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(Array(parts.enumerated()), id: \.offset) { index, url in
                        if index > 0 {
                            Image(systemName: "chevron.right").font(.system(size: 9)).foregroundStyle(.tertiary)
                        }
                        Button(url.path == "/" ? "Mac" : url.lastPathComponent) { load(url) }
                            .buttonStyle(.plain)
                            .font(.caption.weight(index == parts.count - 1 ? .bold : .regular))
                            .foregroundStyle(index == parts.count - 1 ? .primary : .secondary)
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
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
        VStack(spacing: 0) {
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
                    showBasketConfirm = true
                } label: {
                    Label("В Корзину", systemImage: "trash.fill")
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
        activeLoad = flag
        if !quietly { isLoading = true }
        Task.detached(priority: .userInitiated) {
            let items = HiddenDataScanner.scanDirectoryChildren(
                at: stdTarget, includeHidden: showHidden, maxChildren: 120, isCancelled: { flag.isCancelled }
            )
            await MainActor.run {
                guard !flag.isCancelled else { return }
                folderCache[key] = items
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
        VStack(alignment: .leading, spacing: 12) {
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
        HStack(spacing: 14) {
            if let hovered {
                Text(hovered.url.path)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Text("\(RUFormat.bytes(hovered.sizeBytes)) · \(String(format: "%.1f%%", hovered.percentOfParent))")
                    .monospacedDigit()
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        ForEach(presentKinds, id: \.self) { kind in
                            HStack(spacing: 4) {
                                Circle().fill(kind.color).frame(width: 8, height: 8)
                                Text(kind.title)
                            }
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(height: 16)
    }
}

private struct DiskRow: View {
    let child: FolderChildItem
    let isPicked: Bool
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
                }
                ProgressView(value: min(100, child.percentOfParent), total: 100)
                    .progressViewStyle(.linear)
                    .tint(DiskItemKind(child).color)
            }
            SizeText(bytes: child.sizeBytes, logicalBytes: child.logicalBytes)
                .frame(width: 130, alignment: .trailing)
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
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { if child.isDirectory { onOpen() } }
        .contextMenu {
            Button("Показать в Finder") { revealInFinder(child.url) }
            Button("Скопировать путь") { copyPathToClipboard(child.url) }
            if !child.isHardProtected {
                Divider()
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
