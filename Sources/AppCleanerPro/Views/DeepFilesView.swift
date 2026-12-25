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
    @State private var pendingTrashPlan: DeletionPlan?
    @State private var folders = FolderChildrenModel()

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

    private var visibleItems: [ClutterItem] {
        let query = searchText.lowercased()
        let filtered = store.clutter.filter { item in
            if let fixedCategory {
                guard item.category == fixedCategory else { return false }
            } else {
                guard item.section == activeSection else { return false }
            }
            return query.isEmpty
                || item.title.lowercased().contains(query)
                || item.subtitle.lowercased().contains(query)
                || item.verdictReason.lowercased().contains(query)
        }
        return filtered.sorted { lhs, rhs in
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

    /// Items are addressed by id. Positions in `store.clutter` shift when files disappear, and a row that
    /// still held an old index crashed the app.
    private func setSelected(_ isSelected: Bool, ids: Set<String>) {
        for index in store.clutter.indices where ids.contains(store.clutter[index].id) {
            store.clutter[index].isSelected = isSelected
        }
    }

    var body: some View {
        // Filtered and sorted once per redraw; the list, the header and the action bar share the result.
        let items = visibleItems
        let apps = visibleAppsForCategory
        let selected = items.filter { $0.isSelected && !$0.isProtected && !$0.isOriginalCopy }
        let selectedBytes = selected.reduce(Int64(0)) { $0 + $1.sizeBytes }

        return VStack(spacing: 0) {
            header(count: items.count)

            Divider()

            if store.isLoadingSavedScan {
                ProgressView("Открываю последний скан...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !store.hasCompletedScan && store.clutter.isEmpty {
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
            } else if items.isEmpty && apps.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 42))
                        .foregroundStyle(.green)
                    Text(searchText.isEmpty ? "В этом разделе чисто" : "По фильтру ничего не найдено")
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
                        if !apps.isEmpty {
                            sectionTitle("Приложения (\(apps.count))", icon: "square.grid.2x2.fill")
                            let largest = max(1, apps.map(\.totalBytes).max() ?? 1)
                            ForEach(apps) { app in
                                AppRowCard(app: app, maxTotalBytes: largest, store: store)
                            }
                        }
                        if !items.isEmpty {
                            if !apps.isEmpty {
                                sectionTitle("Файлы и остатки (\(items.count))", icon: "doc.fill")
                            }
                            ForEach(items) { item in
                                ClutterRowView(item: item, store: store, folders: folders) { isSelected in
                                    setSelected(isSelected, ids: [item.id])
                                }
                            }
                        }
                    }
                    .padding(18)
                }
            }

            if !items.isEmpty && fixedCategory != .protected {
                bottomActionBar(items: items, selected: selected, bytes: selectedBytes)
            }
        }
        .alert("Переместить выбранное в Корзину?", isPresented: Binding(
            get: { pendingTrashPlan != nil },
            set: { if !$0 { pendingTrashPlan = nil } }
        )) {
            Button("Отмена", role: .cancel) { pendingTrashPlan = nil }
            if let plan = pendingTrashPlan {
                Button("В Корзину (\(RUFormat.bytes(plan.totalBytes)))", role: .destructive) {
                    pendingTrashPlan = nil
                    store.execute(plan)
                }
            }
        } message: {
            if let plan = pendingTrashPlan {
                Text("Выбрано \(RUFormat.items(plan.items.count)) общим объёмом \(RUFormat.bytes(plan.totalBytes)). Файлы попадут в Корзину macOS — их можно восстановить через ⌘Z.")
            }
        }
    }

    private func sectionTitle(_ text: String, icon: String) -> some View {
        HStack {
            Label(text, systemImage: icon).font(.headline)
            Spacer()
        }
        .padding(.top, 6)
    }

    private func header(count: Int) -> some View {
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
                        Text("Найдено: \(count) · Объём: \(RUFormat.bytes(store.sectionBytes(activeSection)))")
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

            // Adaptive pill tabs (replaces clipped 7-segment Picker at 1080px)
            FlowLayout(spacing: 6) {
                ForEach(ClutterSection.allCases.filter { $0 != .launchItems }) { sec in
                    let isActive = (fixedCategory == nil && activeSection == sec)
                    Button {
                        store.selectedDestination = .deepFiles(sec)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: sec.symbolName).font(.system(size: 10))
                            Text("\(sec.title) (\(store.sectionCount(sec)))")
                                .font(.caption.weight(.semibold))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .foregroundStyle(isActive ? .white : .primary)
                        .background(isActive ? sec.accentColor : Color.secondary.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }

                // Category filter pills integrated directly into the hub
                ForEach([SafetyCategory.mustDelete, .recommended, .review, .protected]) { cat in
                    let isActive = (fixedCategory == cat)
                    Button {
                        store.selectedDestination = .category(cat)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: cat.symbolName).font(.system(size: 9))
                            Text("\(cat.shortTitle) (\(store.categoryCount(cat)))")
                                .font(.caption.weight(.semibold))
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .foregroundStyle(isActive ? .white : cat.color)
                        .background(isActive ? cat.color : cat.color.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(18)
    }

    private func bottomActionBar(items: [ClutterItem], selected: [ClutterItem], bytes: Int64) -> some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                Button("Выбрать безопасные") {
                    setSelected(true, ids: Set(items.filter {
                        !$0.isProtected && !$0.isOriginalCopy && ($0.category == .mustDelete || $0.category == .recommended)
                    }.map(\.id)))
                }
                .controlSize(.small)

                Button("Снять выбор") { setSelected(false, ids: Set(items.map(\.id))) }
                    .controlSize(.small)
                    .disabled(selected.isEmpty)

                Spacer()

                Text("Выбрано: \(RUFormat.items(selected.count)) · \(RUFormat.bytes(bytes))")
                    .font(.subheadline.weight(.semibold))

                Button(role: .destructive) {
                    let check = DuplicateGroupReconciler.splitBySurvivingCopy(
                        deleting: selected,
                        all: store.clutter
                    )
                    if !check.refused.isEmpty {
                        store.lastTrashError = "Оставлено \(RUFormat.files(check.refused.count)): вторая копия с тех пор удалена или изменилась, и на диске больше нет такого же файла. Запустите новое сканирование."
                    }
                    let title = fixedCategory?.title ?? activeSection.fullTitle
                    let plan = DeletionPlan.forClutterItems(check.allowed, summary: "Очистка: \(title)", mode: .trash)
                    if !plan.isEmpty { pendingTrashPlan = plan }
                } label: {
                    Label("Переместить в Корзину", systemImage: "trash.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(selected.isEmpty || store.isDeleting)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(.regularMaterial)
        }
    }
}

struct ClutterRowView: View {
    let item: ClutterItem
    var store: ScannerStore
    var folders: FolderChildrenModel
    let onSelect: (Bool) -> Void

    @State private var isHovering: Bool = false

    private var isLocked: Bool { item.isProtected || item.isOriginalCopy }

    private var canExpand: Bool {
        item.sizeBytes >= 10_000_000 && (item.section == .cachesAndDev || item.section == .orphans) && isDirectoryAtPath(item.url)
    }

    var body: some View {
        CardSurface(padding: 12, highlightColor: item.isSelected ? item.category.color : (isHovering ? .accentColor : nil)) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 10) {
                    Toggle("", isOn: Binding(get: { item.isSelected }, set: { onSelect($0) }))
                        .labelsHidden()
                        .disabled(isLocked)
                        .accessibilityLabel("Выбрать \(item.title)")

                    if canExpand {
                        Button { folders.toggle(item.url) } label: {
                            Image(systemName: folders.isExpanded(item.url) ? "chevron.down" : "chevron.right")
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
                        SizeText(bytes: item.sizeBytes, logicalBytes: item.logicalBytes, size: 14)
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
                    if !isLocked { onSelect(!item.isSelected) }
                }

                if folders.isExpanded(item.url) {
                    FolderChildrenView(url: item.url, model: folders, indent: 40, isDeleting: store.isDeleting) { child in
                        store.deleteSubpaths([(child.url, child.sizeBytes)], summary: "Удаление: \(child.name)")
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
