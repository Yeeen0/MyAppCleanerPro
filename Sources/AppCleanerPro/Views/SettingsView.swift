import SwiftUI
import AppKit
import UniformTypeIdentifiers
import ServiceManagement
import SharedCore

struct SettingsView: View {
    @Bindable var store: ScannerStore
    var battery: BatteryService
    @State private var finderExtEnabled: Bool = false
    @State private var isEnablingExtension: Bool = false
    @State private var launchAtLogin: Bool = (SMAppService.mainApp.status == .enabled)
    @State private var loginNeedsApproval: Bool = (SMAppService.mainApp.status == .requiresApproval)
    @State private var showPrivacyCenter: Bool = false
    @State private var isCheckingSelfUpdate: Bool = false
    @State private var selfUpdateResult: SelfUpdateCheckResult?
    @State private var showUninstallConfirm: Bool = false
    @State private var isUninstallingSelf: Bool = false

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
                loginAndWatcherCard
                smartDeleteCard
                protectionCard
                privacyCenterCard
                updatesAndUninstallCard
                userProtectedListCard
            }
            .padding(20)
        }
        .sheet(isPresented: $showPrivacyCenter) {
            PrivacyCenterSheet(store: store, finderExtEnabled: finderExtEnabled)
        }
        .alert("Удалить все служебные данные AppCleaner Pro?", isPresented: $showUninstallConfirm) {
            Button("Отмена", role: .cancel) {}
            Button("Очистить и показать .app в Finder", role: .destructive) {
                uninstallAppCleanerProCompletely()
            }
        } message: {
            Text("Будут отключены автозапуск (Login Item) и кнопка в Finder, удалён фоновый сервис батареи (если установлен, с возвратом штатной зарядки) и очищена папка ~/Library/Application Support/AppCleanerPro. После этого откроется Finder с AppCleaner Pro.app — останется только перенести его в Корзину.")
        }
        .onAppear {
            store.hasFullDiskAccess = CleanupService.hasFullDiskAccess()
            refreshFinderExtStatus()
            refreshLoginItemStatus()
        }
    }

    private var loginAndWatcherCard: some View {
        CardSurface {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Image(systemName: "bolt.badge.clock.fill")
                        .font(.title)
                        .foregroundStyle(store.smartWatchActive ? .green : .secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            Text("Автозапуск и умное обновление")
                                .font(.headline)
                            Text(store.smartWatchActive ? "АКТИВЕН" : "ВЫКЛЮЧЕН")
                                .font(.system(size: 10, weight: .bold))
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .foregroundStyle(store.smartWatchActive ? .green : .secondary)
                                .background((store.smartWatchActive ? Color.green : Color.secondary).opacity(0.14), in: Capsule())
                        }
                        Text("Событийное наблюдение почти не тратит батарею и CPU — вместо постоянного скана 24/7.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                Toggle("Запускать AppCleaner Pro при входе в macOS (Login Item)", isOn: Binding(
                    get: { launchAtLogin },
                    set: { setLaunchAtLogin($0) }
                ))

                if loginNeedsApproval {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text("Требуется подтверждение в Системных настройках («Объекты входа»).")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Открыть объекты входа") {
                            SystemSettings.openLoginItems()
                        }
                        .controlSize(.small)
                    }
                }

                Toggle("Следить за появлением новых программ и игр (FSEvents)", isOn: Binding(
                    get: { store.settings.smartWatchEnabled },
                    set: { val in store.updateSettings { $0.smartWatchEnabled = val } }
                ))

                Toggle("Тихое авто-обновление скана, если кэшу > 12 ч (не в режиме энергосбережения)", isOn: Binding(
                    get: { store.settings.autoRescanWhenStale },
                    set: { val in store.updateSettings { $0.autoRescanWhenStale = val } }
                ))
            }
        }
    }

    private func refreshLoginItemStatus() {
        let status = SMAppService.mainApp.status
        launchAtLogin = (status == .enabled)
        loginNeedsApproval = (status == .requiresApproval)
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            refreshLoginItemStatus()
            if loginNeedsApproval {
                store.showToast("Подтвердите автозапуск в Системных настройках → Объекты входа")
            } else {
                store.showToast(enabled ? "Автозапуск при входе включён" : "Автозапуск при входе выключен")
            }
        } catch {
            refreshLoginItemStatus()
            store.showToast("Не удалось изменить автозапуск: \(error.localizedDescription)")
        }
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
                    .disabled(isEnablingExtension)

                    Button("Открыть настройки расширений") {
                        SystemSettings.openExtensions()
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
        Task {
            finderExtEnabled = await Task.detached(priority: .userInitiated) { FinderExtension.isEnabled() }.value
        }
    }

    private func enableFinderExtension() {
        isEnablingExtension = true
        Task {
            let isEnabled = await Task.detached(priority: .userInitiated) { FinderExtension.enable() }.value
            isEnablingExtension = false
            finderExtEnabled = isEnabled
            store.showToast(isEnabled
                ? "Расширение подключено. Щёлкните правой кнопкой по панели Finder и выберите «Настроить панель инструментов»."
                : "macOS не включила расширение. Включите его в Настройках, раздел «Расширения».")
        }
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

                HStack(spacing: 10) {
                    Text("Полный доступ к диску (FDA):")
                        .font(.subheadline)
                    Text(store.hasFullDiskAccess ? "ВЫДАН" : "НЕ ВЫДАН")
                        .font(.system(size: 10, weight: .bold))
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .foregroundStyle(store.hasFullDiskAccess ? .green : .orange)
                        .background((store.hasFullDiskAccess ? Color.green : Color.orange).opacity(0.14), in: Capsule())
                    Spacer()
                    Button("Открыть «Доступ к диску»") {
                        SystemSettings.openFullDiskAccess()
                    }
                    .controlSize(.small)
                }

                Divider()

                Toggle("Защищать запущенные приложения от случайного удаления", isOn: Binding(
                    get: { store.settings.protectRunningApps },
                    set: { val in store.updateSettings { $0.protectRunningApps = val } }
                ))

                Toggle("Показывать защищённые приложения в общем списке", isOn: Binding(
                    get: { store.settings.showProtectedApps },
                    set: { val in store.updateSettings { $0.showProtectedApps = val } }
                ))

                Toggle("Звуковые эффекты (Acoustic Identity v4)", isOn: Binding(
                    get: { store.settings.playSounds },
                    set: { val in
                        store.updateSettings { $0.playSounds = val }
                        if !val { SoundEngine.shared.stopAll() }
                    }
                ))

                if store.settings.playSounds {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 10) {
                            Text("Набор сигналов:")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Picker("", selection: Binding(
                                get: { store.settings.soundDetail },
                                set: { val in
                                    store.updateSettings { $0.soundDetail = val }
                                    SoundEngine.shared.cancelPending()
                                }
                            )) {
                                ForEach(SoundDetailLevel.allCases) { level in
                                    Text(level.title).tag(level)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 240)
                            Button("Прослушать") {
                                SoundEngine.shared.trigger(.scan, operationID: UUID().uuidString, settings: store.settings, forceAllowInPreview: true)
                            }
                            .controlSize(.small)
                            Spacer()
                        }
                        Text("Звук автоматически молчит при системном mute и на внешних DAC/HDMI с фиксированной громкостью без статуса mute в CoreAudio.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.leading, 20)
                }

                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    Text("Иконка в Dock (во время работы)")
                        .font(.subheadline.weight(.medium))
                    HStack(spacing: 12) {
                        ForEach(AppIconChoice.allCases) { choice in
                            let selected = store.settings.appIconChoice == choice
                            Button {
                                store.updateSettings { $0.appIconChoice = choice }
                                ArtworkLoader.shared.applyAppIcon(choice: choice)
                            } label: {
                                VStack(spacing: 6) {
                                    AppArtworkView(
                                        id: ArtworkLoader.shared.iconResourceName(for: choice),
                                        fallbackSymbol: "app.fill",
                                        size: 48,
                                        enableHoverTilt: true
                                    )
                                    Text(choice.title)
                                        .font(.caption2.weight(selected ? .semibold : .regular))
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(selected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.03))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.08), lineWidth: selected ? 1.5 : 0.8)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                        Spacer()
                    }
                }

                Toggle("Показывать скрытые файлы (.cache, .npm и др.) в Finder", isOn: Binding(
                    get: { store.finderShowsHiddenFiles },
                    set: { _ in store.toggleFinderHiddenFiles() }
                ))

                Toggle("Разрешать любые внешние URL appcleanerpro://battery (включая Быстрые команды) без подтверждения", isOn: Binding(
                    get: { store.settings.allowUnconfirmedBatteryURLs },
                    set: { val in store.updateSettings { $0.allowUnconfirmedBatteryURLs = val } }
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
                    Text("AppCleaner Pro \(AppVersion.current) работает на вашем Mac: без телеметрии, аналитики и рекламы. В интернет обращается только проверка обновлений программ, и только когда вы её запускаете.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var privacyCenterCard: some View {
        CardSurface {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    Image(systemName: "hand.raised.shield.fill")
                        .font(.title)
                        .foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            Text("Privacy Center и диагностика для GitHub")
                                .font(.headline)
                            Text("0 ТЕЛЕМЕТРИИ")
                                .font(.system(size: 10, weight: .bold))
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .foregroundStyle(.green)
                                .background(Color.green.opacity(0.14), in: Capsule())
                        }
                        Text("Сформируйте обезличенный отчёт (только белый список технических полей, без путей, имён файлов и логов) с локальным предпросмотром перед публикацией на GitHub Issues.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                HStack(spacing: 10) {
                    Button {
                        showPrivacyCenter = true
                    } label: {
                        Label("Предпросмотр отчёта…", systemImage: "doc.text.magnifyingglass")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    Button {
                        if let url = DiagnosticReport.gitHubIssueURL(template: .smcHardwareReport) {
                            NSWorkspace.shared.open(url)
                        }
                    } label: {
                        Label("Форма совместимости AppleSMC", systemImage: "arrow.up.right.square")
                    }
                    .controlSize(.small)
                    Spacer()
                }
            }
        }
    }

    private var updatesAndUninstallCard: some View {
        CardSurface {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                        .font(.title)
                        .foregroundStyle(.blue)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Обновления и полное удаление AppCleaner Pro")
                            .font(.headline)
                        Text("Текущая версия: \(AppVersion.current) (протокол сервиса v\(AppVersion.daemonProtocolVersion)). Автоматическая загрузка и установка не выполняются.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                Text("Проверка обновлений выполняется строго вручную по кнопке ниже (0 фоновых сетевых запросов). Автоматическая загрузка и установка не выполняются.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    Button {
                        checkSelfUpdateNow()
                    } label: {
                        Label(isCheckingSelfUpdate ? "Проверяю GitHub…" : "Проверить обновления сейчас", systemImage: "arrow.down.circle")
                    }
                    .controlSize(.small)
                    .disabled(isCheckingSelfUpdate)

                    if case .updateAvailable(let info) = selfUpdateResult {
                        Button("Открыть \(info.tagName) на GitHub") {
                            NSWorkspace.shared.open(info.htmlURL)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    Spacer()
                }

                if let result = selfUpdateResult {
                    switch result {
                    case .upToDate(let current):
                        Label("Установлена актуальная версия \(current).", systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                    case .updateAvailable(let info):
                        Label("Доступна новая версия \(info.tagName) (у вас \(AppVersion.current)). Скачайте DMG и проверьте SHA256SUMS.txt.", systemImage: "sparkles")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.blue)
                    case .failed(let msg):
                        Label(msg, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }

                Divider()

                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Удалить AppCleaner Pro полностью")
                            .font(.subheadline.weight(.semibold))
                        Text("Остановит сервис батареи, отключит расширение Finder и Login Item, удалит кэш и откроет .app в Finder.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(role: .destructive) {
                        showUninstallConfirm = true
                    } label: {
                        Label(isUninstallingSelf ? "Очищаю…" : "Удалить полностью…", systemImage: "trash")
                    }
                    .controlSize(.small)
                    .disabled(isUninstallingSelf)
                }
            }
        }
    }

    private func checkSelfUpdateNow() {
        isCheckingSelfUpdate = true
        Task {
            let res = await SelfUpdateChecker.checkLatest(currentVersion: AppVersion.current)
            isCheckingSelfUpdate = false
            selfUpdateResult = res
        }
    }

    private func uninstallAppCleanerProCompletely() {
        // #03: Strictly sequential async uninstall — NEVER delete local data, Undo, Login Item, or FinderSync
        // if an operation is busy or the user cancels/fails administrator daemon removal!
        guard !isUninstallingSelf else { return }
        guard !store.isScanning && !store.isDeleting && !battery.isWorking else {
            store.showToast("Дождитесь завершения активного сканирования, удаления или операции с батареей.")
            return
        }
        isUninstallingSelf = true
        let hasQuarantine = !store.quarantineBatches.isEmpty
        let appBundleURL = Bundle.main.bundleURL
        let supportDir = AppPaths.userSupportDir

        Task { @MainActor in
            defer { isUninstallingSelf = false }

            // Step 1: Remove root battery daemon FIRST and await verified result.
            if battery.daemonInstalled {
                do {
                    try await battery.uninstallDaemonAsync()
                } catch {
                    // User cancelled admin prompt or bootout/removal failed -> leave ALL local data & integrations untouched!
                    store.showToast(error.localizedDescription)
                    return
                }
            }

            // Step 2: Unregister Login Item & verify.
            var stepWarnings: [String] = []
            do {
                if SMAppService.mainApp.status == .enabled || SMAppService.mainApp.status == .requiresApproval {
                    try await SMAppService.mainApp.unregister()
                }
            } catch {
                stepWarnings.append("Login Item: \(error.localizedDescription)")
            }
            refreshLoginItemStatus()

            // Step 3: Disable FinderSync extension and delete local user support directory (reporting errors honestly).
            let (finderDisabled, removeError) = await Task.detached(priority: .userInitiated) { () -> (Bool, String?) in
                let disabledOK = FinderExtension.disable()
                var errMsg: String? = nil
                if FileManager.default.fileExists(atPath: supportDir.path) {
                    do {
                        try FileManager.default.removeItem(at: supportDir)
                    } catch {
                        errMsg = error.localizedDescription
                    }
                }
                return (disabledOK, errMsg)
            }.value

            finderExtEnabled = !finderDisabled
            if !finderDisabled {
                stepWarnings.append("Расширение Finder отключите вручную в Настройках macOS")
            }
            if let removeError {
                stepWarnings.append("Не удалось удалить \(supportDir.lastPathComponent): \(removeError)")
            } else {
                store.clearSavedScan()
                store.clearStorageTimeline()
            }

            let quarantineNote = hasQuarantine
                ? " Приватный root-карантин в /Library/Application Support/AppCleanerPro/Quarantine сохранён."
                : ""
            if stepWarnings.isEmpty {
                store.showToast("Служебные данные удалены.\(quarantineNote) Перенесите AppCleaner Pro.app в Корзину.")
            } else {
                store.showToast("Выполнено частично (\(stepWarnings.joined(separator: "; "))).\(quarantineNote)")
            }
            NSWorkspace.shared.activateFileViewerSelecting([appBundleURL])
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

/// Registration of the Finder button. `pluginkit` answers slowly, so it never runs on the main thread.
private enum FinderExtension {
    static let identifier = "com.appcleanerpro.app.FinderSync"

    static func isEnabled() -> Bool {
        let list = ProcessRunner.run("/usr/bin/pluginkit", ["-m", "-p", "com.apple.FinderSync"], timeout: 8, captureOutput: true)
        return list.stdout.split(whereSeparator: \.isNewline).contains { line in
            line.contains(identifier) && line.trimmingCharacters(in: .whitespaces).hasPrefix("+")
        }
    }

    /// Right after the app was replaced, LaunchServices needs a moment to notice the extension.
    static func enable() -> Bool {
        let path = Bundle.main.bundleURL.appendingPathComponent("Contents/PlugIns/AppCleanerFinderSync.appex").path
        ProcessRunner.run("/usr/bin/pluginkit", ["-a", path], timeout: 10)
        for attempt in 0..<5 {
            if attempt > 0 { Thread.sleep(forTimeInterval: 1) }
            ProcessRunner.run("/usr/bin/pluginkit", ["-e", "use", "-i", identifier], timeout: 10)
            if isEnabled() {
                ProcessRunner.run("/usr/bin/killall", ["Finder"], timeout: 5)
                return true
            }
        }
        return false
    }

    @discardableResult
    static func disable() -> Bool {
        let res = ProcessRunner.run("/usr/bin/pluginkit", ["-e", "ignore", "-i", identifier], timeout: 10)
        return res.succeeded && !isEnabled()
    }
}
