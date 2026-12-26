import SwiftUI
import AppKit
import SharedCore

/// Paired 2×60s power-source comparison ("Почему Mac разряжается от сети?", `P2.1`).
/// Strictly read-only (zero SMC writes), works identically in Advanced SMC and Observation modes,
/// and cancels immediately on close, hide, sleep, or Low Power Mode.
struct PowerComparisonSheet: View {
    var battery: BatteryService
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    private enum ActivePass: Equatable {
        case none, passA, passB
    }

    @State private var labelA: String = "Источник A (MagSafe / адаптер)"
    @State private var labelB: String = "Источник B (USB-C / монитор)"
    @State private var activePass: ActivePass = .none
    @State private var elapsedSeconds: Int = 0
    @State private var samplesA: [PowerSample] = []
    @State private var samplesB: [PowerSample] = []
    @State private var resultA: PowerPassResult?
    @State private var resultB: PowerPassResult?
    @State private var cancelReason: String?
    @State private var samplingTask: Task<Void, Never>?
    @State private var sleepObserver: NSObjectProtocol?
    @State private var lpmObserver: NSObjectProtocol?

    private var comparisonReport: PowerComparisonReport? {
        guard let a = resultA, let b = resultB else { return nil }
        return PowerComparisonAnalyzer.compare(passA: a, passB: b)
    }

    var body: some View {
        let palette = AppPalette.resolve(scheme: scheme, contrast: contrast)

        VStack(alignment: .leading, spacing: 16) {
            // Header
            HStack(alignment: .center, spacing: 14) {
                AppArtworkView(id: "14-PowerCompare", fallbackSymbol: "bolt.horizontal.circle", size: 62)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Сравнение источников питания")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(palette.ink)
                    Text("Два замера по 60 секунд при одинаковой нагрузке покажут, сколько ватт реально отдаёт каждый адаптер и добирает ли Mac энергию из батареи. Только чтение, без записи в SMC.")
                        .font(.caption)
                        .foregroundStyle(palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button {
                    stopSampling(reason: nil)
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title2)
                        .foregroundStyle(palette.muted)
                }
                .buttonStyle(.plain)
            }

            if let cancelReason {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle.fill").foregroundStyle(palette.review)
                    Text(cancelReason).font(.caption).foregroundStyle(palette.ink)
                    Spacer()
                }
                .padding(10)
                .background(palette.review.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }

            // Two passes side by side
            HStack(alignment: .top, spacing: 14) {
                passCard(
                    pass: .passA,
                    label: $labelA,
                    samples: samplesA,
                    result: resultA,
                    palette: palette
                )
                passCard(
                    pass: .passB,
                    label: $labelB,
                    samples: samplesB,
                    result: resultB,
                    palette: palette
                )
            }

            if let report = comparisonReport {
                reportCard(report, palette: palette)
            }

            HStack {
                if resultA != nil || resultB != nil {
                    Button("Сбросить замеры") {
                        stopSampling(reason: nil)
                        samplesA = []
                        samplesB = []
                        resultA = nil
                        resultB = nil
                        cancelReason = nil
                    }
                    .disabled(activePass != .none)
                }
                Spacer()
                Button("Закрыть") {
                    stopSampling(reason: nil)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 740)
        .background(CanvasBackground())
        .onAppear { installSafetyObservers() }
        .onDisappear {
            stopSampling(reason: nil)
            removeSafetyObservers()
        }
    }

    private func passCard(
        pass: ActivePass,
        label: Binding<String>,
        samples: [PowerSample],
        result: PowerPassResult?,
        palette: AppPalette
    ) -> some View {
        let isRunning = activePass == pass
        let canStart = activePass == .none

        return CardSurface(padding: 14, highlightColor: isRunning ? palette.actionFill : nil) {
            VStack(alignment: .leading, spacing: 10) {
                TextField("Название источника", text: label)
                    .textFieldStyle(.roundedBorder)
                    .disabled(isRunning)

                if isRunning {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Идёт замер: \(elapsedSeconds) / 60 с")
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(palette.actionInk)
                            Spacer()
                            Text("\(samples.count) точек")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(palette.muted)
                        }
                        ProgressView(value: Double(elapsedSeconds), total: 60.0)
                            .tint(palette.actionFill)

                        if let latest = samples.last {
                            HStack(spacing: 12) {
                                miniMetric("Адаптер", String(format: "%.1f Вт", latest.adapterWatts), palette: palette)
                                miniMetric("Система", String(format: "%.1f Вт", latest.systemWatts), palette: palette)
                                miniMetric("Батарея", String(format: "%+.1f Вт", latest.batteryWatts), palette: palette)
                            }
                        }

                        HStack {
                            if elapsedSeconds >= Int(PowerPassResult.minimumValidDurationSeconds),
                               samples.count >= PowerPassResult.minimumValidSamples {
                                Button("Завершить сейчас") { finishPassEarly(pass) }
                                    .controlSize(.small)
                                    .buttonStyle(.borderedProminent)
                            }
                            Button("Остановить") { stopSampling(reason: "Замер остановлен вручную.") }
                                .controlSize(.small)
                        }
                    }
                } else if let result {
                    VStack(alignment: .leading, spacing: 6) {
                        metricRow("Адаптер (медиана)", String(format: "%.1f Вт (IQR %.1f)", result.adapter.median, result.adapter.iqr), palette: palette)
                        metricRow("Нагрузка Mac", String(format: "%.1f Вт (IQR %.1f)", result.system.median, result.system.iqr), palette: palette)
                        metricRow("Батарея", String(format: "%+.1f Вт", result.battery.median), palette: palette)
                        if let neg = result.negotiatedAdapterWatts, neg > 0 {
                            metricRow("USB-PD профиль", "\(neg) Вт", palette: palette)
                        }
                        Text(result.telemetryNote)
                            .font(.caption2)
                            .foregroundStyle(palette.muted)

                        Button("Перемерить (60 с)") { startPass(pass) }
                            .controlSize(.small)
                            .disabled(!canStart)
                    }
                } else {
                    Text("Подключите нужный адаптер, держите ту же нагрузку и запустите 60-секундный замер.")
                        .font(.caption)
                        .foregroundStyle(palette.muted)
                        .fixedSize(horizontal: false, vertical: true)

                    Button {
                        startPass(pass)
                    } label: {
                        Label("Начать замер (60 с)", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .disabled(!canStart)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func reportCard(_ report: PowerComparisonReport, palette: AppPalette) -> some View {
        let tint: Color = switch report.kind {
        case .comparable: palette.evidence
        case .underpoweredAdapter: palette.irreversible
        case .autoDischargeActive, .loadMismatch, .insufficientData: palette.review
        }
        return CardSurface(padding: 16, highlightColor: tint) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: report.kind == .comparable ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(tint)
                    Text(report.headline)
                        .font(.headline)
                        .foregroundStyle(palette.ink)
                }
                Text(report.explanation)
                    .font(.subheadline)
                    .foregroundStyle(palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func miniMetric(_ title: String, _ value: String, palette: AppPalette) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.caption2).foregroundStyle(palette.muted)
            Text(value).font(.caption.weight(.semibold).monospacedDigit()).foregroundStyle(palette.ink)
        }
    }

    private func metricRow(_ label: String, _ value: String, palette: AppPalette) -> some View {
        HStack {
            Text(label).font(.caption).foregroundStyle(palette.muted)
            Spacer()
            Text(value).font(.caption.weight(.semibold).monospacedDigit()).foregroundStyle(palette.ink)
        }
    }

    // MARK: - Read-only Sampling Loop

    private func startPass(_ pass: ActivePass) {
        if ProcessInfo.processInfo.isLowPowerModeEnabled {
            cancelReason = "Режим энергосбережения macOS активен — замер питания приостановлен, чтобы не искажать результаты."
            return
        }
        stopSampling(reason: nil)
        cancelReason = nil
        activePass = pass
        elapsedSeconds = 0
        if pass == .passA {
            samplesA = []
            resultA = nil
        } else {
            samplesB = []
            resultB = nil
        }

        let targetSeconds = Int(PowerPassResult.recommendedDurationSeconds)
        samplingTask = Task { @MainActor in
            for second in 0...targetSeconds {
                guard !Task.isCancelled else { return }
                if ProcessInfo.processInfo.isLowPowerModeEnabled {
                    stopSampling(reason: "Включён режим энергосбережения macOS — замер остановлен.")
                    return
                }
                let snap = await Task.detached(priority: .utility) { BatteryTelemetry.read() }.value
                guard !Task.isCancelled else { return }
                if let snap {
                    let sample = PowerSample.from(
                        snapshot: snap,
                        adapterInhibited: battery.smcState.adapterInhibited,
                        chargingInhibited: battery.smcState.chargingInhibited
                    )
                    if pass == .passA { samplesA.append(sample) } else { samplesB.append(sample) }
                }
                elapsedSeconds = second
                if second == targetSeconds { break }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            guard !Task.isCancelled else { return }
            completePass(pass)
        }
    }

    private func finishPassEarly(_ pass: ActivePass) {
        samplingTask?.cancel()
        samplingTask = nil
        completePass(pass)
    }

    private func completePass(_ pass: ActivePass) {
        if pass == .passA {
            resultA = PowerComparisonAnalyzer.summarize(label: labelA.isEmpty ? "Источник A" : labelA, samples: samplesA)
        } else if pass == .passB {
            resultB = PowerComparisonAnalyzer.summarize(label: labelB.isEmpty ? "Источник B" : labelB, samples: samplesB)
        }
        activePass = .none
        samplingTask = nil
    }

    private func stopSampling(reason: String?) {
        samplingTask?.cancel()
        samplingTask = nil
        activePass = .none
        if let reason { cancelReason = reason }
    }

    private func installSafetyObservers() {
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                stopSampling(reason: "Mac перешёл в сон — замер питания остановлен.")
            }
        }
        lpmObserver = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                if ProcessInfo.processInfo.isLowPowerModeEnabled && activePass != .none {
                    stopSampling(reason: "Включён режим энергосбережения macOS — замер остановлен.")
                }
            }
        }
    }

    private func removeSafetyObservers() {
        if let sleepObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver)
            self.sleepObserver = nil
        }
        if let lpmObserver {
            NotificationCenter.default.removeObserver(lpmObserver)
            self.lpmObserver = nil
        }
    }
}
