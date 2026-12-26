import SwiftUI
import AppKit
import Observation
import SharedCore

/// Single idempotent lifecycle owner for a Power Comparison sheet (`#29`).
/// Uses monotonic `ContinuousClock`, guards every `await` with `sessionID`, guarantees zero leaked observers,
/// and stops cleanly on sleep, Low Power Mode, app hide, window close/miniaturize/occlusion, or mid-pass AC change.
@MainActor
@Observable
final class PowerComparisonSessionController {
    enum ActivePass: Equatable {
        case none, passA, passB
    }

    var activePass: ActivePass = .none
    var elapsedSeconds: Int = 0
    var samplesA: [PowerSample] = []
    var samplesB: [PowerSample] = []
    var resultA: PowerPassResult?
    var resultB: PowerPassResult?
    var cancelReason: String?

    @ObservationIgnored private var samplingTask: Task<Void, Never>?
    @ObservationIgnored private var activeSessionID: UUID?
    @ObservationIgnored private var passStartInstant: ContinuousClock.Instant?
    @ObservationIgnored private var workspaceTokens: [NSObjectProtocol] = []
    @ObservationIgnored private var defaultCenterTokens: [NSObjectProtocol] = []
    @ObservationIgnored private weak var observedWindow: NSWindow?

    var activeObserverCount: Int { workspaceTokens.count + defaultCenterTokens.count }

    deinit {
        samplingTask?.cancel()
        for t in workspaceTokens { NSWorkspace.shared.notificationCenter.removeObserver(t) }
        for t in defaultCenterTokens { NotificationCenter.default.removeObserver(t) }
    }

    func installObservers(for window: NSWindow?) {
        // Idempotent: always tear down prior tokens before installing so repeated calls never accumulate observers (`#29`).
        removeObservers()
        observedWindow = window

        workspaceTokens.append(
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.willSleepNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.stopSampling(reason: "Mac перешёл в сон — замер питания остановлен.")
                }
            }
        )

        defaultCenterTokens.append(
            NotificationCenter.default.addObserver(
                forName: .NSProcessInfoPowerStateDidChange,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self, ProcessInfo.processInfo.isLowPowerModeEnabled, self.activePass != .none else { return }
                    self.stopSampling(reason: "Включён режим энергосбережения macOS — замер остановлен.")
                }
            }
        )

        defaultCenterTokens.append(
            NotificationCenter.default.addObserver(
                forName: NSApplication.didHideNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.activePass != .none else { return }
                    self.stopSampling(reason: "Приложение скрыто — замер питания остановлен.")
                }
            }
        )

        if let window {
            defaultCenterTokens.append(
                NotificationCenter.default.addObserver(
                    forName: NSWindow.willCloseNotification,
                    object: window,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in self?.stopSampling(reason: nil) }
                }
            )
            defaultCenterTokens.append(
                NotificationCenter.default.addObserver(
                    forName: NSWindow.didMiniaturizeNotification,
                    object: window,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in
                        guard let self, self.activePass != .none else { return }
                        self.stopSampling(reason: "Окно свёрнуто — замер питания остановлен.")
                    }
                }
            )
            defaultCenterTokens.append(
                NotificationCenter.default.addObserver(
                    forName: NSWindow.didChangeOcclusionStateNotification,
                    object: window,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in
                        guard let self, self.activePass != .none else { return }
                        if let w = self.observedWindow, !w.occlusionState.contains(.visible) {
                            self.stopSampling(reason: "Окно перекрыто или скрыто — замер питания остановлен.")
                        }
                    }
                }
            )
        }
    }

    func removeObservers() {
        for t in workspaceTokens { NSWorkspace.shared.notificationCenter.removeObserver(t) }
        workspaceTokens.removeAll()
        for t in defaultCenterTokens { NotificationCenter.default.removeObserver(t) }
        defaultCenterTokens.removeAll()
        observedWindow = nil
    }

    func reset() {
        stopSampling(reason: nil)
        samplesA = []
        samplesB = []
        resultA = nil
        resultB = nil
        cancelReason = nil
    }

    func startPass(_ pass: ActivePass, label: String, battery: BatteryService) {
        if ProcessInfo.processInfo.isLowPowerModeEnabled {
            cancelReason = "Режим энергосбережения macOS активен — замер питания приостановлен, чтобы не искажать результаты."
            return
        }
        stopSampling(reason: nil)
        let sessionID = UUID()
        activeSessionID = sessionID
        cancelReason = nil
        activePass = pass
        elapsedSeconds = 0
        let clock = ContinuousClock()
        let startInstant = clock.now
        passStartInstant = startInstant
        if pass == .passA {
            samplesA = []
            resultA = nil
        } else {
            samplesB = []
            resultB = nil
        }

        let targetDuration = PowerPassResult.recommendedDurationSeconds
        samplingTask = Task { @MainActor [weak self] in
            var initialExternal: Bool?
            var initialNegotiated: Int?

            while !Task.isCancelled {
                guard let self, self.activeSessionID == sessionID else { return }
                if ProcessInfo.processInfo.isLowPowerModeEnabled {
                    self.stopSampling(reason: "Включён режим энергосбережения macOS — замер остановлен.")
                    return
                }
                if let w = self.observedWindow, !w.occlusionState.contains(.visible) {
                    self.stopSampling(reason: "Окно скрыто — замер питания остановлен.")
                    return
                }

                let snap = await Task.detached(priority: .utility) { BatteryTelemetry.read() }.value
                guard !Task.isCancelled, self.activeSessionID == sessionID else { return }

                let elapsed = Self.seconds(from: startInstant.duration(to: clock.now))
                self.elapsedSeconds = min(Int(targetDuration), Int(elapsed.rounded(.down)))

                if let snap {
                    // Stop cleanly if AC connection or USB-PD adapter profile changes mid-pass (`#29`).
                    if let prevExt = initialExternal {
                        if snap.externalConnected != prevExt {
                            self.stopSampling(reason: "Подключение к сети изменилось во время замера — проход остановлен.")
                            return
                        }
                        if let prevNeg = initialNegotiated, let currNeg = snap.adapterWatts, prevNeg > 0, currNeg > 0, currNeg != prevNeg {
                            self.stopSampling(reason: "Изменился профиль адаптера (\(prevNeg) → \(currNeg) Вт) во время замера — проход остановлен.")
                            return
                        }
                    } else {
                        initialExternal = snap.externalConnected
                        initialNegotiated = snap.adapterWatts
                    }

                    let sample = PowerSample.from(
                        snapshot: snap,
                        adapterInhibited: battery.smcState.adapterInhibited,
                        chargingInhibited: battery.smcState.chargingInhibited,
                        autoDischargeConfigured: battery.config.enabled && battery.config.allowDischargeToLimit
                    )
                    if pass == .passA { self.samplesA.append(sample) } else { self.samplesB.append(sample) }
                }

                if elapsed >= targetDuration {
                    break
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            guard !Task.isCancelled, let self, self.activeSessionID == sessionID else { return }
            self.completePass(pass, label: label)
        }
    }

    func finishPassEarly(_ pass: ActivePass, label: String) {
        samplingTask?.cancel()
        samplingTask = nil
        activeSessionID = nil
        completePass(pass, label: label)
    }

    private func completePass(_ pass: ActivePass, label: String) {
        let monotonicElapsed: TimeInterval? = passStartInstant.map { Self.seconds(from: $0.duration(to: ContinuousClock.now)) }
        if pass == .passA {
            resultA = PowerComparisonAnalyzer.summarize(
                label: label.isEmpty ? "Источник A" : label,
                samples: samplesA,
                monotonicDurationSeconds: monotonicElapsed
            )
        } else if pass == .passB {
            resultB = PowerComparisonAnalyzer.summarize(
                label: label.isEmpty ? "Источник B" : label,
                samples: samplesB,
                monotonicDurationSeconds: monotonicElapsed
            )
        }
        activePass = .none
        activeSessionID = nil
        passStartInstant = nil
        samplingTask = nil
    }

    func stopSampling(reason: String?) {
        samplingTask?.cancel()
        samplingTask = nil
        activeSessionID = nil
        passStartInstant = nil
        activePass = .none
        if let reason { cancelReason = reason }
    }

    private static func seconds(from duration: Duration) -> TimeInterval {
        let comps = duration.components
        return Double(comps.seconds) + Double(comps.attoseconds) / 1e18
    }
}

/// Helper NSViewRepresentable to capture the exact `NSWindow` hosting the sheet (`#29`).
private struct SheetWindowResolver: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { onWindow(v.window) }
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if let w = nsView.window {
            DispatchQueue.main.async { onWindow(w) }
        }
    }
}

/// Paired 2×60s power-source comparison ("Почему Mac разряжается от сети?", `P2.1`, `#28`, `#29`).
/// Strictly read-only (zero SMC writes), works identically in Advanced SMC and Observation modes.
struct PowerComparisonSheet: View {
    var battery: BatteryService
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    @State private var labelA: String = "Источник A (MagSafe / адаптер)"
    @State private var labelB: String = "Источник B (USB-C / монитор)"
    @State private var controller = PowerComparisonSessionController()

    private var comparisonReport: PowerComparisonReport? {
        guard let a = controller.resultA, let b = controller.resultB else { return nil }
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
                    controller.stopSampling(reason: nil)
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title2)
                        .foregroundStyle(palette.muted)
                }
                .buttonStyle(.plain)
            }

            if let cancelReason = controller.cancelReason {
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
                    samples: controller.samplesA,
                    result: controller.resultA,
                    palette: palette
                )
                passCard(
                    pass: .passB,
                    label: $labelB,
                    samples: controller.samplesB,
                    result: controller.resultB,
                    palette: palette
                )
            }

            if let report = comparisonReport {
                reportCard(report, palette: palette)
            }

            HStack {
                if controller.resultA != nil || controller.resultB != nil {
                    Button("Сбросить замеры") {
                        controller.reset()
                    }
                    .disabled(controller.activePass != .none)
                }
                Spacer()
                Button("Закрыть") {
                    controller.stopSampling(reason: nil)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 740)
        .background(CanvasBackground())
        .background(SheetWindowResolver { window in
            controller.installObservers(for: window)
        })
        .onDisappear {
            controller.stopSampling(reason: nil)
            controller.removeObservers()
        }
    }

    private func passCard(
        pass: PowerComparisonSessionController.ActivePass,
        label: Binding<String>,
        samples: [PowerSample],
        result: PowerPassResult?,
        palette: AppPalette
    ) -> some View {
        let isRunning = controller.activePass == pass
        let canStart = controller.activePass == .none

        return CardSurface(padding: 14, highlightColor: isRunning ? palette.actionFill : nil) {
            VStack(alignment: .leading, spacing: 10) {
                TextField("Название источника", text: label)
                    .textFieldStyle(.roundedBorder)
                    .disabled(isRunning)

                if isRunning {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Идёт замер: \(controller.elapsedSeconds) / 60 с")
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(palette.actionInk)
                            Spacer()
                            Text("\(samples.count) точек")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(palette.muted)
                        }
                        ProgressView(value: Double(controller.elapsedSeconds), total: 60.0)
                            .tint(palette.actionFill)

                        if let latest = samples.last {
                            HStack(spacing: 12) {
                                miniMetric("Адаптер", String(format: "%.1f Вт", latest.adapterWatts), palette: palette)
                                miniMetric("Система", String(format: "%.1f Вт", latest.systemWatts), palette: palette)
                                miniMetric("Батарея", String(format: "%+.1f Вт", latest.batteryWatts), palette: palette)
                            }
                        }

                        HStack {
                            if controller.elapsedSeconds >= Int(PowerPassResult.minimumValidDurationSeconds),
                               samples.count >= PowerPassResult.minimumValidSamples {
                                Button("Завершить сейчас") {
                                    controller.finishPassEarly(pass, label: label.wrappedValue)
                                }
                                .controlSize(.small)
                                .buttonStyle(.borderedProminent)
                            }
                            Button("Остановить") {
                                controller.stopSampling(reason: "Замер остановлен вручную.")
                            }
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

                        Button("Перемерить (60 с)") {
                            controller.startPass(pass, label: label.wrappedValue, battery: battery)
                        }
                        .controlSize(.small)
                        .disabled(!canStart)
                    }
                } else {
                    Text("Подключите нужный адаптер, держите ту же нагрузку и запустите 60-секундный замер.")
                        .font(.caption)
                        .foregroundStyle(palette.muted)
                        .fixedSize(horizontal: false, vertical: true)

                    Button {
                        controller.startPass(pass, label: label.wrappedValue, battery: battery)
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
}
