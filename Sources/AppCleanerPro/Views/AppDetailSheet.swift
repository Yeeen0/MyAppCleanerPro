import SwiftUI
import SharedCore

struct AppDetailSheet: View {
    @State var app: InstalledAppItem
    var store: ScannerStore
    let services: OnDemandServices
    @Environment(\.dismiss) private var dismiss

    @State private var showConfirmShred: Bool = false
    @State private var showConfirmReset: Bool = false
    @State private var folders = FolderChildrenModel()
    @State private var intelBytes: Int64 = 0

    private var selectedFiles: [RelatedFileItem] {
        app.relatedFiles.filter { $0.isSelected && !VerdictEngine.isHardCriticalPath($0.url.path) }
    }

    private var selectedBytes: Int64 {
        selectedFiles.reduce(0) { $0 + $1.sizeBytes }
    }

    private var selectedUserDataFiles: [RelatedFileItem] {
        selectedFiles.filter { $0.kind == .appSupport || $0.kind == .container || $0.kind == .groupContainer }
    }

    private var selectedUserDataBytes: Int64 {
        selectedUserDataFiles.reduce(0) { $0 + $1.sizeBytes }
    }

    private var isSteamApp: Bool {
        app.bundleID.lowercased() == "com.valvesoftware.steam" || app.name.lowercased() == "steam"
    }

    private var groupedKinds: [(String, [Int])] {
        let order = ["Само приложение", "Данные и настройки", "Кэши и логи", "Автозапуск"]
        var groups: [String: [Int]] = [:]
        for idx in app.relatedFiles.indices {
            let g = app.relatedFiles[idx].kind.groupTitle
            groups[g, default: []].append(idx)
        }
        return order.compactMap { title in
            guard let indices = groups[title], !indices.isEmpty else { return nil }
            return (title, indices)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                FileIconView(path: app.url.path, size: 54)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(app.name).font(.title2.weight(.bold))
                        VerdictBadge(category: app.category)
                    }
                    Text("\(app.bundleID.isEmpty ? "Без bundle ID" : app.bundleID) · v\(app.version) · \(app.architecture.rawValue)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(app.verdictReason)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            if isSteamApp && !store.steamAudit.games.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "gamecontroller.fill").foregroundStyle(.indigo).font(.title3)
                    VStack(alignment: .leading, spacing: 2) {
                        let otherBytes = store.steamAudit.otherAccountGamesBytes
                        Text(otherBytes > 0
                             ? "Найдены игры Steam с ДРУГОГО аккаунта на \(RUFormat.bytes(otherBytes))!"
                             : "Внутри Steam найдено \(store.steamAudit.games.count) игр на \(RUFormat.bytes(store.steamAudit.totalGamesBytes))")
                            .font(.caption.weight(.bold))
                        Text("Вы можете удалить отдельную игру (или раскрыть папку Steam ниже ▾), НЕ удаляя сам Steam.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Показать игры Steam") {
                        dismiss()
                        store.selectedDestination = .hiddenAndSteam
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.indigo)
                    .controlSize(.small)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.indigo.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            } else if let audit = store.internalAudit(for: app), (audit.safeToDeleteBytes > 0 || audit.reviewBytes > 0) {
                HStack(spacing: 10) {
                    Image(systemName: "externaldrive.badge.checkmark").foregroundStyle(.green).font(.title3)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Найдены скрытые внутренние данные: безопасно \(RUFormat.bytes(audit.safeToDeleteBytes)) · проверить \(RUFormat.bytes(audit.reviewBytes))")
                            .font(.caption.weight(.bold))
                        Text("Вы можете очистить только безопасные кэши и модели, НЕ удаляя само приложение и ваши данные.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if audit.safeToDeleteBytes > 0 {
                        Button("Почистить безопасное") {
                            store.cleanSafeInternalData(for: audit)
                            dismiss()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.green)
                        .controlSize(.small)
                    }
                    Button("Разобрать внутри") {
                        store.focusedInternalAppName = audit.appName
                        dismiss()
                        store.selectedDestination = .hiddenAndSteam
                    }
                    .controlSize(.small)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }

            if app.isAlreadyInTrash {
                HStack(spacing: 8) {
                    Image(systemName: "trash.slash.circle.fill").foregroundStyle(.red)
                    Text("SmartDelete: приложение уже в Корзине. Отметьте оставшиеся хвосты ниже, чтобы очистить их в один клик.")
                        .font(.caption.weight(.medium))
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            } else if app.isHardProtected {
                HStack(spacing: 8) {
                    Image(systemName: "lock.shield.fill").foregroundStyle(.blue)
                    Text("Критический системный компонент macOS (SIP) — удалять категорически нельзя.")
                        .font(.caption.weight(.medium))
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            } else if app.isUserLocked {
                HStack(spacing: 8) {
                    Image(systemName: "lock.fill").foregroundStyle(.blue)
                    Text("Вы защитили это приложение замком 🔒. Вы можете снять замок или отправить в «Абсолютный удалильщик».")
                        .font(.caption.weight(.medium))
                    Spacer()
                    Button("Снять замок") {
                        store.toggleUserProtection(for: app)
                        dismiss()
                    }
                    .controlSize(.small)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            } else if selectedUserDataBytes >= 100_000_000, let mainData = selectedUserDataFiles.max(by: { $0.sizeBytes < $1.sizeBytes }) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Внимание: вы удаляете пользовательские данные (\(RUFormat.bytes(selectedUserDataBytes)))")
                            .font(.caption.weight(.semibold))
                        Text("Нажмите «▾» рядом с папкой ниже, чтобы раскрыть и отсортировать её содержимое (например, удалить только тяжёлую игру или кэш).")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(mainData.url.path)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }

            if !app.tags.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(app.tags) { TagPill(tag: $0) }
                }
            }
            originNotes

            List {
                ForEach(groupedKinds, id: \.0) { groupTitle, indices in
                    Section(groupTitle) {
                        ForEach(indices, id: \.self) { idx in
                            let file = app.relatedFiles[idx]
                            let canExpand = file.kind != .appBundle && file.sizeBytes >= 1_000_000 && isDirectoryAtPath(file.url)
                            let isExpanded = folders.isExpanded(file.url)

                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 10) {
                                    Toggle("", isOn: $app.relatedFiles[idx].isSelected)
                                        .labelsHidden()
                                        .disabled(file.isProtected)

                                    if canExpand {
                                        Button {
                                            folders.toggle(file.url)
                                        } label: {
                                            Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                                .font(.caption2.weight(.bold))
                                                .frame(width: 14)
                                        }
                                        .buttonStyle(.plain)
                                        .help("Раскрыть содержимое и отсортировать по размеру")
                                    }

                                    FileIconView(path: file.url.path, size: 22)

                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(file.url.lastPathComponent)
                                            .font(.subheadline.weight(.medium))
                                            .lineLimit(1)
                                        Text("\(file.kind.rawValue) · \(file.url.path)")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }

                                    Spacer()

                                    if file.isProtected {
                                        Image(systemName: "lock.fill")
                                            .font(.caption2)
                                            .foregroundStyle(.blue)
                                    }

                                    Text(RUFormat.bytes(file.sizeBytes))
                                        .font(.caption.weight(.semibold).monospacedDigit())

                                    Button { revealInFinder(file.url) } label: {
                                        Image(systemName: "arrow.right.circle")
                                    }
                                    .buttonStyle(.plain)
                                    .foregroundStyle(.secondary)
                                }

                                if isExpanded {
                                    FolderChildrenView(url: file.url, model: folders, limit: 12, indent: 42, isDeleting: store.isDeleting) { child in
                                        store.deleteSubpaths([(child.url, child.sizeBytes)], summary: "Удаление из \(app.name): \(child.name)")
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
            .frame(minHeight: 280, maxHeight: 440)

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Найдено файлов: \(app.relatedFiles.count) · Всего: \(RUFormat.bytes(app.totalBytes))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if !app.isHardProtected {
                        Text("Выбрано: \(RUFormat.items(selectedFiles.count)) (\(RUFormat.bytes(selectedBytes)))")
                            .font(.subheadline.weight(.semibold))
                    }
                }
                Spacer()
                if !app.isHardProtected && app.cleanableCacheBytes > 0 {
                    Button("Почистить кэш") {
                        store.cleanAppCacheOnly(app)
                        dismiss()
                    }
                }
                if !app.isHardProtected && !app.isAlreadyInTrash && app.relatedFiles.count > 1 {
                    Button("Сбросить") {
                        showConfirmReset = true
                    }
                    .help("Оставить само приложение, но удалить его данные, настройки и кэш (сброс до заводского состояния)")
                }
                if !app.isHardProtected {
                    Button {
                        showConfirmShred = true
                    } label: {
                        Label("Навсегда", systemImage: "flame.fill")
                    }
                    .tint(.red)
                    .disabled(selectedFiles.isEmpty)
                }
                Button("Закрыть") { dismiss() }
                if !app.isHardProtected {
                    Button(role: .destructive) {
                        store.deleteSelectedFilesOfApp(app, permanent: false)
                        dismiss()
                    } label: {
                        Label(
                            app.isAlreadyInTrash
                                ? "Удалить хвосты (\(RUFormat.bytes(selectedBytes)))"
                                : "В Корзину (\(RUFormat.bytes(selectedBytes)))",
                            systemImage: "trash.fill"
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .disabled(selectedFiles.isEmpty)
                }
            }
        }
        .padding(20)
        .frame(width: 820)
        .task {
            guard app.architecture == .universal else { return }
            let url = app.url
            intelBytes = await Task.detached(priority: .utility) { MachOInspector.intelBytes(inApp: url) }.value
        }
        .onAppear {
            // Auto-load Steam game data when inspecting Steam.
            if isSteamApp && store.steamAudit.games.isEmpty {
                store.refreshHiddenAndSteam()
            }
        }
        .onChange(of: store.isDeleting) { _, deleting in
            guard !deleting, let updated = store.apps.first(where: { $0.id == app.id }) else { return }
            let selectedPaths = Set(app.relatedFiles.filter(\.isSelected).map { $0.url.standardizedFileURL.path })
            var next = updated
            next.relatedFiles = next.relatedFiles.map { file in
                var copy = file
                if !copy.isProtected {
                    copy.isSelected = selectedPaths.contains(copy.url.standardizedFileURL.path)
                }
                return copy
            }
            app = next
        }
        .alert("Сбросить «\(app.name)» до заводских?", isPresented: $showConfirmReset) {
            Button("Отмена", role: .cancel) {}
            Button("Сбросить данные", role: .destructive) {
                store.resetApp(app)
                dismiss()
            }
        } message: {
            Text("Само приложение \(app.url.lastPathComponent) останется на месте, а все его данные, настройки и кэши будут перемещены в Корзину (можно отменить через ⌘Z).")
        }
        .alert("Уничтожить «\(app.name)» навсегда?", isPresented: $showConfirmShred) {
            Button("Отмена", role: .cancel) {}
            Button("Уничтожить (\(RUFormat.bytes(selectedBytes)))", role: .destructive) {
                store.deleteSelectedFilesOfApp(app, permanent: true)
                dismiss()
            }
        } message: {
            Text("Приложение будет закрыто, все замки сняты, и \(RUFormat.items(selectedFiles.count)) (\(RUFormat.bytes(selectedBytes))) будут удалены без Корзины с правами администратора.")
        }
    }

    /// Facts about the app itself: how it was installed and how much Intel code it carries.
    @ViewBuilder
    private var originNotes: some View {
        let token = app.isAlreadyInTrash ? nil : services.casks.token(forApp: app.url)
        if token != nil || intelBytes >= 1_000_000 {
            HStack(spacing: 14) {
                if let token {
                    HStack(spacing: 6) {
                        Label("Установлено через Homebrew", systemImage: "mug.fill")
                        Button("Скопировать команду удаления") {
                            copyToClipboard(HomebrewCaskIndex.uninstallCommand(token: token))
                            store.showToast("Команда скопирована. Вставьте её в Терминал")
                        }
                        .controlSize(.mini)
                        .help("Чтобы Homebrew знал об удалении, программу лучше убирать его командой: \(HomebrewCaskIndex.uninstallCommand(token: token))")
                    }
                }
                if intelBytes >= 1_000_000 {
                    Label("Код для Intel: \(RUFormat.bytes(intelBytes))", systemImage: "cpu")
                        .help("На Apple Silicon этот код не используется. Приложение его не вырезает: сломалась бы подпись разработчика и перестали бы ставиться обновления.")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}
