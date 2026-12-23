import SwiftUI
import AppKit
import UniformTypeIdentifiers
import SharedCore

struct AbsoluteDeleterView: View {
    @Bindable var store: ScannerStore

    @State private var isDropTargeted: Bool = false
    @State private var appSearch: String = ""
    @State private var showConfirmShred: Bool = false

    private var totalBytes: Int64 {
        store.absoluteQueue.reduce(0) { $0 + $1.sizeBytes }
    }

    private var removableApps: [InstalledAppItem] {
        let q = appSearch.lowercased()
        return store.apps
            .filter { !$0.isHardProtected }
            .filter { q.isEmpty || $0.name.lowercased().contains(q) || $0.bundleID.lowercased().contains(q) }
            .sorted { $0.totalBytes > $1.totalBytes }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    dropAndPickCard

                    if let notice = store.absoluteRejectedNotice {
                        HStack(spacing: 8) {
                            Image(systemName: "hand.raised.fill").foregroundStyle(.red)
                            Text(notice).font(.caption.weight(.medium))
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                    }

                    queueCard
                    quickAddAppsCard
                }
                .padding(20)
            }

            bottomBar
        }
        .alert("Уничтожить файлы навсегда?", isPresented: $showConfirmShred) {
            Button("Отмена", role: .cancel) {}
            Button("Уничтожить навсегда (\(RUFormat.bytes(totalBytes)))", role: .destructive) {
                store.executeAbsoluteQueue(permanent: true)
            }
        } message: {
            Text("Выбрано \(RUFormat.items(store.absoluteQueue.count)) (\(RUFormat.bytes(totalBytes))). Запущенные программы будут закрыты, замки сняты, а файлы удалены БЕЗ Корзины с правами администратора. Восстановить их будет невозможно.")
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "flame.circle.fill")
                .font(.system(size: 40))
                .foregroundStyle(.red.gradient)
            VStack(alignment: .leading, spacing: 4) {
                Text("Абсолютный удалильщик")
                    .font(.system(size: 28, weight: .bold))
                Text("Удаляет абсолютно любые программы, root-файлы, заблокированные папки, чеки .bom, автозапуск и скачанные приложения Apple (Final Cut Pro, GarageBand, Pages и др.). Заблокированы ТОЛЬКО критические файлы ядра macOS (SIP).")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private var dropAndPickCard: some View {
        HStack(spacing: 16) {
            Image(systemName: "arrow.down.doc.fill")
                .font(.system(size: 30))
                .foregroundStyle(isDropTargeted ? .red : .secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text("Перетащите сюда любые файлы, папки или .app")
                    .font(.headline)
                Text("Если это приложение — мы автоматически подтянем ВСЕ его хвосты, кэши, настройки и чеки .bom.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                pickFromFinder()
            } label: {
                Label("Выбрать в Finder...", systemImage: "folder.badge.plus")
            }
            .controlSize(.large)
        }
        .padding(18)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(isDropTargeted ? Color.red.opacity(0.14) : Color.secondary.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    isDropTargeted ? Color.red : Color.red.opacity(0.32),
                    style: StrokeStyle(lineWidth: 1.6, dash: [7, 5])
                )
        )
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            var matched = false
            for p in providers where p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                matched = true
                p.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    let url: URL? = (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) } ?? (item as? URL)
                    if let url {
                        Task { @MainActor in store.addAbsoluteURLs([url]) }
                    }
                }
            }
            return matched
        }
    }

    private var queueCard: some View {
        CardSurface {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Очередь удаления (\(store.absoluteQueue.count))", systemImage: "list.bullet.rectangle.fill")
                        .font(.headline)
                    Spacer()
                    if !store.absoluteQueue.isEmpty {
                        Button("Очистить список") { store.clearAbsoluteQueue() }
                            .controlSize(.small)
                    }
                }

                if store.absoluteQueue.isEmpty {
                    Text("Очередь пуста. Перетащите файлы выше или выберите любое приложение из списка ниже.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 10)
                } else {
                    VStack(spacing: 6) {
                        ForEach(store.absoluteQueue) { item in
                            HStack(spacing: 10) {
                                FileIconView(path: item.url.path, size: 24)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.title)
                                        .font(.subheadline.weight(.medium))
                                        .lineLimit(1)
                                    Text("\(item.kindLabel) · \(item.url.path)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer()
                                Text(RUFormat.bytes(item.sizeBytes))
                                    .font(.caption.weight(.semibold).monospacedDigit())
                                Button {
                                    store.removeAbsoluteTarget(item)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(8)
                            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
            }
        }
    }

    private var quickAddAppsCard: some View {
        CardSurface {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Быстрый выбор программы (включая Apple из App Store / интернета)")
                            .font(.headline)
                        Text("Final Cut Pro, GarageBand, Adobe, Pages и любые другие не-SIP программы доступны к полному удалению.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if store.apps.isEmpty {
                        Button("Сканировать Mac") { store.startFullScan() }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                    }
                }

                if !store.apps.isEmpty {
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Найти приложение (например, Final Cut Pro, Adobe)...", text: $appSearch)
                            .textFieldStyle(.plain)
                        if !appSearch.isEmpty {
                            Button { appSearch = "" } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(7)
                    .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))

                    LazyVStack(spacing: 6) {
                        ForEach(removableApps.prefix(40)) { app in
                            HStack(spacing: 10) {
                                FileIconView(path: app.url.path, size: 28)
                                VStack(alignment: .leading, spacing: 1) {
                                    HStack(spacing: 6) {
                                        Text(app.name).font(.subheadline.weight(.medium))
                                        if app.isUserLocked {
                                            Image(systemName: "lock.fill").font(.caption2).foregroundStyle(.blue)
                                        }
                                        if app.isRunning {
                                            Text("запущено").font(.caption2).foregroundStyle(.orange)
                                        }
                                    }
                                    Text("\(app.url.path) · файлов: \(app.relatedFiles.count)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Text(RUFormat.bytes(app.totalBytes))
                                    .font(.caption.weight(.semibold).monospacedDigit())
                                Button("Добавить с хвостами") {
                                    store.addAbsoluteAppWithTails(app)
                                }
                                .controlSize(.small)
                            }
                            .padding(8)
                            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
            }
        }
    }

    private var bottomBar: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("В очереди: \(RUFormat.items(store.absoluteQueue.count))")
                        .font(.subheadline.weight(.semibold))
                    Text("Освободит: \(RUFormat.bytes(totalBytes))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    store.executeAbsoluteQueue(permanent: false)
                } label: {
                    Label("В Корзину (с правами админа)", systemImage: "trash")
                }
                .controlSize(.large)
                .disabled(store.absoluteQueue.isEmpty || store.isDeleting)

                Button(role: .destructive) {
                    showConfirmShred = true
                } label: {
                    Label("Уничтожить навсегда", systemImage: "flame.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.large)
                .disabled(store.absoluteQueue.isEmpty || store.isDeleting)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(.regularMaterial)
        }
    }

    private func pickFromFinder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.treatsFilePackagesAsDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        if panel.runModal() == .OK {
            store.addAbsoluteURLs(panel.urls)
        }
    }
}
