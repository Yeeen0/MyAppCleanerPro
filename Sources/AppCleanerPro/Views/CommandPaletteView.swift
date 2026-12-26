import SwiftUI
import SharedCore

/// ⌘K: one field that finds sections, applications, hidden data and actions.
struct CommandPaletteView: View {
    @Bindable var store: ScannerStore
    var battery: BatteryService
    var memory: MemoryService

    @State private var query: String = ""
    @State private var selection: Int = 0
    @State private var appeared: Bool = false
    @FocusState private var isFocused: Bool
    @Environment(MotionPolicy.self) private var motionPolicy: MotionPolicy?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Entry: Identifiable {
        let id: String
        let title: String
        let detail: String
        let icon: String
        let keywords: String
        let run: @MainActor () -> Void
    }

    var body: some View {
        let results = matches
        let allowsMotion = motionPolicy?.allowsMicroMotion(reduceMotion: reduceMotion) ?? !reduceMotion
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Раздел, приложение или действие", text: $query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($isFocused)
                    .onSubmit { run(results) }
            }
            .padding(14)
            Divider()
            if results.isEmpty {
                Text("Ничего не найдено")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(results.enumerated()), id: \.element.id) { index, entry in
                                row(entry, isSelected: index == selection)
                                    .id(entry.id)
                                    .onTapGesture { perform(entry) }
                            }
                        }
                        .padding(8)
                    }
                    .frame(maxHeight: 340)
                    .onChange(of: selection) { _, index in
                        if results.indices.contains(index) { proxy.scrollTo(results[index].id) }
                    }
                }
            }
        }
        .frame(width: 560)
        .opacity(appeared || !allowsMotion ? 1 : 0)
        .scaleEffect(appeared || !allowsMotion ? 1 : 0.98)
        .onAppear {
            isFocused = true
            if allowsMotion {
                withAnimation(.easeOut(duration: 0.125)) { appeared = true }
            } else {
                appeared = true
            }
        }
        .onChange(of: query) { _, _ in selection = 0 }
        .onKeyPress(.downArrow) { move(1, count: results.count) }
        .onKeyPress(.upArrow) { move(-1, count: results.count) }
        .onExitCommand { store.isPaletteOpen = false }
    }

    private func row(_ entry: Entry, isSelected: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: entry.icon)
                .frame(width: 22)
                .foregroundStyle(isSelected ? Color.white : Color.accentColor)
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.title).lineLimit(1)
                Text(entry.detail)
                    .font(.caption)
                    .foregroundStyle(isSelected ? Color.white.opacity(0.8) : Color.secondary)
                    .lineLimit(1)
            }
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .foregroundStyle(isSelected ? Color.white : Color.primary)
        .background(isSelected ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 7))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    private func move(_ step: Int, count: Int) -> KeyPress.Result {
        guard count > 0 else { return .ignored }
        selection = min(count - 1, max(0, selection + step))
        return .handled
    }

    private func run(_ results: [Entry]) {
        guard results.indices.contains(selection) else { return }
        perform(results[selection])
    }

    private func perform(_ entry: Entry) {
        store.isPaletteOpen = false
        entry.run()
    }

    // MARK: - Entries

    private var matches: [Entry] {
        let fixed = sections + actions
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return fixed }
        let found = (fixed + applications + games + hiddenData).compactMap { entry -> (Entry, Int)? in
            guard let score = FuzzyMatcher.score(query: query, in: entry.title + " " + entry.keywords) else { return nil }
            return (entry, score)
        }
        return found.sorted { $0.1 > $1.1 }.prefix(40).map(\.0)
    }

    private func section(_ destination: SidebarDestination, _ title: String, _ icon: String, _ keywords: String) -> Entry {
        Entry(id: "go:" + destination.id, title: title, detail: "Раздел", icon: icon, keywords: keywords) {
            store.selectedDestination = destination
        }
    }

    private var sections: [Entry] {
        [
            section(.dashboard, "Обзор", "gauge.with.dots.needle.67percent", "главная dashboard"),
            section(.apps, "Приложения", "square.grid.2x2.fill", "программы apps удалить rosetta"),
            section(.deepFiles(.installers), "Файлы и мусор", "sparkles.rectangle.stack.fill", "установщики кэши остатки дубликаты гиганты плагины"),
            section(.hiddenAndSteam, "Игры и скрытое", "eye.slash.circle.fill", "steam игры games кэш hidden"),
            section(.diskExplorer, "Карта диска", "square.grid.3x3.topleft.filled", "disk treemap sunburst кольца место"),
            section(.devStorage, "Dev и ИИ-модели", "hammer.fill", "xcode docker npm ollama huggingface"),
            section(.freeSpace, "Снимки и iCloud", "clock.arrow.circlepath", "time machine облако icloud"),
            section(.memory, "Память и обслуживание", "memorychip.fill", "ram swap dns процессы"),
            section(.startupAudit, "Кто запускается сам", "shield.lefthalf.filled", "автозапуск launchagents подпись безопасность"),
            section(.absoluteDeleter, "Абсолютный удалильщик", "flame.circle.fill", "навсегда force"),
            section(.battery, "Батарея и лимит", "battery.75", "зарядка charge limit magsafe"),
            section(.settings, "Настройки и защита", "gearshape.fill", "settings finder smartdelete")
        ]
    }

    private func action(_ id: String, _ title: String, _ detail: String, _ icon: String, _ run: @escaping @MainActor () -> Void) -> Entry {
        Entry(id: "do:" + id, title: title, detail: detail, icon: icon, keywords: detail, run: run)
    }

    private var actions: [Entry] {
        var list = [
            action("scan", "Начать полное сканирование", "⌘R", "magnifyingglass.circle") { store.startFullScan() },
            action("hidden", store.finderShowsHiddenFiles ? "Скрыть системные файлы в Finder" : "Показать скрытые файлы в Finder", "Finder", "eye") {
                store.toggleFinderHiddenFiles()
            },
            action("dns", "Сбросить DNS-кэш", "Нужен пароль администратора", "network") {
                store.selectedDestination = .memory
                memory.flushDNS()
            },
            action("trash", "Проверить Корзину на хвосты программ", "SmartDelete", "trash.circle") { store.checkTrashNow() }
        ]
        if store.canUndo {
            list.append(action("undo", "Отменить последнее удаление", "⌘Z", "arrow.uturn.backward") { store.undoLastDeletion() })
        }
        if battery.snapshot != nil && battery.canControlBattery {
            let isOn = battery.config.topUpOnce
            list.append(action("topup", isOn ? "Отменить дозарядку до 100%" : "Дозарядить до 100% один раз", "Батарея", "bolt.badge.a") {
                battery.updateConfig { $0.topUpOnce = !isOn }
            })
        }
        return list
    }

    private var applications: [Entry] {
        store.apps.map { app in
            Entry(id: "app:" + app.id, title: app.name, detail: "Приложение · \(RUFormat.bytes(app.totalBytes))", icon: "app.fill", keywords: app.bundleID) {
                store.inspectedApp = app
            }
        }
    }

    private var games: [Entry] {
        store.localGames.map { game in
            Entry(
                id: "game:" + game.id, title: game.name,
                detail: "\(game.source) · \(RUFormat.bytes(game.sizeBytes))",
                icon: "gamecontroller.fill", keywords: "игры game \(game.source) \(game.relatedAppName ?? "")"
            ) {
                store.selectedDestination = .hiddenAndSteam
            }
        }
    }

    private var hiddenData: [Entry] {
        store.appInternalAudits.map { group in
            Entry(
                id: "audit:" + group.id, title: "\(group.appName): внутренние данные",
                detail: "Можно очистить \(RUFormat.bytes(group.safeToDeleteBytes))", icon: "externaldrive.fill", keywords: "кэш"
            ) {
                store.focusedInternalAppName = group.appName
                store.selectedDestination = .hiddenAndSteam
            }
        }
    }
}
