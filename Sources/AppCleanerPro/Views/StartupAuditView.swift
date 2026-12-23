import SwiftUI
import SharedCore

struct StartupAuditView: View {
    @Bindable var service: StartupAuditService

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ScreenHeader(
                    title: "Кто запускается сам",
                    subtitle: "Агенты, демоны и помощники с проверкой подписи. Подозрительные стоят первыми. Отключение обратимо: файл остаётся на месте."
                ) {
                    HStack {
                        Button("Объекты входа в Настройках") { SystemSettings.openLoginItems() }
                        Button { service.load() } label: { Label("Проверить снова", systemImage: "arrow.clockwise") }
                            .disabled(service.isLoading)
                    }
                }
                if let error = service.lastError {
                    CardSurface(padding: 12, highlightColor: .red) { Text(error).font(.subheadline) }
                }
                CardSurface {
                    VStack(alignment: .leading, spacing: 10) {
                        if service.items.isEmpty {
                            if service.isLoading || !service.hasLoaded {
                                LoadingRow(text: "Проверяю подписи...")
                            } else {
                                EmptyNote(icon: "checkmark.shield", text: "Сторонних программ в автозапуске нет.")
                            }
                        } else {
                            summary
                            ForEach(service.items) { item in
                                Divider()
                                row(item)
                            }
                        }
                    }
                }
            }
            .padding(20)
        }
        .onAppear { if !service.hasLoaded { service.load() } }
    }

    private var summary: some View {
        let suspicious = service.items.filter { $0.imitatesApple || $0.trust.tone == .danger }.count
        return HStack(spacing: 8) {
            Image(systemName: suspicious == 0 ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                .foregroundStyle(suspicious == 0 ? .green : .orange)
            Text(suspicious == 0
                 ? "Всего \(RUFormat.items(service.items.count)), все подписаны"
                 : "Всего \(RUFormat.items(service.items.count)), обратите внимание на \(suspicious)")
                .font(.headline)
        }
    }

    private func row(_ item: PersistenceItem) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.label).font(.subheadline.weight(.semibold)).lineLimit(1)
                    if item.kind != .cron {
                        TagPill(tag: SmartTag(text: item.trust.title, icon: "signature", tone: item.trust.tone))
                            .help(item.trust.explanation)
                    }
                    if item.imitatesApple {
                        TagPill(tag: SmartTag(text: "Имя как у Apple", icon: "theatermasks.fill", tone: .danger))
                            .help("Название начинается с com.apple., но программа не системная. Так маскируются вредоносные программы.")
                    }
                }
                Text(item.kind.title + (item.runsAtLoad ? " · запускается при входе" : ""))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let executable = item.executable {
                    Text(executable)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }
            Spacer()
            if let url = item.fileURL {
                Button { revealInFinder(url) } label: { Image(systemName: "folder") }
                    .controlSize(.small)
                    .help("Показать файл автозапуска в Finder")
            }
            if service.busyID == item.id {
                ProgressView().scaleEffect(0.6).frame(width: 44)
            } else if item.canToggle {
                Toggle("", isOn: Binding(
                    get: { !item.isDisabled },
                    set: { service.setEnabled($0, item: item) }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .disabled(service.busyID != nil)
                .accessibilityLabel("Автозапуск \(item.label)")
            } else {
                Image(systemName: "lock.fill")
                    .foregroundStyle(.tertiary)
                    .frame(width: 44)
                    .help("Работает с правами root. Управляйте им в самой программе или в Настройках macOS.")
            }
        }
    }
}
