import SwiftUI
import SharedCore

struct DevStorageView: View {
    var store: ScannerStore
    var service: DevStorageService

    @State private var pending: DevStorageItem?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .center, spacing: 14) {
                    AppArtworkView(id: "18-DevAIModels", fallbackSymbol: "hammer.fill", size: 52)
                    ScreenHeader(
                        title: "Dev и ИИ-модели",
                        subtitle: "Каждая модель, сборка и кэш отдельной строкой. Проверка запускается только на этом экране и не замедляет общее сканирование."
                    ) {
                        Button { service.load() } label: { Label("Обновить", systemImage: "arrow.clockwise") }
                            .disabled(service.isLoading)
                    }
                }
                if service.isLoading && service.items.isEmpty {
                    CardSurface { LoadingRow(text: "Проверяю Xcode, Docker, пакетные менеджеры и модели...") }
                } else if service.hasLoaded && service.items.isEmpty {
                    CardSurface {
                        HStack(spacing: 16) {
                            AppArtworkView(id: "18-DevAIModels", fallbackSymbol: "checkmark.circle", size: 64)
                            EmptyNote(icon: "checkmark.circle", text: "Крупных данных разработчика и моделей не найдено.")
                        }
                    }
                }
                ForEach(DevStorageGroup.allCases) { group in
                    let items = service.items.filter { $0.group == group }
                    if !items.isEmpty { section(group, items) }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { if !service.hasLoaded { service.load() } }
        .onChange(of: store.isDeleting) { _, isDeleting in
            if !isDeleting { service.load() }
        }
        .alert("Переместить в Корзину?", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending) { item in
            Button("Отмена", role: .cancel) {}
            Button("В Корзину (\(RUFormat.bytes(item.sizeBytes)))", role: .destructive) { trash(item) }
        } message: { item in
            Text("\(item.title). \(item.detail).\n\(consequence(of: item))")
        }
    }

    private func section(_ group: DevStorageGroup, _ items: [DevStorageItem]) -> some View {
        CardSurface {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(group.title, systemImage: group.symbolName).font(.headline)
                    Spacer()
                    Text(RUFormat.bytes(items.reduce(0) { $0 + $1.sizeBytes }))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                ForEach(items) { item in
                    Divider()
                    row(item)
                }
            }
        }
    }

    private func row(_ item: DevStorageItem) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(item.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                if case .managedElsewhere(let hint) = item.removal {
                    Text(hint).font(.caption2).foregroundStyle(.orange).textSelection(.enabled)
                }
            }
            Spacer()
            if let age = item.ageDays {
                Text(age == 0 ? "сегодня" : "\(RUFormat.days(age)) назад")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            SizeText(bytes: item.sizeBytes, logicalBytes: item.logicalBytes)
                .frame(width: 140, alignment: .trailing)
            Button { revealInFinder(item.url) } label: { Image(systemName: "folder") }
                .help("Показать в Finder")
            Button("В Корзину") { pending = item }
                .disabled(!item.canDelete || store.isDeleting)
        }
        .controlSize(.small)
    }

    private func consequence(of item: DevStorageItem) -> String {
        switch item.removal {
        case .rebuildable: return "Данные появятся снова сами, когда понадобятся."
        case .needsReview: return item.group == .aiModels ? "Чтобы пользоваться моделью снова, её придётся скачать." : "Восстановить можно только из Корзины."
        case .managedElsewhere(let hint): return hint
        }
    }

    private func trash(_ item: DevStorageItem) {
        let targets = DevStorageService.removalTargets(for: item)
        guard !targets.isEmpty else {
            store.showToast("Не удалось понять, какие файлы модель делит с другими. Удалите её командой ollama rm")
            return
        }
        store.deleteSubpaths(targets, summary: "\(item.group.title): \(item.title)")
    }
}
