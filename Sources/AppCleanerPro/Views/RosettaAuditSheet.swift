import SwiftUI
import SharedCore

/// Strictly read-only Intel / Rosetta 2 audit sheet across apps, nested helpers, plugins, and launch items.
/// Never modifies or strips universal binaries (which would break code signing and notarization).
struct RosettaAuditSheet: View {
    var store: ScannerStore
    @Environment(\.dismiss) private var dismiss

    @State private var report: RosettaAuditReport = .empty
    @State private var isScanning: Bool = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "cpu")
                    .font(.title2)
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Аудит Intel / Rosetta 2 (только чтение)")
                        .font(.title3.weight(.bold))
                    Text("Проверяет приложения, вложенные хелперы, плагины и фоновые демоны. Универсальные бинарники не урезаются, чтобы не ломать подпись macOS.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            Divider()

            if isScanning {
                LoadingRow(text: "Анализирую Mach-O заголовки приложений, плагинов и демонов...")
                    .frame(maxWidth: .infinity, minHeight: 240)
            } else {
                HStack(spacing: 14) {
                    statBox(
                        title: "Требуют Rosetta 2 (Intel-only)",
                        value: "\(report.totalIntelOnlyCount)",
                        color: report.totalIntelOnlyCount > 0 ? .orange : .green
                    )
                    statBox(
                        title: "Universal (x86_64 часть, справочно)",
                        value: RUFormat.bytes(report.totalUniversalIntelBytes),
                        color: .blue
                    )
                }

                List {
                    Section("Только Intel / требуют Rosetta 2 (\(report.intelOnly.count))") {
                        if report.intelOnly.isEmpty {
                            Text("Чисто: компонентов, требующих Rosetta 2, не обнаружено.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(report.intelOnly) { item in
                                findingRow(item)
                            }
                        }
                    }

                    if !report.universalWithIntel.isEmpty {
                        Section("Universal-приложения (работают нативно на Apple Silicon, \(report.universalWithIntel.count))") {
                            ForEach(report.universalWithIntel.prefix(40)) { item in
                                findingRow(item)
                            }
                        }
                    }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
                .frame(minHeight: 280, maxHeight: 400)
            }

            HStack {
                Text("Только чтение: AppCleaner Pro никогда не вырезает архитектуры из подписанных приложений.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Spacer()
                Button("Закрыть") { dismiss() }
            }
        }
        .padding(20)
        .frame(width: 700)
        .task {
            let apps = store.apps
            let result = await Task.detached(priority: .userInitiated) {
                RosettaAuditor.audit(apps: apps)
            }.value
            report = result
            isScanning = false
        }
    }

    private func statBox(title: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.system(size: 20, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(color)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    private func findingRow(_ item: RosettaAuditFinding) -> some View {
        HStack(spacing: 10) {
            FileIconView(path: item.url.path, size: 22)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(item.name).font(.subheadline.weight(.medium)).lineLimit(1)
                    Text(item.kind.rawValue)
                        .font(.system(size: 9, weight: .semibold))
                        .padding(.horizontal, 5).padding(.vertical, 1.5)
                        .foregroundStyle(item.requiresRosetta ? .orange : .secondary)
                        .background((item.requiresRosetta ? Color.orange : Color.secondary).opacity(0.14), in: Capsule())
                }
                Text(item.parentName.map { "\($0) · \(item.url.path)" } ?? item.url.path)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Text(RUFormat.bytes(item.intelBytes))
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(.secondary)
            Button { revealInFinder(item.url) } label: {
                Image(systemName: "folder")
            }
            .controlSize(.small)
            .help("Показать в Finder")
        }
    }
}
