import SwiftUI
import AppKit
import UniformTypeIdentifiers
import SharedCore

struct SettingsView: View {
    @Bindable var store: ScannerStore
    @State private var finderExtEnabled: Bool = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Настройки и Защита")
                        .font(.system(size: 28, weight: .bold))
                    Text("Функции SmartDelete, кнопка в Finder, пользовательский список защиты и правила очистки.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                finderToolbarCard
                smartDeleteCard
                protectionCard
                userProtectedListCard
            }
            .padding(20)
        }
        .onAppear { refreshFinderExtStatus() }
    }

    private var finderToolbarCard: some View {
        CardSurface {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    Image(systemName: "eye.circle.fill")
                        .font(.title)
                        .foregroundStyle(finderExtEnabled ? .blue : .secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            Text("Кнопка «Глаз» в панели инструментов Finder")
                                .font(.headline)
                            Text(finderExtEnabled ? "ВКЛЮЧЕНА" : "НЕ АКТИВНА")
                                .font(.system(size: 10, weight: .bold))
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .foregroundStyle(finderExtEnabled ? .green : .orange)
                                .background((finderExtEnabled ? Color.green : Color.orange).opacity(0.14), in: Capsule())
                        }
                        Text("Добавляет иконку глаза прямо в верхнюю панель Finder для мгновенного показа/скрытия файлов, а также контекстное меню «Удалить полностью».")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                HStack(spacing: 10) {
                    Button {
                        enableFinderExtension()
                    } label: {
                        Label("Включить кнопку в Finder", systemImage: "eye.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    Button("Открыть настройки расширений") {
                        if let u = URL(string: "x-apple.systempreferences:com.apple.ExtensionsPreferences") {
                            NSWorkspace.shared.open(u)
                        }
                    }
                    .controlSize(.small)

                    Spacer()

                    Button {
                        store.toggleFinderHiddenFiles()
                    } label: {
                        Text(store.finderShowsHiddenFiles ? "Спрятать скрытые сейчас" : "Показать скрытые сейчас")
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    private func refreshFinderExtStatus() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
        p.arguments = ["-m", "-p", "com.apple.FinderSync"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return }
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        p.waitUntilExit()
        finderExtEnabled = out.split(separator: "\n").contains { line in
            line.contains("com.appcleanerpro.app.FinderSync") && line.trimmingCharacters(in: .whitespaces).hasPrefix("+")
        }
    }

    private func enableFinderExtension() {
        let appexPath = Bundle.main.bundleURL.appendingPathComponent("Contents/PlugIns/AppCleanerFinderSync.appex").path
        let p1 = Process()
        p1.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
        p1.arguments = ["-a", appexPath]
        p1.standardOutput = FileHandle.nullDevice
        p1.standardError = FileHandle.nullDevice
        try? p1.run(); p1.waitUntilExit()

        let p2 = Process()
        p2.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
        p2.arguments = ["-e", "use", "-i", "com.appcleanerpro.app.FinderSync"]
        p2.standardOutput = FileHandle.nullDevice
        p2.standardError = FileHandle.nullDevice
        try? p2.run(); p2.waitUntilExit()

        let p3 = Process()
        p3.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        p3.arguments = ["Finder"]
        p3.standardOutput = FileHandle.nullDevice
        p3.standardError = FileHandle.nullDevice
        try? p3.run(); p3.waitUntilExit()

        refreshFinderExtStatus()
        store.showToast("Расширение Finder подключено! Нажмите правой кнопкой на панель Finder → «Настроить панель инструментов».")
    }

    private var smartDeleteCard: some View {
        CardSurface {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: store.smartDeleteActive ? "trash.slash.circle.fill" : "trash.circle")
                        .font(.title)
                        .foregroundStyle(store.smartDeleteActive ? .green : .secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text("Умное удаление (SmartDelete)")
                                .font(.headline)
                            Text(store.smartDeleteActive ? "АКТИВЕН" : "ВЫКЛЮЧЕН")
                                .font(.system(size: 10, weight: .bold))
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .foregroundStyle(store.smartDeleteActive ? .green : .secondary)
                                .background((store.smartDeleteActive ? Color.green : Color.secondary).opacity(0.14), in: Capsule())
                        }
                        Text("Следит за папкой Корзина (~/.Trash) через FSEventStream. Когда вы перетаскиваете любое приложение в Корзину из Finder, AppCleaner Pro автоматически находит все его оставшиеся хвосты (Application Support, кэши, чеки, автозапуск) и предлагает убрать их одним кликом.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { store.settings.smartDeleteEnabled },
                        set: { val in store.updateSettings { $0.smartDeleteEnabled = val } }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }

                Divider()

                HStack {
                    Button {
                        store.checkTrashNow()
                    } label: {
                        Label("Проверить Корзину сейчас", systemImage: "magnifyingglass")
                    }
                    Spacer()
                    Text("Наблюдение: ~/.Trash")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    private var protectionCard: some View {
        CardSurface {
            VStack(alignment: .leading, spacing: 12) {
                Label("Правила защиты и удобства", systemImage: "lock.shield.fill")
                    .font(.headline)
                    .foregroundStyle(.blue)

                Toggle("Защищать встроенные приложения macOS (System / com.apple.*)", isOn: Binding(
                    get: { store.settings.protectAppleApps },
                    set: { val in store.updateSettings { $0.protectAppleApps = val } }
                ))

                Toggle("Защищать запущенные приложения от случайного удаления", isOn: Binding(
                    get: { store.settings.protectRunningApps },
                    set: { val in store.updateSettings { $0.protectRunningApps = val } }
                ))

                Toggle("Показывать защищённые приложения в общем списке", isOn: Binding(
                    get: { store.settings.showProtectedApps },
                    set: { val in store.updateSettings { $0.showProtectedApps = val } }
                ))

                Toggle("Звуковые эффекты при удалении и восстановлении (⌘Z)", isOn: Binding(
                    get: { store.settings.playSounds },
                    set: { val in store.updateSettings { $0.playSounds = val } }
                ))

                Toggle("Показывать скрытые файлы (.cache, .npm и др.) в Finder", isOn: Binding(
                    get: { store.finderShowsHiddenFiles },
                    set: { _ in store.toggleFinderHiddenFiles() }
                ))

                Divider()

                HStack {
                    Text("Считать приложение устаревшим, если не открывалось:")
                        .font(.subheadline)
                    Spacer()
                    Picker("", selection: Binding(
                        get: { store.settings.unusedAppDaysThreshold },
                        set: { val in store.updateSettings { $0.unusedAppDaysThreshold = val } }
                    )) {
                        Text("30 дней").tag(30)
                        Text("60 дней").tag(60)
                        Text("90 дней").tag(90)
                        Text("180 дней").tag(180)
                    }
                    .frame(width: 140)
                }

                HStack {
                    Text("Правило автовыбора при удалении дубликатов:")
                        .font(.subheadline)
                    Spacer()
                    Picker("", selection: Binding(
                        get: { store.settings.duplicateKeepRule },
                        set: { val in store.updateSettings { $0.duplicateKeepRule = val } }
                    )) {
                        ForEach(DuplicateKeepRule.allCases) { rule in
                            Text(rule.title).tag(rule)
                        }
                    }
                    .frame(width: 260)
                }

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Сохранённый скан")
                            .font(.subheadline.weight(.medium))
                        Text(store.lastScanDate.map {
                            "Последний скан: \(RUFormat.relativeTimestamp($0)) · всего в истории: \(store.scanHistory.count)"
                        } ?? "Сохранённого скана пока нет.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Очистить кэш скана") {
                        store.clearSavedScan()
                    }
                    .controlSize(.small)
                    .disabled(store.lastScanDate == nil)
                }

                Divider()

                HStack(spacing: 8) {
                    Image(systemName: "hand.raised.shield.fill").foregroundStyle(.green)
                    Text("100% локально: AppCleaner Pro работает полностью на вашем Mac — без телеметрии, без аналитики, без рекламы и без подписок.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var userProtectedListCard: some View {
        CardSurface {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Ваш список защищённых приложений")
                            .font(.headline)
                        Text("Эти приложения всегда будут помечены замком 🔒 и защищены от удаления.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        pickAppToProtect()
                    } label: {
                        Label("Добавить приложение...", systemImage: "plus")
                    }
                }

                if store.settings.userProtectedPaths.isEmpty {
                    HStack {
                        Image(systemName: "lock.open").foregroundStyle(.tertiary)
                        Text("Список пока пуст. Нажмите на замок 🔒 на любой карточке приложения или добавьте его здесь.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 8)
                } else {
                    VStack(spacing: 6) {
                        ForEach(store.settings.userProtectedPaths, id: \.self) { path in
                            let url = URL(fileURLWithPath: path)
                            HStack(spacing: 10) {
                                FileIconView(path: path, size: 28)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(url.deletingPathExtension().lastPathComponent)
                                        .font(.subheadline.weight(.medium))
                                    Text(path)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer()
                                Button {
                                    store.removeUserProtectedPath(path)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help("Убрать из защиты")
                            }
                            .padding(8)
                            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
            }
        }
    }

    private func pickAppToProtect() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        if panel.runModal() == .OK, let url = panel.url {
            store.addUserProtectedApp(url: url)
        }
    }
}
