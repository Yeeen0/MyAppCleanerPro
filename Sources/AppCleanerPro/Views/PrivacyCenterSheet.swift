import SwiftUI
import AppKit
import ServiceManagement
import SharedCore

/// Local-only Privacy Center diagnostic preview for voluntary GitHub Issues.
/// Zero hidden telemetry, zero automatic uploads.
struct PrivacyCenterSheet: View {
    var store: ScannerStore
    let finderExtEnabled: Bool
    @Environment(\.dismiss) private var dismiss

    @State private var includeHardwareModel: Bool = true
    @State private var showJSON: Bool = false
    @State private var report: DiagnosticReport?
    @State private var generation: Int = 0
    @State private var builtGeneration: Int = -1
    @State private var copied: Bool = false

    private var isReportFresh: Bool {
        report != nil && builtGeneration == generation
    }

    private var previewText: String {
        guard let report, isReportFresh else { return "Формирование актуального локального отчёта..." }
        return showJSON ? report.toJSONString() : report.toMarkdown()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                AppArtworkView(id: "05-LocalSeal", fallbackSymbol: "hand.raised.shield.fill", size: 72)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Privacy Center · Локальная диагностика")
                        .font(.title3.weight(.bold))
                    Text("AppCleaner Pro не отправляет телеметрию и ничего не загружает автоматически. Вы сами видите и копируете отчёт.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            CardSurface(padding: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Toggle("Локальная история роста (Storage Replay · до 30 дней)", isOn: Binding(
                            get: { store.settings.storageTimelineEnabled },
                            set: { val in
                                store.setStorageTimelineEnabled(val)
                            }
                        ))
                        .font(.subheadline.weight(.medium))
                        Spacer()
                        if !store.timelineSnapshots.isEmpty {
                            Button("Очистить историю (\(store.timelineSnapshots.count))") {
                                store.clearStorageTimeline()
                            }
                            .controlSize(.small)
                        }
                    }
                    Text("Хранится только на вашем Mac (права 0600, обезличенные HMAC-ключи вместо имён папок). Очистка не затрагивает журнал возврата ⌘Z.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text("GitHub Issues — публичный трекер: всё, что вы вставите в форму, будет видно всем в интернете. В этот отчёт включён только строгий белый список технических полей — без имени пользователя, путей, серийного номера, UUID, списка приложений и сырых логов.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(10)
            .background(Color.orange.opacity(0.11), in: RoundedRectangle(cornerRadius: 10))

            HStack {
                Toggle("Включить модель Mac (hw.model, например MacBookPro18,1)", isOn: $includeHardwareModel)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                    .onChange(of: includeHardwareModel) { _, newValue in
                        // Synchronously strip hardwareModel immediately on opt-out so clipboard/preview can NEVER leak stale model (`#34`).
                        if !newValue {
                            report = report?.withoutHardwareModel()
                        }
                        regenerate()
                    }
                Spacer()
                Picker("", selection: $showJSON) {
                    Text("Markdown").tag(false)
                    Text("JSON").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 150)
            }

            ScrollView {
                Text(previewText)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .frame(minHeight: 240, maxHeight: 340)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.8))

            HStack(spacing: 8) {
                Button {
                    guard isReportFresh else { return }
                    copyToClipboard(previewText)
                    copied = true
                    store.showToast("Диагностический отчёт скопирован в буфер")
                } label: {
                    Label(copied ? "Скопировано" : "Скопировать", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!isReportFresh)

                Button {
                    guard isReportFresh else { return }
                    copyToClipboard(previewText)
                    if let url = DiagnosticReport.gitHubIssueURL(template: .bugReport) {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    Label("Bug Report", systemImage: "ladybug")
                }
                .disabled(!isReportFresh)

                Button {
                    guard isReportFresh else { return }
                    copyToClipboard(previewText)
                    if let url = DiagnosticReport.gitHubIssueURL(template: .smcHardwareReport) {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    Label("AppleSMC", systemImage: "battery.100percent.bolt")
                }
                .disabled(!isReportFresh)

                Button {
                    guard isReportFresh else { return }
                    copyToClipboard(previewText)
                    if let url = DiagnosticReport.gitHubIssueURL(template: .detectionReport) {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    Label("Детекция", systemImage: "sparkle.magnifyingglass")
                }
                .disabled(!isReportFresh)

                Spacer()
                Button("Закрыть") { dismiss() }
            }
        }
        .padding(20)
        .frame(width: 740)
        .onAppear { regenerate() }
    }

    private func regenerate() {
        copied = false
        generation += 1
        let myGen = generation
        let includeModel = includeHardwareModel
        let fda = store.hasFullDiskAccess
        let finderStatus: DiagnosticFeatureStatus = finderExtEnabled ? .enabled : .disabled
        let loginStatus: DiagnosticLoginItemStatus = switch SMAppService.mainApp.status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notRegistered: .notRegistered
        default: .unknown
        }
        let scanDur = store.lastScanDuration
        let rawErrs = [store.lastTrashError].compactMap { $0 }

        Task.detached(priority: .userInitiated) {
            let daemonInstalled = FileManager.default.fileExists(atPath: AppPaths.launchDaemonPlist)
            var daemonRunning = false
            var daemonProto: String?
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            if let data = try? Data(contentsOf: URL(fileURLWithPath: AppPaths.statusPath)),
               let status = try? decoder.decode(BatteryDaemonStatus.self, from: data) {
                let fresh = abs(status.updatedAt.timeIntervalSinceNow) < 120
                let alive = status.daemonPID > 1 && (kill(pid_t(status.daemonPID), 0) == 0 || errno == EPERM)
                daemonRunning = status.daemonRunning && (fresh || alive)
                daemonProto = status.daemonProtocolVersion
            }
            let built = DiagnosticReport.collectLocal(
                includeHardwareModel: includeModel,
                fullDiskAccess: fda,
                finderExtensionStatus: finderStatus,
                loginItemStatus: loginStatus,
                daemonInstalled: daemonInstalled,
                daemonRunning: daemonRunning,
                daemonProtocolVersion: daemonProto,
                scanDurationSeconds: scanDur,
                rawErrors: rawErrs
            )
            await MainActor.run {
                // Reject stale out-of-order detached generation (`#34`).
                guard myGen == generation else { return }
                report = built
                builtGeneration = myGen
            }
        }
    }
}
