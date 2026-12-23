import SwiftUI
import SharedCore

struct FreeSpaceView: View {
    @Bindable var service: FreeSpaceService

    @State private var pendingSnapshot: TimeMachineSnapshot?
    @State private var picked: Set<String> = []

    private var pickedFiles: [CloudFile] { service.cloudFiles.filter { picked.contains($0.id) } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ScreenHeader(
                    title: "Снимки и iCloud",
                    subtitle: "Место, до которого обычная очистка не достаёт: локальные снимки Time Machine и скачанные копии файлов iCloud."
                ) {
                    Button { service.load() } label: { Label("Обновить", systemImage: "arrow.clockwise") }
                        .disabled(service.isLoading || service.isWorking)
                }
                if let message = service.message {
                    CardSurface(padding: 12) { Text(message).font(.subheadline) }
                }
                snapshotsCard
                cloudCard
            }
            .padding(20)
        }
        .onAppear { if !service.hasLoaded { service.load() } }
        .alert("Удалить снимок Time Machine?", isPresented: Binding(get: { pendingSnapshot != nil }, set: { if !$0 { pendingSnapshot = nil } }), presenting: pendingSnapshot) { snapshot in
            Button("Отмена", role: .cancel) {}
            Button("Удалить", role: .destructive) { service.delete(snapshot) }
        } message: { snapshot in
            Text("Снимок от \(title(snapshot)) будет удалён безвозвратно. Из него нельзя будет восстановить файлы, которых нет на диске Time Machine. Нужен пароль администратора.")
        }
    }

    private func title(_ snapshot: TimeMachineSnapshot) -> String {
        snapshot.date?.formatted(date: .long, time: .shortened) ?? snapshot.stamp
    }

    private var snapshotsCard: some View {
        CardSurface {
            VStack(alignment: .leading, spacing: 10) {
                Label("Локальные снимки Time Machine", systemImage: "clock.arrow.circlepath").font(.headline)
                Text("Пока снимок существует, удалённые после него файлы продолжают занимать место. macOS убирает снимки сама, когда места становится мало, поэтому удалять их вручную нужно редко.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if service.snapshots.isEmpty {
                    if service.isLoading {
                        LoadingRow(text: "Запрашиваю список снимков...")
                    } else {
                        EmptyNote(icon: "checkmark.circle", text: "Локальных снимков Time Machine нет. Снимки обновлений macOS не показываются: они нужны системе.")
                    }
                }
                ForEach(service.snapshots) { snapshot in
                    Divider()
                    HStack {
                        Text(title(snapshot)).font(.subheadline)
                        Spacer()
                        Button("Удалить...") { pendingSnapshot = snapshot }
                            .controlSize(.small)
                            .disabled(service.isWorking)
                    }
                }
            }
        }
    }

    private var cloudCard: some View {
        CardSurface {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Скачанные файлы iCloud Drive (от 50 МБ)", systemImage: "icloud.and.arrow.down").font(.headline)
                    Spacer()
                    if !service.cloudFiles.isEmpty {
                        Button("Освободить \(RUFormat.bytes(pickedFiles.reduce(0) { $0 + $1.sizeBytes }))") {
                            service.evict(pickedFiles)
                            picked.removeAll()
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(pickedFiles.isEmpty || service.isWorking)
                    }
                }
                Text("С диска уходит только локальная копия. Файл остаётся в iCloud и скачается, когда вы его откроете. В списке только то, что уже полностью загружено в облако.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if service.cloudFiles.isEmpty {
                    if service.isLoading {
                        LoadingRow(text: "Ищу крупные файлы iCloud...")
                    } else {
                        EmptyNote(icon: "icloud", text: "Крупных скачанных файлов iCloud не найдено.")
                    }
                }
                ForEach(service.cloudFiles) { file in
                    Divider()
                    HStack(spacing: 10) {
                        Toggle("", isOn: Binding(
                            get: { picked.contains(file.id) },
                            set: { if $0 { picked.insert(file.id) } else { picked.remove(file.id) } }
                        ))
                        .labelsHidden()
                        .accessibilityLabel(file.url.lastPathComponent)
                        FileIconView(path: file.url.path, size: 24)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(file.url.lastPathComponent).font(.subheadline.weight(.medium)).lineLimit(1)
                            Text(file.url.deletingLastPathComponent().path)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                        Spacer()
                        if let days = file.lastUsedDays, days > 0 {
                            Text("не открывался \(RUFormat.days(days))").font(.caption2).foregroundStyle(.tertiary)
                        }
                        SizeText(bytes: file.sizeBytes)
                    }
                }
            }
        }
    }
}
