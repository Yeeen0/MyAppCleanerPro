import SwiftUI
import AppKit
import SharedCore

struct DiskExplorerView: View {
    @Bindable var store: ScannerStore

    @State private var currentURL: URL = FileManager.default.homeDirectoryForCurrentUser
    @State private var children: [FolderChildItem] = []
    @State private var isLoading: Bool = false
    @State private var includeHidden: Bool = true
    @State private var hovered: FolderChildItem?
    /// Identifies the newest request: a slow answer for a folder the user has already left is ignored.
    @State private var activeLoad: CancelFlag?
    @State private var showBasketConfirm: Bool = false

    private let home = FileManager.default.homeDirectoryForCurrentUser

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if isLoading {
                loadingState
            } else if children.isEmpty {
                emptyState
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        TreemapView(
                            items: children,
                            isInBasket: { store.isInBasket($0.url) },
                            onOpen: { load($0.url) },
                            onToggleBasket: { store.toggleBasket($0) },
                            hovered: $hovered
                        )
                        .frame(height: 340)
                        infoLine
                        LazyVStack(spacing: 6) {
                            ForEach(children) { child in
                                DiskRow(child: child, isPicked: store.isInBasket(child.url), store: store) { load(child.url) }
                            }
                        }
                    }
                    .padding(18)
                }
            }
            if !store.basket.isEmpty { basketBar }
        }
        .onAppear { if children.isEmpty { load(currentURL) } }
        .onDisappear { activeLoad?.cancel() }
        .onChange(of: store.isDeleting) { _, isDeleting in
            // Refresh after a deletion, so the map shows what is really on the disk.
            if !isDeleting { load(currentURL, quietly: true) }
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
                        .onChange(of: includeHidden) { _, _ in load(currentURL) }
                    Button("Выбрать папку...") { pickFolder() }
                }
            }
            HStack(spacing: 6) {
                quickChip("Дом (~)", home)
                quickChip("~/Library", home.appendingPathComponent("Library"))
                quickChip("Application Support", home.appendingPathComponent("Library/Application Support"))
                quickChip("Загрузки", home.appendingPathComponent("Downloads"))
                quickChip("Программы", URL(fileURLWithPath: "/Applications"))
                quickChip("Весь диск", URL(fileURLWithPath: "/"))
                Spacer()
            }
            breadcrumbBar
        }
        .padding(18)
    }

    private var breadcrumbs: [URL] {
        var parts: [URL] = []
        var url = currentURL.standardizedFileURL
        while true {
            parts.insert(url, at: 0)
            let parent = url.deletingLastPathComponent()
            if parent.path == url.path { return parts }
            url = parent
        }
    }

    private var breadcrumbBar: some View {
        let parts = breadcrumbs
        return ScrollView(.horizontal, showsIndicators: false) {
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
            Text("Подсчёт размеров в «\(currentURL.lastPathComponent)»...")
                .font(.subheadline)
                .foregroundStyle(.secondary)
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
                ForEach(presentKinds, id: \.self) { kind in
                    HStack(spacing: 4) {
                        Circle().fill(kind.color).frame(width: 8, height: 8)
                        Text(kind.title)
                    }
                }
                Spacer()
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(height: 16)
    }

    private var presentKinds: [DiskItemKind] {
        let present = Set(children.map { DiskItemKind($0) })
        return DiskItemKind.allCases.filter { present.contains($0) }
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

    private func load(_ url: URL, quietly: Bool = false) {
        activeLoad?.cancel()
        let flag = CancelFlag()
        activeLoad = flag
        currentURL = url
        hovered = nil
        if !quietly { isLoading = true }
        let showHidden = includeHidden
        Task.detached(priority: .userInitiated) {
            let items = HiddenDataScanner.scanDirectoryChildren(
                at: url, includeHidden: showHidden, maxChildren: 120, isCancelled: { flag.isCancelled }
            )
            await MainActor.run {
                guard !flag.isCancelled else { return }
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

private struct DiskRow: View {
    let child: FolderChildItem
    let isPicked: Bool
    var store: ScannerStore
    let onOpen: () -> Void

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
                Button { store.toggleBasket(child) } label: {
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
        .onTapGesture(count: 2) { if child.isDirectory { onOpen() } }
        .contextMenu {
            Button("Показать в Finder") { revealInFinder(child.url) }
            Button("Скопировать путь") { copyPathToClipboard(child.url) }
            if !child.isHardProtected {
                Divider()
                Button("Переместить в Корзину", role: .destructive) {
                    store.deleteSubpaths([(child.url, child.sizeBytes)], summary: "Карта диска: \(child.name)")
                }
            }
        }
    }
}
