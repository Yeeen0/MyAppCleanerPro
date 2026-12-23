import SwiftUI
import UniformTypeIdentifiers
import SharedCore

enum AppSortOption: String, CaseIterable, Identifiable {
    case sizeDesc = "По размеру"
    case unusedDesc = "Дольше не использовались"
    case category = "По категории"
    case name = "По имени"

    var id: String { rawValue }
}

enum AppQuickFilter: String, CaseIterable, Identifiable {
    case unused90 = "Неиспользуемые >90 дн."
    case neverUsed = "0 запусков"
    case huge1GB = "Гиганты >1 ГБ"
    case intel = "Intel (Rosetta)"

    var id: String { rawValue }
}

struct AppsListView: View {
    @Bindable var store: ScannerStore

    @State private var searchText: String = ""
    @State private var selectedCategory: SafetyCategory? = nil
    @State private var activeQuickFilters: Set<AppQuickFilter> = []
    @State private var sortOption: AppSortOption = .sizeDesc
    @State private var isDropTargeted: Bool = false

    private var maxTotalBytes: Int64 {
        max(1, store.apps.map(\.totalBytes).max() ?? 1)
    }

    private var filteredApps: [InstalledAppItem] {
        var list = store.apps

        if let cat = selectedCategory {
            list = list.filter { $0.category == cat }
        } else if !store.settings.showProtectedApps {
            list = list.filter { !$0.isProtected }
        }
        if !searchText.isEmpty {
            let q = searchText.lowercased()
            list = list.filter {
                $0.name.lowercased().contains(q) || $0.bundleID.lowercased().contains(q)
            }
        }
        for qf in activeQuickFilters {
            switch qf {
            case .unused90:
                list = list.filter { ($0.unusedDays ?? 0) >= 90 }
            case .neverUsed:
                list = list.filter { ($0.useCount ?? -1) == 0 }
            case .huge1GB:
                list = list.filter { $0.totalBytes >= 1_000_000_000 }
            case .intel:
                list = list.filter { $0.architecture == .intelRosetta }
            }
        }

        switch sortOption {
        case .sizeDesc:
            return list.sorted { $0.totalBytes > $1.totalBytes }
        case .unusedDesc:
            return list.sorted { ($0.unusedDays ?? $0.ageDays ?? -1) > ($1.unusedDays ?? $1.ageDays ?? -1) }
        case .category:
            return list.sorted {
                if $0.category.sortRank != $1.category.sortRank { return $0.category.sortRank < $1.category.sortRank }
                return $0.totalBytes > $1.totalBytes
            }
        case .name:
            return list.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Приложения Mac")
                            .font(.system(size: 24, weight: .bold))
                        Text("Показано \(filteredApps.count) из \(store.apps.count) · Наглядная шкала: Приложение (синий) + Данные (фиолетовый) + Кэш (оранжевый)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("Сортировка", selection: $sortOption) {
                        ForEach(AppSortOption.allCases) { opt in
                            Text(opt.rawValue).tag(opt)
                        }
                    }
                    .frame(width: 210)
                }

                dropZone

                HStack(spacing: 10) {
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Поиск по названию или bundle ID...", text: $searchText)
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
                    .frame(maxWidth: 320)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            categoryPill(nil, title: "Все")
                            ForEach(SafetyCategory.allCases) { cat in
                                categoryPill(cat, title: cat.shortTitle)
                            }
                        }
                    }
                }

                HStack(spacing: 6) {
                    ForEach(AppQuickFilter.allCases) { qf in
                        let on = activeQuickFilters.contains(qf)
                        Button {
                            if on { activeQuickFilters.remove(qf) } else { activeQuickFilters.insert(qf) }
                        } label: {
                            Text(qf.rawValue)
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .foregroundStyle(on ? .white : .primary)
                                .background(on ? Color.accentColor : Color.secondary.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                }
            }
            .padding(18)

            Divider()

            if !store.hasCompletedScan && store.apps.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "square.grid.2x2")
                        .font(.system(size: 40))
                        .foregroundStyle(.secondary)
                    Text("Нажмите «Полное сканирование», чтобы увидеть все приложения и их скрытые данные")
                        .foregroundStyle(.secondary)
                    Button("Сканировать") { store.startFullScan() }
                        .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(filteredApps) { app in
                            AppRowCard(app: app, maxTotalBytes: maxTotalBytes, store: store)
                        }
                    }
                    .padding(18)
                }
            }
        }
    }

    private var dropZone: some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.down.app.fill")
                .font(.title2)
                .foregroundStyle(isDropTargeted ? Color.accentColor : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text("Классический режим AppCleaner — перетащите любое .app сюда")
                    .font(.subheadline.weight(.semibold))
                Text("Мгновенно найдём все связанные кэши, контейнеры, настройки и автозапуск.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isDropTargeted ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.28),
                    style: StrokeStyle(lineWidth: 1.4, dash: [6, 4])
                )
        )
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers: providers)
        }
    }

    private func categoryPill(_ category: SafetyCategory?, title: String) -> some View {
        let isActive = (selectedCategory == category)
        let tint = category?.color ?? Color.accentColor
        return Button {
            selectedCategory = category
        } label: {
            Text(title)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .foregroundStyle(isActive ? .white : (category?.color ?? .primary))
                .background(isActive ? tint : tint.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        var matched = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                matched = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    var url: URL?
                    if let data = item as? Data {
                        url = URL(dataRepresentation: data, relativeTo: nil)
                    } else if let directURL = item as? URL {
                        url = directURL
                    }
                    if let url {
                        Task { @MainActor in
                            store.inspectDroppedURLs([url])
                        }
                    }
                }
            }
        }
        return matched
    }
}

struct AppRowCard: View {
    let app: InstalledAppItem
    let maxTotalBytes: Int64
    @Bindable var store: ScannerStore
    @State private var isHovering: Bool = false

    var body: some View {
        CardSurface(padding: 14, highlightColor: isHovering ? app.category.color : nil) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 12) {
                    FileIconView(path: app.url.path, size: 42)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(app.name)
                                .font(.system(size: 15, weight: .semibold))
                            Text("v\(app.version)")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                            if app.architecture != .unknown {
                                Text(app.architecture.shortLabel)
                                    .font(.system(size: 9, weight: .semibold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .foregroundStyle(app.architecture == .intelRosetta ? .orange : .secondary)
                                    .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                            }
                            VerdictBadge(category: app.category, compact: true)
                            Spacer()
                            Text(RUFormat.bytes(app.totalBytes))
                                .font(.system(size: 15, weight: .bold, design: .rounded).monospacedDigit())
                        }

                        Text(app.verdictReason)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                StackedFootprintBar(
                    appBytes: app.appBundleBytes,
                    supportBytes: app.supportDataBytes,
                    cacheBytes: app.cacheBytes,
                    maxTotalBytes: maxTotalBytes
                )

                HStack(spacing: 12) {
                    HStack(spacing: 10) {
                        sizeDot(.blue, "Программа: \(RUFormat.bytes(app.appBundleBytes))")
                        if app.supportDataBytes > 0 {
                            sizeDot(.purple, "Данные: \(RUFormat.bytes(app.supportDataBytes))")
                        }
                        if app.cacheBytes > 0 {
                            sizeDot(.orange, "Кэш: \(RUFormat.bytes(app.cacheBytes))")
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    Spacer()
                }

                HStack(alignment: .center) {
                    FlowLayout(spacing: 5) {
                        ForEach(app.tags.prefix(5)) { tag in
                            TagPill(tag: tag)
                        }
                    }
                    Spacer(minLength: 10)
                    HStack(spacing: 6) {
                        if !app.isSystemApp {
                            Button {
                                store.toggleUserProtection(for: app)
                            } label: {
                                Image(systemName: app.isUserLocked ? "lock.fill" : "lock.open")
                                    .foregroundStyle(app.isUserLocked ? .blue : .secondary)
                            }
                            .help(app.isUserLocked ? "Снять вашу защиту" : "Защитить от удаления")
                            .controlSize(.small)
                        }

                        Button {
                            revealInFinder(app.url)
                        } label: {
                            Image(systemName: "folder")
                        }
                        .help("Показать в Finder")
                        .controlSize(.small)

                        if !app.isProtected && app.cleanableCacheBytes >= 5_000_000 {
                            Button("Очистить кэш (\(RUFormat.bytes(app.cleanableCacheBytes)))") {
                                store.cleanAppCacheOnly(app)
                            }
                            .controlSize(.small)
                        }

                        Button(app.isProtected ? "Подробнее" : "Файлы / Удалить") {
                            store.inspectedApp = app
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(app.isProtected ? .blue : app.category.color)
                        .controlSize(.small)
                    }
                }
            }
        }
        .onHover { isHovering = $0 }
        .onTapGesture(count: 2) {
            store.inspectedApp = app
        }
        .contextMenu {
            Button("Файлы и детали…") { store.inspectedApp = app }
            Button("Показать в Finder") { revealInFinder(app.url) }
            Button("Скопировать путь") {
                copyPathToClipboard(app.url)
                store.showToast("Путь скопирован")
            }
            if !app.isSystemApp {
                Divider()
                Button(app.isUserLocked ? "Снять замок защиты" : "Защитить от удаления") {
                    store.toggleUserProtection(for: app)
                }
            }
            if !app.isHardProtected && app.cleanableCacheBytes >= 5_000_000 {
                Button("Очистить кэш (\(RUFormat.bytes(app.cleanableCacheBytes)))") {
                    store.cleanAppCacheOnly(app)
                }
            }
            if !app.isHardProtected {
                Button("Открыть в Абсолютном удалильщике", role: .destructive) {
                    store.sendAppToAbsoluteDeleter(app)
                }
            }
        }
    }

    private func sizeDot(_ color: Color, _ label: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(label)
        }
    }
}
