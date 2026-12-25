import SwiftUI
import SharedCore

/// Sheets and progress card decomposed out of `DashboardView.swift` for maintainability.
struct SafeCleanupConfirmSheet: View {
    var store: ScannerStore
    @Environment(\.dismiss) private var dismiss
    @State private var plan: DeletionPlan?

    private var activePlan: DeletionPlan {
        plan ?? DeletionPlan.forClutterItems(
            DuplicateGroupReconciler.splitBySurvivingCopy(
                deleting: store.mustDeleteClutterItems(),
                all: store.clutter
            ).allowed,
            summary: "Безопасная очистка («Обязательно удалить»)",
            mode: .trash
        )
    }

    var body: some View {
        let snapshot = activePlan
        let provenCount = snapshot.items.filter { !$0.provenance.isHeuristic }.count
        let heuristicCount = snapshot.items.filter { $0.provenance.isHeuristic }.count

        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "flame.fill").foregroundStyle(.red).font(.title2)
                Text("Безопасная очистка")
                    .font(.title3.weight(.bold))
                Spacer()
                Text("\(RUFormat.items(snapshot.items.count)) · \(RUFormat.bytes(snapshot.totalBytes))")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            TrustPreviewStrip(
                provenCount: provenCount,
                heuristicCount: heuristicCount,
                hasUserProjects: snapshot.hasUserProjects,
                reversible: true,
                totalBytes: snapshot.totalBytes
            )

            List(snapshot.items) { item in
                HStack(spacing: 10) {
                    FileIconView(path: item.url.path, size: 24)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.title).font(.subheadline.weight(.medium))
                        Text(item.reason).font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(RUFormat.bytes(item.sizeBytes))
                        .font(.caption.weight(.semibold).monospacedDigit())
                }
            }
            .frame(minHeight: 260, maxHeight: 380)

            HStack {
                Button("Отмена") { dismiss() }
                Spacer()
                Button(role: .destructive) {
                    store.execute(snapshot)
                    dismiss()
                } label: {
                    Label("Переместить в Корзину (\(RUFormat.bytes(snapshot.totalBytes)))", systemImage: "trash.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(snapshot.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 640)
        .onAppear {
            if plan == nil {
                let check = DuplicateGroupReconciler.splitBySurvivingCopy(
                    deleting: store.mustDeleteClutterItems(),
                    all: store.clutter
                )
                plan = DeletionPlan.forClutterItems(
                    check.allowed,
                    summary: "Безопасная очистка («Обязательно удалить»)",
                    mode: .trash
                )
            }
        }
    }
}

struct TrashInspectorSheet: View {
    var store: ScannerStore
    @Environment(\.dismiss) private var dismiss

    @State private var items: [FolderChildItem] = []
    @State private var isLoading: Bool = true
    @State private var pendingDeleteItem: FolderChildItem?
    @State private var showEmptyAllConfirm: Bool = false

    private let trashURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")

    var body: some View {
        let displayedBytes = isLoading ? store.trashBytes : items.reduce(Int64(0)) { $0 + $1.sizeBytes }
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "trash.fill").foregroundStyle(.red).font(.title2)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Состав Корзины (~/.Trash)")
                        .font(.title3.weight(.bold))
                    Text("\(RUFormat.items(items.count)) · \(RUFormat.bytes(displayedBytes))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button { loadTrash() } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .controlSize(.small)
                .disabled(isLoading)
                .help("Обновить список Корзины")
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            Divider()

            if isLoading {
                LoadingRow(text: "Подсчёт размеров файлов в Корзине...")
                    .frame(maxWidth: .infinity, minHeight: 240)
            } else if items.isEmpty {
                VStack(spacing: 10) {
                    EmptyNote(icon: "checkmark.circle", text: "Корзина пуста или macOS запрещает её чтение.")
                    if !store.hasFullDiskAccess {
                        Button("Открыть «Доступ к диску»") {
                            SystemSettings.openFullDiskAccess()
                        }
                        .controlSize(.small)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 240)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(items) { item in
                            HStack(spacing: 10) {
                                FileIconView(path: item.url.path, size: 28)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.name)
                                        .font(.subheadline.weight(.medium))
                                        .lineLimit(1)
                                    ProgressView(value: min(100, item.percentOfParent), total: 100)
                                        .progressViewStyle(.linear)
                                        .tint(.red.opacity(0.75))
                                }
                                SizeText(bytes: item.sizeBytes, logicalBytes: item.logicalBytes)
                                    .frame(width: 110, alignment: .trailing)
                                Button { revealInFinder(item.url) } label: {
                                    Image(systemName: "folder")
                                }
                                .controlSize(.small)
                                .help("Показать в Finder")
                                Button(role: .destructive) {
                                    pendingDeleteItem = item
                                } label: {
                                    Image(systemName: "flame.fill")
                                }
                                .controlSize(.small)
                                .buttonStyle(.borderedProminent)
                                .tint(.red)
                                .help("Удалить навсегда")
                            }
                            .padding(8)
                            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
                .frame(minHeight: 260, maxHeight: 420)
            }

            Divider()

            HStack {
                Button("Закрыть") { dismiss() }
                Spacer()
                Button(role: .destructive) {
                    showEmptyAllConfirm = true
                } label: {
                    Label("Очистить всю Корзину (\(RUFormat.bytes(displayedBytes)))", systemImage: "trash.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(items.isEmpty || store.isDeleting)
            }
        }
        .padding(20)
        .frame(width: 660)
        .onAppear { loadTrash() }
        .onChange(of: store.isDeleting) { _, deleting in
            if !deleting { loadTrash() }
        }
        .alert("Удалить объект из Корзины навсегда?", isPresented: Binding(
            get: { pendingDeleteItem != nil },
            set: { if !$0 { pendingDeleteItem = nil } }
        )) {
            Button("Отмена", role: .cancel) { pendingDeleteItem = nil }
            if let item = pendingDeleteItem {
                Button("Удалить навсегда (\(RUFormat.bytes(item.sizeBytes)))", role: .destructive) {
                    store.deleteSubpaths([(item.url, item.sizeBytes)], summary: "Корзина: \(item.name)", permanent: true)
                    pendingDeleteItem = nil
                }
            }
        } message: {
            if let item = pendingDeleteItem {
                Text("«\(item.name)» будет удалён безвозвратно. Остальные файлы в Корзине останутся нетронутыми.")
            }
        }
        .alert("Очистить всю Корзину навсегда?", isPresented: $showEmptyAllConfirm) {
            Button("Отмена", role: .cancel) {}
            Button("Очистить (\(RUFormat.bytes(store.trashBytes)))", role: .destructive) {
                store.emptyTrash()
                dismiss()
            }
        } message: {
            Text("Все файлы в Корзине macOS (\(RUFormat.bytes(store.trashBytes))) будут удалены безвозвратно.")
        }
    }

    private func loadTrash() {
        isLoading = true
        let target = trashURL
        Task.detached(priority: .userInitiated) {
            DirectorySizeCache.shared.beginSession()
            defer { DirectorySizeCache.shared.endSession() }
            let scanned = HiddenDataScanner.scanDirectoryChildren(at: target, includeHidden: true, maxChildren: 80)
            await MainActor.run {
                items = scanned
                isLoading = false
            }
        }
    }
}

struct ScanProgressCard: View {
    var store: ScannerStore

    var body: some View {
        CardSurface {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    ProgressView()
                        .scaleEffect(0.8)
                    Text(store.scanPhase)
                        .font(.headline)
                    Spacer()
                    Text("\(Int(store.scanProgress * 100))%")
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                ProgressView(value: store.scanProgress)
                    .tint(.accentColor)
                Text("Проверено объектов: \(store.scannedCount)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
