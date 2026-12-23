import SwiftUI
import SharedCore

private enum InternalDataFilter: String, CaseIterable, Identifiable {
    case all = "Все"
    case safe = "Безопасно"
    case review = "Проверить"
    var id: String { rawValue }
}

struct HiddenAndSteamView: View {
    @Bindable var store: ScannerStore

    @State private var expandedPaths: Set<String> = []
    @State private var expandedAppKeys: Set<String> = []
    @State private var childrenCache: [String: [FolderChildItem]] = [:]
    @State private var loadingPaths: Set<String> = []
    @State private var pendingPermanentGame: SteamGameItem?
    @State private var showConfirmCleanAllSafe: Bool = false
    @State private var filter: InternalDataFilter = .all
    @State private var searchText: String = ""
    @State private var didAutoExpand: Bool = false

    private var filteredGroups: [AppInternalAuditGroup] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return store.appInternalAudits.compactMap { group in
            let matchingItems = group.items.filter { item in
                let matchesFilter: Bool
                switch filter {
                case .all: matchesFilter = true
                case .safe: matchesFilter = item.safety == .safeToDelete
                case .review: matchesFilter = item.safety == .reviewHeavy
                }
                guard matchesFilter else { return false }
                guard !q.isEmpty else { return true }
                return group.appName.lowercased().contains(q)
                    || item.title.lowercased().contains(q)
                    || item.relativePath.lowercased().contains(q)
                    || item.kindLabel.lowercased().contains(q)
            }
            guard !matchingItems.isEmpty else { return nil }
            return AppInternalAuditGroup(
                appName: group.appName,
                appBundlePath: group.appBundlePath,
                rootPaths: group.rootPaths,
                items: matchingItems
            )
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header

                summarySafeCleanCard

                allAppsInternalSection

                if !store.steamAudit.games.isEmpty || !store.steamAudit.accounts.isEmpty || !store.steamAudit.internalCleanableFolders.isEmpty {
                    steamSection
                }

                hiddenHeavySection
            }
            .padding(20)
        }
        .onAppear {
            if store.appInternalAudits.isEmpty && store.hiddenHeavyItems.isEmpty && store.steamAudit.steamRootURL == nil {
                store.refreshHiddenAndSteam()
            }
            applyAutoExpandIfNeeded()
        }
        .onChange(of: store.appInternalAudits.count) { _, _ in
            applyAutoExpandIfNeeded()
        }
        .onChange(of: store.focusedInternalAppName) { _, _ in
            if let focused = store.focusedInternalAppName {
                expandedAppKeys.insert(focused.lowercased())
                searchText = focused
                store.focusedInternalAppName = nil
            }
        }
        .alert("Безопасно очистить внутренний мусор?", isPresented: $showConfirmCleanAllSafe) {
            Button("Отмена", role: .cancel) {}
            Button("В Корзину (\(RUFormat.bytes(store.totalSafeInternalBytes)))", role: .destructive) {
                store.cleanAllSafeInternalData()
            }
        } message: {
            let cnt = store.allSafeInternalItems().count
            Text("В Корзину macOS (можно вернуть через ⌘Z) будут перемещены только безопасные кэши, логи, временные файлы и офлайн ИИ-модели (\(RUFormat.items(cnt))). Закладки, пароли, настройки, сохранения, почта и активные входы НЕ затрагиваются.")
        }
        .alert("Удалить игру навсегда?", isPresented: Binding(
            get: { pendingPermanentGame != nil },
            set: { if !$0 { pendingPermanentGame = nil } }
        )) {
            Button("Отмена", role: .cancel) { pendingPermanentGame = nil }
            if let g = pendingPermanentGame {
                Button("Уничтожить (\(RUFormat.bytes(g.sizeBytes)))", role: .destructive) {
                    store.deleteSubpaths(g.removalURLs, summary: "Удаление игры Steam: \(g.name)", permanent: true)
                    pendingPermanentGame = nil
                }
            }
        } message: {
            if let g = pendingPermanentGame {
                Text("Будут удалены папка игры «\(g.installDirName)» и манифест \(g.manifestURL.lastPathComponent). Сам Steam и другие игры останутся нетронутыми.")
            }
        }
    }

    private func applyAutoExpandIfNeeded() {
        if let focused = store.focusedInternalAppName {
            expandedAppKeys.insert(focused.lowercased())
            searchText = focused
            store.focusedInternalAppName = nil
            didAutoExpand = true
            return
        }
        guard !didAutoExpand, !store.appInternalAudits.isEmpty else { return }
        for g in store.appInternalAudits.prefix(2) {
            expandedAppKeys.insert(g.id)
        }
        didAutoExpand = true
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Скрытые данные приложений")
                    .font(.system(size: 28, weight: .bold))
                Text("Проверяет скрытые хранилища всех программ (Application Support, Containers, Group Containers) и отделяет безопасный мусор от нужных файлов.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 8) {
                Button {
                    store.toggleFinderHiddenFiles()
                } label: {
                    Label(
                        store.finderShowsHiddenFiles ? "Скрытые в Finder: ВКЛ" : "Скрытые в Finder: ВЫКЛ",
                        systemImage: store.finderShowsHiddenFiles ? "eye.fill" : "eye.slash.fill"
                    )
                }
                .tint(store.finderShowsHiddenFiles ? .blue : .secondary)

                Button {
                    childrenCache.removeAll()
                    expandedPaths.removeAll()
                    store.refreshHiddenAndSteam()
                } label: {
                    Label("Обновить", systemImage: "arrow.clockwise")
                }
            }
        }
    }

    private var summarySafeCleanCard: some View {
        CardSurface {
            HStack(spacing: 16) {
                internalKPI(
                    icon: "checkmark.circle.fill",
                    color: .green,
                    title: "Безопасно удалить",
                    value: RUFormat.bytes(store.totalSafeInternalBytes),
                    subtitle: "\(store.allSafeInternalItems().count) кэшей / моделей / логов"
                )
                Divider().frame(height: 44)
                internalKPI(
                    icon: "eye.fill",
                    color: .orange,
                    title: "На проверку",
                    value: RUFormat.bytes(store.totalReviewInternalBytes),
                    subtitle: "IndexedDB, игры, Wine, прочее"
                )
                Divider().frame(height: 44)
                internalKPI(
                    icon: "lock.shield.fill",
                    color: .blue,
                    title: "Нужно приложениям",
                    value: RUFormat.bytes(store.totalEssentialInternalBytes),
                    subtitle: "Защищено — не удаляем"
                )
                Spacer()
                Button {
                    showConfirmCleanAllSafe = true
                } label: {
                    Label("Безопасно очистить всё (\(RUFormat.bytes(store.totalSafeInternalBytes)))", systemImage: "sparkles")
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .controlSize(.large)
                .disabled(store.totalSafeInternalBytes <= 0)
            }
        }
    }

    private func internalKPI(icon: String, color: Color, title: String, value: String, subtitle: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(color)
            VStack(alignment: .leading, spacing: 2) {
                Text(value)
                    .font(.system(size: 18, weight: .bold, design: .rounded).monospacedDigit())
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var allAppsInternalSection: some View {
        CardSurface {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Label("Внутренние данные всех приложений", systemImage: "externaldrive.badge.checkmark")
                        .font(.headline)
                    Spacer()
                    Picker("", selection: $filter) {
                        ForEach(InternalDataFilter.allCases) { f in
                            Text(f.rawValue).tag(f)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 260)

                    HStack(spacing: 5) {
                        Image(systemName: "magnifyingglass").font(.caption).foregroundStyle(.secondary)
                        TextField("Приложение или папка...", text: $searchText)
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
                    .padding(.vertical, 5)
                    .frame(width: 200)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                }

                if store.appInternalAudits.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView().scaleEffect(0.7)
                        Text("Анализ внутренних папок всех приложений (Chrome, Teams, VS Code, Office, игры…)...")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 12)
                } else if filteredGroups.isEmpty {
                    Text("По текущему фильтру ничего не найдено.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 8)
                } else {
                    ForEach(filteredGroups) { group in
                        appAuditCard(group)
                    }
                }
            }
        }
    }

    private func appAuditCard(_ group: AppInternalAuditGroup) -> some View {
        let isExpanded = expandedAppKeys.contains(group.id)
        let iconPath = group.appBundlePath ?? group.rootPaths.first ?? ""

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Button {
                    if isExpanded {
                        expandedAppKeys.remove(group.id)
                    } else {
                        expandedAppKeys.insert(group.id)
                    }
                } label: {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.bold))
                        .frame(width: 18)
                }
                .buttonStyle(.plain)

                FileIconView(path: iconPath, size: 32)

                VStack(alignment: .leading, spacing: 3) {
                    Text(group.appName)
                        .font(.subheadline.weight(.bold))
                    FlowLayout(spacing: 6) {
                        if group.safeToDeleteBytes > 0 {
                            safetyPill(color: .green, icon: "checkmark.circle.fill", text: "Безопасно: \(RUFormat.bytes(group.safeToDeleteBytes))")
                        }
                        if group.reviewBytes > 0 {
                            safetyPill(color: .orange, icon: "eye.fill", text: "Проверить: \(RUFormat.bytes(group.reviewBytes))")
                        }
                        if group.essentialItemCount > 0 {
                            safetyPill(color: .blue, icon: "lock.shield.fill", text: "Защищено: \(group.essentialItemCount)")
                        }
                    }
                }

                Spacer()

                if group.safeToDeleteBytes > 0 {
                    Button {
                        // Clean only safe items from the full stored group (not narrowed by search)
                        if let fullGroup = store.appInternalAudits.first(where: { $0.id == group.id }) {
                            store.cleanSafeInternalData(for: fullGroup)
                        }
                    } label: {
                        Label("Очистить кэш (\(RUFormat.bytes(group.safeToDeleteBytes)))", systemImage: "trash")
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if isExpanded {
                    expandedAppKeys.remove(group.id)
                } else {
                    expandedAppKeys.insert(group.id)
                }
            }

            if isExpanded {
                VStack(spacing: 5) {
                    ForEach(group.items) { item in
                        appInternalItemRow(item)
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(12)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10))
    }

    private func appInternalItemRow(_ item: AppInternalDataItem) -> some View {
        let isExpanded = expandedPaths.contains(item.url.path)
        let color: Color = switch item.safety {
        case .safeToDelete: .green
        case .reviewHeavy: .orange
        case .essentialKeep: .blue
        }
        let icon: String = switch item.safety {
        case .safeToDelete: "checkmark.circle.fill"
        case .reviewHeavy: "eye.fill"
        case .essentialKeep: "lock.shield.fill"
        }

        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .center, spacing: 8) {
                if item.safety == .reviewHeavy {
                    Button {
                        toggleExpand(item.url)
                    } label: {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.caption2.weight(.bold))
                            .frame(width: 14)
                    }
                    .buttonStyle(.plain)
                    .help("Раскрыть содержимое и отсортировать по размеру")
                } else {
                    Spacer().frame(width: 14)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        safetyPill(color: color, icon: icon, text: item.safety.shortTitle)
                        Text(item.title)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                        Text("· \(item.kindLabel)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Text(item.explanation)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Text(item.relativePath)
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer()

                Text(RUFormat.bytes(item.sizeBytes))
                    .font(.caption.weight(.bold).monospacedDigit())
                    .frame(width: 78, alignment: .trailing)

                HStack(spacing: 5) {
                    Button { revealInFinder(item.url) } label: {
                        Image(systemName: "folder")
                    }
                    .controlSize(.small)
                    .help("Показать в Finder")

                    if item.safety == .essentialKeep {
                        HStack(spacing: 3) {
                            Image(systemName: "lock.shield.fill")
                            Text("Не трогаем")
                        }
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.blue)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.blue.opacity(0.12), in: Capsule())
                    } else {
                        Button("В Корзину") {
                            store.deleteSubpaths([(item.url, item.sizeBytes)], summary: "\(item.appName): \(item.title)", permanent: false)
                        }
                        .controlSize(.small)
                    }
                }
            }

            if isExpanded && item.safety == .reviewHeavy {
                drillDownChildrenView(for: item.url, parentLabel: item.appName)
            }
        }
        .padding(.leading, 22)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
        .background(color.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
    }

    private func safetyPill(color: Color, icon: String, text: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 9))
            Text(text)
                .font(.system(size: 10, weight: .semibold))
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .foregroundStyle(color)
        .background(color.opacity(0.14), in: Capsule())
    }

    @ViewBuilder
    private func drillDownChildrenView(for url: URL, parentLabel: String) -> some View {
        VStack(spacing: 4) {
            if loadingPaths.contains(url.path) {
                HStack(spacing: 6) {
                    ProgressView().scaleEffect(0.6)
                    Text("Сканирование подпапок...").font(.caption2).foregroundStyle(.secondary)
                }
                .padding(.leading, 28)
            } else if let children = childrenCache[url.path], !children.isEmpty {
                ForEach(children.prefix(15)) { child in
                    HStack(spacing: 8) {
                        FileIconView(path: child.url.path, size: 16)
                        Text(child.name)
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                        if child.isHidden {
                            Text("скрытый").font(.system(size: 9)).foregroundStyle(.orange)
                        }
                        Spacer()
                        Text(String(format: "%.0f%%", child.percentOfParent))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                        Text(RUFormat.bytes(child.sizeBytes))
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .frame(width: 72, alignment: .trailing)
                        Button("В Корзину") {
                            store.deleteSubpaths([(child.url, child.sizeBytes)], summary: "\(parentLabel): \(child.name)", permanent: false)
                            childrenCache[url.path]?.removeAll { $0.id == child.id }
                        }
                        .controlSize(.mini)
                        .disabled(child.isHardProtected)
                    }
                    .padding(.leading, 28)
                    .padding(.trailing, 8)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 6))
                }
            } else {
                Text("Папка пуста или недоступна")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 28)
            }
        }
        .padding(.top, 4)
    }

    private var steamSection: some View {
        CardSurface {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Image(systemName: "gamecontroller.fill")
                        .font(.title2)
                        .foregroundStyle(.indigo)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Steam: игры и аккаунты")
                            .font(.headline)
                        Text("Всего игр на \(RUFormat.bytes(store.steamAudit.totalGamesBytes)) · С других аккаунтов: \(RUFormat.bytes(store.steamAudit.otherAccountGamesBytes))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                if !store.steamAudit.accounts.isEmpty {
                    FlowLayout(spacing: 6) {
                        ForEach(store.steamAudit.accounts) { acc in
                            HStack(spacing: 5) {
                                Image(systemName: acc.isMostRecent ? "person.crop.circle.fill.badge.checkmark" : "person.crop.circle")
                                Text(acc.isMostRecent ? "Активный: \(acc.accountName)" : "Другой аккаунт: \(acc.accountName) (\(acc.personaName))")
                            }
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .foregroundStyle(acc.isMostRecent ? .green : .orange)
                            .background((acc.isMostRecent ? Color.green : Color.orange).opacity(0.14), in: Capsule())
                        }
                    }
                }

                if store.steamAudit.games.isEmpty {
                    Text("Установленных игр Steam не найдено.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(store.steamAudit.games) { game in
                        HStack(alignment: .center, spacing: 12) {
                            FileIconView(path: game.gameURL.path, size: 36)
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 8) {
                                    Text(game.name)
                                        .font(.subheadline.weight(.bold))
                                    if game.isFromOtherAccount {
                                        Text("👤 Другой аккаунт: \(game.ownerAccountName ?? game.lastOwnerID ?? "?")")
                                            .font(.system(size: 10, weight: .bold))
                                            .padding(.horizontal, 7).padding(.vertical, 2.5)
                                            .foregroundStyle(.red)
                                            .background(Color.red.opacity(0.14), in: Capsule())
                                    }
                                }
                                FlowLayout(spacing: 5) {
                                    if let d = game.daysSincePlayed {
                                        TagPill(tag: SmartTag(
                                            text: d == 0 ? "Играли сегодня" : "Не запускалась \(RUFormat.days(d))",
                                            icon: "zzz",
                                            tone: d >= 90 ? .danger : .info
                                        ))
                                    }
                                    TagPill(tag: SmartTag(
                                        text: "AppID \(game.appID)",
                                        icon: "number",
                                        tone: .info
                                    ))
                                }
                                Text(game.gameURL.path)
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 6) {
                                Text(RUFormat.bytes(game.sizeBytes))
                                    .font(.system(size: 16, weight: .bold, design: .rounded).monospacedDigit())
                                HStack(spacing: 6) {
                                    Button { revealInFinder(game.gameURL) } label: {
                                        Image(systemName: "folder")
                                    }
                                    .controlSize(.small)
                                    .help("Показать папку игры")

                                    Button("В Корзину") {
                                        store.deleteSubpaths(game.removalURLs, summary: "Игра Steam: \(game.name)", permanent: false)
                                    }
                                    .controlSize(.small)

                                    Button(role: .destructive) {
                                        pendingPermanentGame = game
                                    } label: {
                                        Image(systemName: "flame.fill")
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .tint(.red)
                                    .controlSize(.small)
                                    .help("Удалить игру навсегда (Steam не трогаем)")
                                }
                            }
                        }
                        .padding(12)
                        .background(
                            (game.isFromOtherAccount ? Color.red : Color.primary).opacity(game.isFromOtherAccount ? 0.06 : 0.03),
                            in: RoundedRectangle(cornerRadius: 10)
                        )
                    }
                }

                if !store.steamAudit.internalCleanableFolders.isEmpty {
                    Divider()
                    Text("Внутренние кэши и логи Steam")
                        .font(.subheadline.weight(.semibold))
                    ForEach(store.steamAudit.internalCleanableFolders) { item in
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.title).font(.caption.weight(.semibold))
                                Text(item.verdictReason).font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(RUFormat.bytes(item.sizeBytes))
                                .font(.caption.weight(.bold).monospacedDigit())
                            Button("Очистить") {
                                store.deleteSubpaths([(item.url, item.sizeBytes)], summary: item.title, permanent: false)
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }
        }
    }

    private var hiddenHeavySection: some View {
        CardSurface {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("Скрытые системные папки (~/.cache, ~/.npm, iOS-бэкапы)", systemImage: "eye.slash.circle.fill")
                        .font(.headline)
                    Spacer()
                    Text("\(store.hiddenHeavyItems.count) папок")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if store.hiddenHeavyItems.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView().scaleEffect(0.7)
                        Text("Анализ скрытых папок...")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 10)
                } else {
                    ForEach(store.hiddenHeavyItems) { item in
                        let isExpanded = expandedPaths.contains(item.url.path)
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 10) {
                                Button {
                                    toggleExpand(item.url)
                                } label: {
                                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                        .font(.caption.weight(.bold))
                                        .frame(width: 18)
                                }
                                .buttonStyle(.plain)

                                FileIconView(path: item.url.path, size: 30)

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(item.title)
                                            .font(.subheadline.weight(.semibold))
                                        VerdictBadge(category: item.category, compact: true)
                                    }
                                    Text(item.verdictReason)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    FlowLayout(spacing: 4) {
                                        ForEach(item.tags) { TagPill(tag: $0) }
                                    }
                                }

                                Spacer()

                                Text(RUFormat.bytes(item.sizeBytes))
                                    .font(.system(size: 14, weight: .bold, design: .rounded).monospacedDigit())

                                HStack(spacing: 5) {
                                    Button { revealInFinder(item.url) } label: {
                                        Image(systemName: "folder")
                                    }
                                    .controlSize(.small)

                                    Button("В Корзину") {
                                        store.deleteSubpaths([(item.url, item.sizeBytes)], summary: "Скрытые данные: \(item.title)", permanent: false)
                                    }
                                    .controlSize(.small)
                                }
                            }

                            if isExpanded {
                                drillDownChildrenView(for: item.url, parentLabel: item.title)
                            }
                        }
                        .padding(10)
                        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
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
