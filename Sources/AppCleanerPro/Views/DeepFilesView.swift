import SwiftUI
import SharedCore

enum ClutterSortOption: String, CaseIterable, Identifiable {
    case sizeDesc = "По размеру"
    case ageDesc = "Старше"
    case name = "По имени"

    var id: String { rawValue }
}

struct DeepFilesView: View {
    @Bindable var store: ScannerStore
    var fixedCategory: SafetyCategory? = nil

    @State private var searchText: String = ""
    @State private var sortOption: ClutterSortOption = .sizeDesc
    @State private var showConfirmDelete: Bool = false
    @State private var expandedPaths: Set<String> = []
    @State private var childrenCache: [String: [FolderChildItem]] = [:]
    @State private var loadingPaths: Set<String> = []

    /// Bound directly to `store.selectedDestination` so sidebar and segmented picker NEVER desync!
    private var activeSection: ClutterSection {
        if case .deepFiles(let sec) = store.selectedDestination {
            return sec
        }
        return .installers
    }

    private var sectionBinding: Binding<ClutterSection> {
        Binding(
            get: { activeSection },
            set: { store.selectedDestination = .deepFiles($0) }
        )
    }

    private var visibleClutterIndices: [Int] {
        let filtered = store.clutter.indices.filter { idx in
            let item = store.clutter[idx]
            if let fixedCategory {
                guard item.category == fixedCategory else { return false }
            } else {
                guard item.section == activeSection else { return false }
            }
            if !searchText.isEmpty {
                let q = searchText.lowercased()
                return item.title.lowercased().contains(q)
                    || item.subtitle.lowercased().contains(q)
                    || item.verdictReason.lowercased().contains(q)
            }
            return true
        }
        return filtered.sorted { a, b in
            let lhs = store.clutter[a]
            let rhs = store.clutter[b]
            switch sortOption {
            case .sizeDesc: return lhs.sizeBytes > rhs.sizeBytes
            case .ageDesc: return (lhs.ageDays ?? -1) > (rhs.ageDays ?? -1)
            case .name: return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
        }
    }

    private var visibleAppsForCategory: [InstalledAppItem] {
        guard let fixedCategory else { return [] }
        let q = searchText.lowercased()
        return store.apps.filter { app in
            guard app.category == fixedCategory else { return false }
            if q.isEmpty { return true }
            return app.name.lowercased().contains(q) || app.bundleID.lowercased().contains(q)
        }
    }

    private var selectedClutterItems: [ClutterItem] {
        visibleClutterIndices
            .map { store.clutter[$0] }
            .filter { $0.isSelected && !$0.isProtected && !$0.isOriginalCopy }
    }

    private var selectedTotalBytes: Int64 {
        selectedClutterItems.reduce(0) { $0 + $1.sizeBytes }
    }

    var body: some View {
        VStack(spacing: 0) {
            header

            Divider()

            if !store.hasCompletedScan && store.clutter.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 40))
                        .foregroundStyle(.secondary)
                    Text("Запустите «Полное сканирование» для глубокого анализа всех файлов Mac")
                        .foregroundStyle(.secondary)
                    Button("Начать сканирование") { store.startFullScan() }
                        .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if visibleClutterIndices.isEmpty && visibleAppsForCategory.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 42))
                        .foregroundStyle(.green)
                    Text("В этом разделе чисто — ничего лишнего не найдено!")
                        .font(.headline)
                    if !searchText.isEmpty {
                        Button("Сбросить фильтр") { searchText = "" }
                            .controlSize(.small)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        if !visibleAppsForCategory.isEmpty {
                            HStack {
                                Label("Приложения (\(visibleAppsForCategory.count))", systemImage: "square.grid.2x2.fill")
                                    .font(.headline)
                                Spacer()
                            }
                            .padding(.top, 4)

                            let maxApp = max(1, visibleAppsForCategory.map(\.totalBytes).max() ?? 1)
                            ForEach(visibleAppsForCategory) { app in
                                AppRowCard(app: app, maxTotalBytes: maxApp, store: store)
                            }
                        }

                        if !visibleClutterIndices.isEmpty {
                            if fixedCategory != nil && !visibleAppsForCategory.isEmpty {
                                HStack {
                                    Label("Файлы и остатки (\(visibleClutterIndices.count))", systemImage: "doc.fill")
                                        .font(.headline)
                                    Spacer()
                                }
                                .padding(.top, 10)
                            }

                            ForEach(visibleClutterIndices, id: \.self) { idx in
                                ClutterRowView(
                                    item: $store.clutter[idx],
                                    store: store,
                                    isExpanded: expandedPaths.contains(store.clutter[idx].url.path),
                                    isLoadingChildren: loadingPaths.contains(store.clutter[idx].url.path),
                                    children: childrenCache[store.clutter[idx].url.path] ?? [],
                                    onToggleExpand: { toggleExpand(store.clutter[idx].url) },
                                    onRemoveChild: { child in
                                        store.deleteSubpaths([(child.url, child.sizeBytes)], summary: "Удаление: \(child.name)", permanent: false)
                                        childrenCache[store.clutter[idx].url.path]?.removeAll { $0.id == child.id }
                                    }
                                )
                            }
                        }
                    }
                    .padding(18)
                }
            }

            if !visibleClutterIndices.isEmpty && fixedCategory != .protected {
                bottomActionBar
            }
        }
        .alert("Переместить выбранное в Корзину?", isPresented: $showConfirmDelete) {
            Button("Отмена", role: .cancel) {}
            Button("В Корзину (\(RUFormat.bytes(selectedTotalBytes)))", role: .destructive) {
                let title = fixedCategory?.title ?? activeSection.fullTitle
                store.trashClutterItems(selectedClutterItems, title: "Очистка: \(title)")
            }
        } message: {
            Text("Выбрано \(RUFormat.items(selectedClutterItems.count)) общим объёмом \(RUFormat.bytes(selectedTotalBytes)). Файлы попадут в Корзину macOS — их можно восстановить через ⌘Z.")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    if let cat = fixedCategory {
                        HStack(spacing: 8) {
                            Image(systemName: cat.symbolName).foregroundStyle(cat.color)
                            Text(cat.title).font(.system(size: 24, weight: .bold))
                        }
                        Text(cat.subtitle).font(.caption).foregroundStyle(.secondary)
                    } else {
                        HStack(spacing: 8) {
                            Image(systemName: activeSection.symbolName)
                                .foregroundStyle(activeSection.accentColor)
                            Text(activeSection.fullTitle).font(.system(size: 24, weight: .bold))
                        }
                        Text("Найдено: \(visibleClutterIndices.count) · Объём: \(RUFormat.bytes(store.sectionBytes(activeSection)))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Picker("Сортировка", selection: $sortOption) {
                    ForEach(ClutterSortOption.allCases) { opt in
                        Text(opt.rawValue).tag(opt)
                    }
                }
                .labelsHidden()
                .frame(width: 130)

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Фильтр...", text: $searchText)
                        .textFieldStyle(.plain)
                    if !searchText.isEmpty {
                        Button { searchText = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(7)
                .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                .frame(width: 210)
            }

            if fixedCategory == nil {
                Picker("", selection: sectionBinding) {
                    ForEach(ClutterSection.allCases) { sec in
                        Text("\(sec.title) (\(store.sectionCount(sec)))").tag(sec)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
        }
        .padding(18)
    }

    private var bottomActionBar: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                Button("Выбрать безопасные") {
                    for idx in visibleClutterIndices {
                        let it = store.clutter[idx]
                        if !it.isProtected && !it.isOriginalCopy && (it.category == .mustDelete || it.category == .recommended) {
                            store.clutter[idx].isSelected = true
                        }
                    }
                }
                .controlSize(.small)

                Button("Снять выбор") {
                    for idx in visibleClutterIndices {
                        store.clutter[idx].isSelected = false
                    }
                }
                .controlSize(.small)
                .disabled(selectedClutterItems.isEmpty)

                Spacer()

                Text("Выбрано: \(RUFormat.items(selectedClutterItems.count)) · \(RUFormat.bytes(selectedTotalBytes))")
                    .font(.subheadline.weight(.semibold))

                Button(role: .destructive) {
                    showConfirmDelete = true
                } label: {
                    Label(
                        selectedClutterItems.isEmpty
                            ? "Переместить в Корзину"
                            : "В Корзину (\(RUFormat.bytes(selectedTotalBytes)))",
                        systemImage: "trash.fill"
                    )
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(selectedClutterItems.isEmpty || store.isDeleting)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(.regularMaterial)
        }
    }

    private func toggleExpand(_ url: URL) {
        let p = url.path
        if expandedPaths.contains(p) {
            expandedPaths.remove(p)
            return
        }
        expandedPaths.insert(p)
        guard childrenCache[p] == nil else { return }
        loadingPaths.insert(p)
        Task.detached(priority: .userInitiated) {
            let kids = HiddenDataScanner.scanDirectoryChildren(at: url, includeHidden: true, maxChildren: 40)
            await MainActor.run {
                childrenCache[p] = kids
                loadingPaths.remove(p)
            }
        }
    }
}

struct ClutterRowView: View {
    @Binding var item: ClutterItem
    @Bindable var store: ScannerStore
    var isExpanded: Bool
    var isLoadingChildren: Bool
    var children: [FolderChildItem]
    var onToggleExpand: () -> Void
    var onRemoveChild: (FolderChildItem) -> Void

    @State private var isHovering: Bool = false

    private var canExpand: Bool {
        item.sizeBytes >= 10_000_000 && (item.section == .cachesAndDev || item.section == .orphans)
    }

    var body: some View {
        CardSurface(padding: 12, highlightColor: item.isSelected ? item.category.color : (isHovering ? .accentColor : nil)) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 10) {
                    Toggle("", isOn: $item.isSelected)
                        .labelsHidden()
                        .disabled(item.isProtected || item.isOriginalCopy)

                    if canExpand {
                        Button(action: onToggleExpand) {
                            Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.secondary)
                                .frame(width: 14)
                        }
                        .buttonStyle(.plain)
                        .help("Раскрыть подпапки и отсортировать по размеру")
                    }

                    FileIconView(path: item.url.path, size: 32)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(item.title)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            VerdictBadge(category: item.category, compact: true)
                        }
                        Text(item.verdictReason)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        FlowLayout(spacing: 5) {
                            ForEach(item.tags) { TagPill(tag: $0) }
                            Text(item.subtitle)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }

                    Spacer()

                    VStack(alignment: .trailing, spacing: 6) {
                        Text(RUFormat.bytes(item.sizeBytes))
                            .font(.system(size: 14, weight: .bold, design: .rounded).monospacedDigit())
                        HStack(spacing: 6) {
                            if item.isProtected || item.isOriginalCopy {
                                Image(systemName: "lock.fill")
                                    .font(.caption)
                                    .foregroundStyle(.blue)
                            }
                            Button {
                                revealInFinder(item.url)
                            } label: {
                                Image(systemName: "folder")
                            }
                            .controlSize(.small)
                            .help("Показать в Finder")
                        }
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    if !item.isProtected && !item.isOriginalCopy {
                        item.isSelected.toggle()
                    }
                }

                if isExpanded {
                    if isLoadingChildren {
                        HStack(spacing: 6) {
                            ProgressView().scaleEffect(0.6)
                            Text("Подсчёт подпапок...").font(.caption2).foregroundStyle(.secondary)
                        }
                        .padding(.leading, 40)
                    } else if !children.isEmpty {
                        VStack(spacing: 4) {
                            ForEach(children.prefix(15)) { child in
                                HStack(spacing: 8) {
                                    FileIconView(path: child.url.path, size: 16)
                                    Text(child.name).font(.caption).lineLimit(1)
                                    if child.isHidden {
                                        Text("скрытый").font(.system(size: 8)).foregroundStyle(.orange)
                                    }
                                    Spacer()
                                    Text(String(format: "%.0f%%", child.percentOfParent))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.tertiary)
                                    Text(RUFormat.bytes(child.sizeBytes))
                                        .font(.caption.weight(.semibold).monospacedDigit())
                                        .frame(width: 68, alignment: .trailing)
                                    Button("В Корзину") {
                                        onRemoveChild(child)
                                    }
                                    .controlSize(.mini)
                                    .disabled(child.isHardProtected)
                                }
                                .padding(.leading, 40)
                                .padding(.trailing, 8)
                                .padding(.vertical, 3)
                                .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 6))
                            }
                        }
                    } else {
                        Text("Вложенных папок не найдено")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding(.leading, 40)
                    }
                }
            }
        }
        .onHover { isHovering = $0 }
        .contextMenu {
            Button("Показать в Finder") { revealInFinder(item.url) }
            Button("Скопировать путь") {
                copyPathToClipboard(item.url)
                store.showToast("Путь скопирован")
            }
            if !item.isProtected && !item.isOriginalCopy {
                Divider()
                Button("Отправить в Абсолютный удалильщик") {
                    store.addAbsoluteURLs([item.url])
                    store.selectedDestination = .absoluteDeleter
                }
                Button("Переместить в Корзину", role: .destructive) {
                    store.trashClutterItems([item], title: "Удаление: \(item.title)")
                }
            }
        }
    }
}
