import SwiftUI
import AppKit
import UniformTypeIdentifiers
import SharedCore

enum AppSortOption: String, CaseIterable, Identifiable {
    case sizeDesc = "По размеру"
    case newest = "Сначала новые"
    case unusedDesc = "Дольше не использовались"
    case category = "По категории"
    case name = "По имени"

    var id: String { rawValue }
}

enum AppQuickFilter: String, CaseIterable, Identifiable {
    case unusedThreshold = "Давно не открывались"
    case neverUsed = "0 запусков"
    case huge1GB = "Гиганты >1 ГБ"
    case intel = "Intel (Rosetta)"

    var id: String { rawValue }

    func label(unusedThresholdDays: Int) -> String {
        switch self {
        case .unusedThreshold: return "Неиспользуемые >\(unusedThresholdDays) дн."
        default: return rawValue
        }
    }
}

struct AppsListView: View {
    var store: ScannerStore
    let services: OnDemandServices

    @State private var searchText: String = ""
    @State private var selectedCategory: SafetyCategory? = nil
    @State private var activeQuickFilters: Set<AppQuickFilter> = []
    @State private var sortOption: AppSortOption = .sizeDesc
    @State private var isDropTargeted: Bool = false
    @State private var showRosettaAudit: Bool = false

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
        let threshold = store.settings.unusedAppDaysThreshold
        for qf in activeQuickFilters {
            switch qf {
            case .unusedThreshold:
                list = list.filter { ($0.unusedDays ?? 0) >= threshold }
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
        case .newest:
            return list.sorted {
                let l = $0.dateAdded ?? .distantPast
                let r = $1.dateAdded ?? .distantPast
                if l != r { return l > r }
                return $0.totalBytes > $1.totalBytes
            }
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
        let apps = filteredApps
        let largest = maxTotalBytes
        return VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Приложения Mac")
                            .font(.system(size: 24, weight: .bold))
                        Text("Показано \(apps.count) из \(store.apps.count) · Наглядная шкала: Приложение (синий) + Данные (фиолетовый) + Кэш (оранжевый)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        showRosettaAudit = true
                    } label: {
                        Label("Аудит Rosetta", systemImage: "cpu")
                    }
                    .disabled(store.apps.isEmpty)
                    .help("Read-only аудит Intel/Rosetta по приложениям, плагинам и демонам")
                    UpdateCheckButton(store: store, service: services.updates)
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

                    FlowLayout(spacing: 6) {
                        categoryPill(nil, title: "Все")
                        ForEach(SafetyCategory.allCases) { cat in
                            categoryPill(cat, title: cat.shortTitle)
                        }
                    }
                }

                FlowLayout(spacing: 6) {
                    ForEach(AppQuickFilter.allCases) { qf in
                        let on = activeQuickFilters.contains(qf)
                        Button {
                            if on { activeQuickFilters.remove(qf) } else { activeQuickFilters.insert(qf) }
                        } label: {
                            Text(qf.label(unusedThresholdDays: store.settings.unusedAppDaysThreshold))
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .foregroundStyle(on ? .white : .primary)
                                .background(on ? Color.accentColor : Color.secondary.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(18)

            Divider()

            if store.isLoadingSavedScan {
                ProgressView("Открываю последний скан...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !store.hasCompletedScan && store.apps.isEmpty {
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
                        ForEach(apps) { app in
                            AppRowCard(app: app, maxTotalBytes: largest, store: store)
                        }
                    }
                    .padding(18)
                }
            }
        }
        .sheet(isPresented: $showRosettaAudit) {
            RosettaAuditSheet(store: store)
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
            FileDrop.load(providers) { store.inspectDroppedURLs([$0]) }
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
}

/// Checks Sparkle feeds of installed apps. Nothing is requested until the button is pressed.
private struct UpdateCheckButton: View {
    var store: ScannerStore
    var service: UpdateService
    @State private var isOpen: Bool = false

    var body: some View {
        Button {
            isOpen = true
            if !service.isChecking && service.lastCheck == nil { service.check(apps: store.apps) }
        } label: {
            Label(service.updates.isEmpty ? "Обновления" : "Обновления: \(service.updates.count)", systemImage: "arrow.down.circle")
        }
        .disabled(store.apps.isEmpty)
        .help("Проверить, вышли ли новые версии программ")
        .popover(isPresented: $isOpen) { list }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Обновления программ").font(.headline)
                Spacer()
                Button("Проверить") { service.check(apps: store.apps) }
                    .controlSize(.small)
                    .disabled(service.isChecking)
            }
            Text("Проверяются программы с собственным каналом обновлений Sparkle. App Store и Homebrew обновляют свои программы сами. Для проверки приложение обращается к серверам разработчиков.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            if service.isChecking {
                ProgressView(value: Double(service.checkedCount), total: Double(max(1, service.totalCount))) {
                    Text("Проверено \(service.checkedCount) из \(service.totalCount)").font(.caption)
                }
            } else if service.updates.isEmpty && service.lastCheck != nil {
                EmptyNote(icon: "checkmark.circle", text: service.totalCount == 0 ? "Программ с каналом Sparkle не найдено." : "У проверенных программ установлены последние версии.")
            }
            ForEach(service.updates) { update in
                HStack(spacing: 10) {
                    FileIconView(path: update.appPath, size: 26)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(update.appName).font(.subheadline.weight(.medium))
                        Text("\(update.installed) → \(update.available)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Открыть") { NSWorkspace.shared.open(URL(fileURLWithPath: update.appPath)) }
                        .controlSize(.small)
                        .help("Обновление устанавливает сама программа")
                }
            }
            if service.failedCount > 0 && !service.isChecking {
                Text("Не ответили: \(service.failedCount)").font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .padding(14)
        .frame(width: 380)
    }
}

struct AppRowCard: View {
    let app: InstalledAppItem
    let maxTotalBytes: Int64
    var store: ScannerStore
    @State private var isHovering: Bool = false
    @State private var lockPulseTrigger: Int = 0
    @Environment(MotionPolicy.self) private var motionPolicy: MotionPolicy?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
                                lockPulseTrigger += 1
                                store.toggleUserProtection(for: app)
                            } label: {
                                Image(systemName: app.isUserLocked ? "lock.fill" : "lock.open")
                                    .foregroundStyle(app.isUserLocked ? .blue : .secondary)
                                    .phaseAnimator([false, true], trigger: lockPulseTrigger) { content, active in
                                        let animate = motionPolicy?.allowsMicroMotion(reduceMotion: reduceMotion) ?? !reduceMotion
                                        content
                                            .scaleEffect(active && animate ? 1.18 : 1.0)
                                            .rotationEffect(.degrees(active && animate ? (app.isUserLocked ? -6 : 6) : 0))
                                    } animation: { active in
                                        active ? .easeOut(duration: 0.085) : .spring(duration: 0.14, bounce: 0.18)
                                    }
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
