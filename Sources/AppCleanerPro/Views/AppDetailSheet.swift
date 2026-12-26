import SwiftUI
import SharedCore

struct AppDetailSheet: View {
    @State var app: InstalledAppItem
    var store: ScannerStore
    let services: OnDemandServices
    @Environment(\.dismiss) private var dismiss

    @State private var pendingPermanentPlan: DeletionPlan?
    @State private var pendingResetPlan: DeletionPlan?
    @State private var resetTargetIsRunning: Bool = false
    @State private var showRelationsXRay: Bool = false
    @State private var folders = FolderChildrenModel()
    @State private var intelBytes: Int64 = 0

    private var dependencyIndex: AppDependencyIndex {
        store.appDependencyIndex
    }

    /// Actual executable Trash deletion plan driving ALL preview counts, bytes, and conflict banners (`#36`).
    private var executableTrashPlan: DeletionPlan {
        DeletionPlan.forAppSelectedFiles(app, mode: .trash, dependencyIndex: dependencyIndex)
    }

    private var executableResetPlan: DeletionPlan {
        DeletionPlan.forAppReset(app, dependencyIndex: dependencyIndex)
    }

    private var executableCachePlan: DeletionPlan {
        DeletionPlan.forAppCacheOnly(app, dependencyIndex: dependencyIndex)
    }

    private var selectedFiles: [RelatedFileItem] {
        app.relatedFiles.filter { $0.isSelected && !VerdictEngine.isHardCriticalPath($0.url.path) }
    }

    private var selectedBytes: Int64 {
        executableTrashPlan.totalBytes
    }

    private var selectedProjectFiles: [RelatedFileItem] {
        selectedFiles.filter { $0.riskCategory.isUserProjectOrLibrary }
    }

    private var stayedOnMacSummary: String? {
        let unselected = app.relatedFiles.filter { !$0.isSelected || $0.isProtected || VerdictEngine.isHardCriticalPath($0.url.path) }
        guard !unselected.isEmpty else { return nil }
        let projects = unselected.filter { $0.riskCategory.isUserProjectOrLibrary }.count
        let protected = unselected.filter { $0.isProtected || VerdictEngine.isHardCriticalPath($0.url.path) }.count
        let guesses = unselected.filter { $0.provenance.isHeuristic && !$0.riskCategory.isUserProjectOrLibrary }.count
        var parts: [String] = []
        if projects > 0 { parts.append("\(projects) проект(а)/медиатек(и)") }
        if protected > 0 { parts.append("\(protected) защищённых элемента") }
        if guesses > 0 { parts.append("\(guesses) догадки по имени") }
        if parts.isEmpty {
            return "На Mac останутся \(RUFormat.items(unselected.count)) (не отмечены)."
        }
        return "На Mac останутся: \(parts.joined(separator: ", "))."
    }

    private var selectedResetFiles: [RelatedFileItem] {
        selectedFiles.filter { $0.kind != .appBundle }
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
                Button("Связи") {
                    showRelationsXRay = true
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .help("App X-Ray: что уйдёт, что останется в автозапуске и какие общие контейнеры нужны другим программам")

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

            if app.hasLegacyUnverifiedFiles {
                HStack(spacing: 8) {
                    Image(systemName: "clock.badge.exclamationmark").foregroundStyle(.orange)
                    Text("Часть файлов загружена из старого скана без доказательства связи — они сняты с выбора. Запустите новое сканирование для полной проверки.")
                        .font(.caption.weight(.medium))
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }

            if !executableTrashPlan.blockedConflicts.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Исключено из плана (\(RUFormat.items(executableTrashPlan.blockedConflicts.count))):")
                            .font(.caption.weight(.bold))
                        ForEach(executableTrashPlan.blockedConflicts.prefix(3)) { conflict in
                            Text("• \(conflict.url.lastPathComponent): \(conflict.reason)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }

            if app.hasLiveSiblingCopy {
                HStack(spacing: 8) {
                    Image(systemName: "doc.on.doc.fill").foregroundStyle(.orange)
                    Text("На Mac найдена ещё одна копия этого приложения с тем же bundle ID. Общие файлы и настройки сняты с автовыбора, чтобы не повредить установленную копию.")
                        .font(.caption.weight(.medium))
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }

            if !selectedProjectFiles.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.octagon.fill").foregroundStyle(.red)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Внимание: отмечены пользовательские проекты / медиатеки (\(RUFormat.items(selectedProjectFiles.count)))")
                            .font(.caption.weight(.bold))
                        Text(selectedProjectFiles.map { $0.url.lastPathComponent }.joined(separator: ", "))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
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

            // Column header matching Astra v4.0 two-column Evidence model (Detail-Light.png)
            HStack(spacing: 10) {
                Text("Файл")
                    .frame(minWidth: 188, maxWidth: .infinity, alignment: .leading)
                Text("Связь")
                    .frame(width: 108, alignment: .leading)
                Text("Последствие")
                    .frame(width: 128, alignment: .leading)
                Text("На диске")
                    .frame(width: 78, alignment: .trailing)
                Spacer().frame(width: 22)
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.bottom, 2)

            List {
                ForEach(groupedKinds, id: \.0) { groupTitle, indices in
                    Section(groupTitle) {
                        ForEach(indices, id: \.self) { idx in
                            let file = app.relatedFiles[idx]
                            let canExpand = file.kind != .appBundle && file.sizeBytes >= 1_000_000 && isDirectoryAtPath(file.url)
                            let isExpanded = folders.isExpanded(file.url)
                            let otherOwners = dependencyIndex.otherOwnerNames(for: file, of: app)
                            let isHardSIP = VerdictEngine.isHardCriticalPath(file.url.path)
                            let isRowUserLocked = app.isUserLocked && !isHardSIP
                            let isRowSystemProtected = isHardSIP || (file.isProtected && !app.isUserLocked)
                            let isSharedOrLegacyBlocked = !otherOwners.isEmpty || file.provenance.isUnknownLegacy
                            let relationship: EvidenceRelationship = {
                                if isHardSIP { return .system }
                                if !otherOwners.isEmpty { return .shared(otherOwners: otherOwners) }
                                if file.provenance.isUnknownLegacy { return .unknownLegacy(detail: file.provenance.detail) }
                                if file.provenance.isHeuristic { return .heuristic(detail: file.provenance.detail) }
                                return .proven(detail: file.provenance.detail)
                            }()
                            let consequence = EvidenceConsequence.from(
                                file: file,
                                sharedOwnerCount: otherOwners.count,
                                isUserLocked: isRowUserLocked
                            )

                            VStack(alignment: .leading, spacing: 4) {
                                EvidenceRow(
                                    title: file.url.lastPathComponent,
                                    subtitlePath: file.url.deletingLastPathComponent().path.replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~"),
                                    sizeBytes: file.sizeBytes,
                                    isProtected: isRowSystemProtected,
                                    isUserLocked: isRowUserLocked,
                                    isSelectionBlocked: isSharedOrLegacyBlocked,
                                    selectionBlockedReason: !otherOwners.isEmpty
                                        ? "Общий контейнер нужен: \(otherOwners.joined(separator: ", "))"
                                        : (file.provenance.isUnknownLegacy ? file.provenance.detail : nil),
                                    isSelected: $app.relatedFiles[idx].isSelected,
                                    relationship: relationship,
                                    consequence: consequence,
                                    canExpand: canExpand,
                                    isExpanded: isExpanded,
                                    onToggleExpand: canExpand ? { folders.toggle(file.url) } : nil,
                                    onRevealInFinder: { revealInFinder(file.url) }
                                )

                                if isExpanded {
                                    FolderChildrenView(url: file.url, model: folders, limit: 12, indent: 36, isDeleting: store.isDeleting) { child in
                                        store.deleteSubpaths([(child.url, child.sizeBytes)], summary: "Удаление из \(app.name): \(child.name)")
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
            .frame(minHeight: 260, maxHeight: 390)

            // "What stays on Mac" calm reassurance banner (Astra §2.4-III)
            if let staysText = stayedOnMacSummary {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle").foregroundStyle(.blue)
                    Text(staysText)
                        .font(.caption.weight(.medium))
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color.blue.opacity(0.09), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            if !app.isHardProtected && !executableTrashPlan.isEmpty {
                TrustPreviewStrip(
                    provenCount: executableTrashPlan.items.filter { $0.provenance.isProven }.count,
                    heuristicCount: executableTrashPlan.heuristicItems.count,
                    hasUserProjects: executableTrashPlan.hasUserProjects,
                    reversible: true,
                    totalBytes: executableTrashPlan.totalBytes
                )
            }

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Найдено файлов: \(app.relatedFiles.count) · Всего: \(RUFormat.bytes(app.totalBytes))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if !app.isHardProtected {
                        Text("В плане: \(RUFormat.items(executableTrashPlan.items.count)) (\(RUFormat.bytes(executableTrashPlan.totalBytes)))")
                            .font(.subheadline.weight(.semibold))
                    }
                }
                Spacer()
                if !app.isHardProtected && !executableCachePlan.isEmpty {
                    Button("Почистить кэш (\(RUFormat.bytes(executableCachePlan.totalBytes)))") {
                        store.cleanAppCacheOnly(app)
                        dismiss()
                    }
                }
                if !app.isHardProtected && !app.isAlreadyInTrash && !selectedResetFiles.isEmpty {
                    Button("Сбросить") {
                        let plan = executableResetPlan
                        if !plan.isEmpty {
                            resetTargetIsRunning = CleanupService.isAppRunning(at: app.url)
                            pendingResetPlan = plan
                        } else if let reason = plan.blockedConflicts.first?.reason {
                            store.showToast(reason)
                        } else {
                            store.showToast("Нет доступных для сброса файлов")
                        }
                    }
                    .help("Оставить само приложение, но переместить отмеченные данные, настройки и кэш в Корзину (общие контейнеры и неотмеченные медиатеки не затрагиваются)")
                }
                if !app.isHardProtected {
                    Button {
                        let plan = DeletionPlan.forAppSelectedFiles(app, mode: .permanentDelete, dependencyIndex: dependencyIndex)
                        if !plan.isEmpty {
                            pendingPermanentPlan = plan
                        } else if let reason = plan.blockedConflicts.first?.reason {
                            store.showToast(reason)
                        }
                    } label: {
                        Label("Навсегда (без ⌘Z)", systemImage: "flame.fill")
                    }
                    .tint(.red)
                    .disabled(executableTrashPlan.isEmpty)
                    .help("Необратимое удаление минуя Корзину (отменить через ⌘Z будет невозможно)")
                }
                Button("Закрыть") { dismiss() }
                if !app.isHardProtected {
                    Button(role: .destructive) {
                        let plan = executableTrashPlan
                        guard !plan.isEmpty else {
                            if let reason = plan.blockedConflicts.first?.reason { store.showToast(reason) }
                            return
                        }
                        store.inspectedApp = nil
                        store.smartDeleteApp = nil
                        store.execute(plan)
                        dismiss()
                    } label: {
                        Label(
                            app.isAlreadyInTrash
                                ? "Удалить хвосты (\(RUFormat.bytes(executableTrashPlan.totalBytes)))"
                                : "В Корзину (\(RUFormat.bytes(executableTrashPlan.totalBytes)))",
                            systemImage: "trash.fill"
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .disabled(executableTrashPlan.isEmpty)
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
        .sheet(isPresented: $showRelationsXRay) {
            AppRelationsView(app: app, allApps: store.apps, hasFullDiskAccess: store.hasFullDiskAccess)
        }
        .alert("Сбросить «\(app.name)» до заводских?", isPresented: Binding(
            get: { pendingResetPlan != nil },
            set: { if !$0 { pendingResetPlan = nil } }
        )) {
            Button("Отмена", role: .cancel) { pendingResetPlan = nil }
            if let plan = pendingResetPlan {
                Button(resetTargetIsRunning
                       ? "Закрыть и сбросить (\(RUFormat.bytes(plan.totalBytes)))"
                       : "Сбросить (\(RUFormat.bytes(plan.totalBytes)))",
                       role: .destructive) {
                    let appURL = app.url
                    let appName = app.name
                    let shouldQuitFirst = resetTargetIsRunning
                    pendingResetPlan = nil
                    if shouldQuitFirst {
                        Task.detached(priority: .userInitiated) {
                            let stillRunning = CleanupService.terminateRunningApps(for: [appURL], waitTimeout: 4.0)
                            await MainActor.run {
                                if !stillRunning.isEmpty {
                                    store.showToast("Сброс отменён: «\(appName)» не закрылось (возможно, есть несохранённые данные).")
                                } else {
                                    store.inspectedApp = nil
                                    store.execute(plan)
                                    dismiss()
                                }
                            }
                        }
                    } else {
                        store.inspectedApp = nil
                        store.execute(plan)
                        dismiss()
                    }
                }
            }
        } message: {
            if let plan = pendingResetPlan {
                let runningNote = resetTargetIsRunning
                    ? "Приложение сейчас запущено: мы мягко попросим его закрыться. Если вы откажетесь закрывать (например, из-за несохранённых данных), сброс будет отменён.\n\n"
                    : ""
                let extraWarning = plan.hasUserProjects ? " Внимание: в выбор попали пользовательские проекты/медиатеки!" : ""
                Text("\(runningNote)Само приложение \(app.url.lastPathComponent) останется на месте, а отмеченные данные (\(RUFormat.items(plan.items.count)), \(RUFormat.bytes(plan.totalBytes))) будут перемещены в Корзину (можно отменить через ⌘Z).\(extraWarning)")
            }
        }
        .alert("Удалить «\(app.name)» навсегда (минуя Корзину)?", isPresented: Binding(
            get: { pendingPermanentPlan != nil },
            set: { if !$0 { pendingPermanentPlan = nil } }
        )) {
            Button("Отмена", role: .cancel) { pendingPermanentPlan = nil }
            if let plan = pendingPermanentPlan {
                Button("Удалить навсегда (\(RUFormat.bytes(plan.totalBytes)))", role: .destructive) {
                    pendingPermanentPlan = nil
                    store.inspectedApp = nil
                    store.smartDeleteApp = nil
                    store.execute(plan)
                    dismiss()
                }
            }
        } message: {
            if let plan = pendingPermanentPlan {
                Text("Приложение будет закрыто, а \(RUFormat.items(plan.items.count)) (\(RUFormat.bytes(plan.totalBytes))) будут удалены навсегда минуя Корзину (отменить через ⌘Z нельзя).")
            }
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
