import SwiftUI
import Charts
import SharedCore

/// Horizontal architectural power-flow diagram (Astra v4.0 `Power-Dark.png` / `Monitor-Light.png`):
/// Adapter → Mac System + branched Battery path with real-watts stroke weight, pause cut gap,
/// and a single event-driven `Path.trim` pulse when mode/sign changes (0% idle CPU).
struct PowerFlowCard: View {
    var battery: BatteryService

    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulseProgress: CGFloat = 1.0
    @State private var lastSignature: String = ""

    private var flowSignature: String {
        let f = battery.snapshot?.powerFlow
        let sign: Int = {
            guard let bw = f?.batteryWatts else { return 0 }
            if bw > 0.5 { return 1 }
            if bw < -0.5 { return -1 }
            return 0
        }()
        return "\(sign)-\(battery.smcState.chargingInhibited)-\(battery.isHeatPaused)-\((f?.adapterWatts ?? 0) > 0.5)"
    }

    var body: some View {
        let palette = AppPalette.resolve(scheme: scheme, contrast: contrast)
        let snap = battery.snapshot
        let flow = snap?.powerFlow
        let adapterActive = (flow?.adapterWatts ?? 0) > 0.5
        let batteryW = flow?.batteryWatts ?? 0
        let systemW = flow?.systemWatts ?? 0
        let charging = batteryW > 0.5
        let discharging = batteryW < -0.5
        let paused = battery.smcState.chargingInhibited && (snap?.externalConnected ?? false) && !charging && !discharging
        let lineWidth = CGFloat(1.5 + 4.0 * sqrt(min(abs(flow?.adapterWatts ?? systemW), 100.0) / 100.0))

        CardSurface(padding: 22) {
            VStack(spacing: 18) {
                if let flow {
                    GeometryReader { geo in
                        let w = geo.size.width
                        let leftX = w * 0.16
                        let midX = w * 0.50
                        let rightX = w * 0.84
                        let topY: CGFloat = 24
                        let branchX = leftX + (midX - leftX) * 0.58
                        let lowerY: CGFloat = 52

                        ZStack {
                            // Top bus: Adapter -> System
                            Path { p in
                                p.move(to: CGPoint(x: leftX + 28, y: topY))
                                p.addLine(to: CGPoint(x: midX - 28, y: topY))
                            }
                            .stroke(
                                adapterActive ? palette.actionFill : palette.hairline,
                                style: StrokeStyle(lineWidth: adapterActive ? max(2.2, lineWidth * 0.72) : 1.5, lineCap: .round)
                            )

                            // One-shot pulse trace on mode/sign transition (strictly event-driven)
                            if adapterActive && !reduceMotion && pulseProgress < 1.0 {
                                Path { p in
                                    p.move(to: CGPoint(x: leftX + 28, y: topY))
                                    p.addLine(to: CGPoint(x: midX - 28, y: topY))
                                }
                                .trim(from: max(0, pulseProgress - 0.18), to: min(1, pulseProgress))
                                .stroke(palette.evidence, style: StrokeStyle(lineWidth: 3.0, lineCap: .round))
                            }

                            // Junction dot on bus
                            if adapterActive {
                                Circle()
                                    .fill(palette.actionFill)
                                    .frame(width: 9, height: 9)
                                    .position(x: branchX, y: topY)
                            }

                            // Lower branch: Adapter/System <-> Battery
                            if paused {
                                // Signature v4.0 "Срез" pause gap with two ticks
                                let gapMid = branchX + (rightX - branchX) * 0.52
                                Path { p in
                                    p.move(to: CGPoint(x: branchX, y: topY + 4))
                                    p.addLine(to: CGPoint(x: branchX, y: lowerY))
                                    p.addLine(to: CGPoint(x: gapMid - 12, y: lowerY))
                                    p.move(to: CGPoint(x: gapMid - 12, y: lowerY - 6))
                                    p.addLine(to: CGPoint(x: gapMid - 12, y: lowerY + 6))

                                    p.move(to: CGPoint(x: gapMid + 12, y: lowerY - 6))
                                    p.addLine(to: CGPoint(x: gapMid + 12, y: lowerY + 6))
                                    p.move(to: CGPoint(x: gapMid + 12, y: lowerY))
                                    p.addLine(to: CGPoint(x: rightX, y: lowerY))
                                    p.addLine(to: CGPoint(x: rightX, y: topY + 20))
                                }
                                .stroke(palette.review, style: StrokeStyle(lineWidth: 2.0, lineCap: .round))
                            } else {
                                let branchColor: Color = charging ? palette.evidence : (discharging ? palette.review : palette.hairline)
                                Path { p in
                                    if charging || adapterActive {
                                        p.move(to: CGPoint(x: branchX, y: topY + 4))
                                        p.addLine(to: CGPoint(x: branchX, y: lowerY))
                                        p.addLine(to: CGPoint(x: rightX, y: lowerY))
                                        p.addLine(to: CGPoint(x: rightX, y: topY + 20))
                                    } else {
                                        // Battery -> System
                                        p.move(to: CGPoint(x: rightX, y: topY + 20))
                                        p.addLine(to: CGPoint(x: rightX, y: lowerY))
                                        p.addLine(to: CGPoint(x: midX, y: lowerY))
                                        p.addLine(to: CGPoint(x: midX, y: topY + 20))
                                    }
                                }
                                .stroke(branchColor, style: StrokeStyle(lineWidth: (charging || discharging) ? 2.2 : 1.5, lineCap: .round, lineJoin: .round))
                            }

                            // Nodes
                            Image(systemName: "powerplug")
                                .font(.system(size: 20, weight: .medium))
                                .foregroundStyle(adapterActive ? palette.actionInk : palette.muted)
                                .position(x: leftX, y: topY)

                            Image(systemName: "laptopcomputer")
                                .font(.system(size: 22, weight: .medium))
                                .foregroundStyle(palette.actionInk)
                                .position(x: midX, y: topY)

                            Image(systemName: battery.isHeatPaused ? "thermometer.high" : (charging ? "battery.100percent.bolt" : "battery.75percent"))
                                .font(.system(size: 20, weight: .medium))
                                .foregroundStyle(battery.isHeatPaused ? palette.review : (charging ? palette.evidence : (discharging ? palette.review : palette.muted)))
                                .position(x: rightX, y: topY)
                        }
                    }
                    .frame(height: 62)

                    HStack(alignment: .top, spacing: 0) {
                        metricColumn(
                            label: "Адаптер",
                            value: String(format: "%.0f Вт", flow.adapterWatts),
                            color: palette.ink
                        )
                        metricColumn(
                            label: flow.isMeasured ? "Система" : "Система (≈ по балансу)",
                            value: String(format: "%.0f Вт", flow.systemWatts),
                            color: palette.ink
                        )
                        metricColumn(
                            label: batteryLabel(batteryW: batteryW, paused: paused),
                            value: signedWatts(batteryW),
                            color: charging ? palette.evidence : (discharging ? palette.review : palette.ink)
                        )
                    }

                    HStack(spacing: 8) {
                        let sourceLabel = (snap?.externalConnected ?? false) ? "Питание от сети" : "Работа от батареи"
                        Text(sourceLabel)
                        if let temp = snap?.temperatureCelsius, temp > 0 {
                            Text("·")
                            Text(String(format: "%.1f °C", temp)).monospacedDigit()
                        }
                        if battery.isHeatPaused {
                            Text("· Тепловая пауза (возобновится при \(Int(battery.config.heatLimitCelsius - BatteryLimiterEngine.heatHysteresisCelsius)) °C)")
                                .foregroundStyle(palette.review)
                        }
                    }
                    .font(DesignMetrics.metaFont)
                    .foregroundStyle(palette.muted)
                } else {
                    HStack(spacing: 12) {
                        Image(systemName: "bolt.slash").font(.title3).foregroundStyle(palette.muted)
                        Text("Мощность недоступна — этот Mac не передаёт текущие ватты адаптера.")
                            .font(.subheadline)
                            .foregroundStyle(palette.muted)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .onChange(of: flowSignature) { _, next in
            guard next != lastSignature else { return }
            lastSignature = next
            guard !reduceMotion && !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
            let watts = abs(battery.snapshot?.powerFlow?.adapterWatts ?? 20)
            let ms = max(210.0, min(520.0, 520.0 - 50.0 * log2(1.0 + watts)))
            pulseProgress = 0.0
            withAnimation(.easeOut(duration: ms / 1000.0)) {
                pulseProgress = 1.0
            }
        }
    }

    private func metricColumn(label: String, value: String, color: Color) -> some View {
        VStack(spacing: 4) {
            Text(label)
                .font(DesignMetrics.metaFont)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 20, weight: .semibold).monospacedDigit())
                .foregroundStyle(color)
        }
        .frame(maxWidth: .infinity)
    }

    private func batteryLabel(batteryW: Double, paused: Bool) -> String {
        if battery.isHeatPaused { return "Тепловая пауза" }
        if paused { return "Батарея на паузе" }
        if batteryW > 0.5 { return "Батарея" }
        if batteryW < -0.5 { return "Разряд батареи" }
        return "Батарея"
    }

    private func signedWatts(_ w: Double) -> String {
        if abs(w) < 0.5 { return "0 Вт" }
        return String(format: "%+.0f Вт", w)
    }
}

/// Real-dot history chart with 7/30/90 day window and honest gap splitting when >12h are missing.
struct BatteryHistoryCard: View {
    var battery: BatteryService

    private enum Metric: String, CaseIterable, Identifiable {
        case charge = "Заряд"
        case temperature = "Температура"
        case health = "Ёмкость"
        var id: String { rawValue }

        var unit: String { self == .temperature ? "°C" : "%" }

        func value(_ sample: BatteryHistorySample) -> Double {
            switch self {
            case .charge: return Double(sample.stateOfCharge)
            case .temperature: return sample.temperatureCelsius
            case .health: return sample.preciseHealth
            }
        }
    }

    private enum Period: Int, CaseIterable, Identifiable {
        case days7 = 7
        case days30 = 30
        case days90 = 90
        var id: Int { rawValue }
        var title: String { "\(rawValue) дней" }
    }

    private struct ChartPoint: Identifiable {
        let id: Date
        let date: Date
        let value: Double
        let segmentID: Int
    }

    @State private var metric: Metric = .charge
    @State private var period: Period = .days7
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var points: [ChartPoint] {
        let cutoff = Date().addingTimeInterval(-Double(period.rawValue) * 86_400)
        let filtered = battery.history.filter { $0.date >= cutoff }.sorted { $0.date < $1.date }
        var result: [ChartPoint] = []
        var segment = 0
        var prevDate: Date?
        for sample in filtered {
            if let prev = prevDate, sample.date.timeIntervalSince(prev) > 12 * 3600 {
                segment += 1
            }
            result.append(ChartPoint(id: sample.date, date: sample.date, value: metric.value(sample), segmentID: segment))
            prevDate = sample.date
        }
        return result
    }

    var body: some View {
        let palette = AppPalette.resolve(scheme: scheme, contrast: contrast)
        let pts = points

        CardSurface(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Picker("", selection: $metric) {
                        ForEach(Metric.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 240)

                    Spacer()

                    Picker("", selection: $period) {
                        ForEach(Period.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .frame(width: 98)
                }

                if pts.count < 2 {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("История пока собирается")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(palette.ink)
                        Text("Одно измерение записывается каждые 6 часов (до 90 дней). График появится после второго замера — устанавливать фоновый сервис для этого не нужно.")
                            .font(DesignMetrics.metaFont)
                            .foregroundStyle(palette.muted)
                    }
                    .frame(minHeight: 150, alignment: .center)
                } else {
                    let values = pts.map(\.value)
                    let low = metric == .charge ? 0.0 : max(0, (values.min() ?? 0) - max(0.5, ((values.max() ?? 100) - (values.min() ?? 0)) * 0.2))
                    let high = metric == .charge ? 100.0 : (values.max() ?? 100) + max(0.5, ((values.max() ?? 100) - (values.min() ?? 0)) * 0.2)
                    let lineColor = metric == .temperature ? palette.review : palette.evidence

                    Chart(pts) { point in
                        LineMark(
                            x: .value("Дата", point.date),
                            y: .value(metric.rawValue, point.value),
                            series: .value("Серия", point.segmentID)
                        )
                        .foregroundStyle(lineColor)
                        .lineStyle(StrokeStyle(lineWidth: 2, lineJoin: .round))

                        PointMark(
                            x: .value("Дата", point.date),
                            y: .value(metric.rawValue, point.value)
                        )
                        .symbolSize(24)
                        .foregroundStyle(lineColor)
                    }
                    .chartYScale(domain: low...high)
                    .chartYAxis {
                        AxisMarks(position: .trailing) { val in
                            AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(palette.hairline)
                            AxisValueLabel {
                                if let d = val.as(Double.self) {
                                    Text(metric == .health ? String(format: "%.1f%@", d, metric.unit) : "\(Int(d.rounded()))\(metric.unit)")
                                        .font(.system(size: 10).monospacedDigit())
                                        .foregroundStyle(palette.muted)
                                }
                            }
                        }
                    }
                    .frame(height: 168)
                }
            }
        }
    }
}

struct HeatProtectionControl: View {
    var battery: BatteryService

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(
                get: { battery.config.heatProtectionEnabled },
                set: { value in battery.updateConfig { $0.heatProtectionEnabled = value } }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Не заряжать горячую батарею")
                        .font(.subheadline.weight(.medium))
                    Text("Зарядка встаёт на паузу выше порога и продолжается, когда батарея остынет на 3 °C. При заряде до 10% не действует.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if battery.config.heatProtectionEnabled {
                HStack {
                    Text("Порог").font(.caption).foregroundStyle(.secondary)
                    Slider(
                        value: Binding(
                            get: { battery.config.heatLimitCelsius },
                            set: { value in battery.updateConfig { $0.heatLimitCelsius = value.rounded() } }
                        ),
                        in: BatteryLimitConfig.heatLimitRange, step: 1
                    )
                    .frame(maxWidth: 240)
                    Text(String(format: "%.0f °C", battery.config.heatLimitCelsius))
                        .font(.caption.weight(.semibold).monospacedDigit())
                    if let now = battery.snapshot?.temperatureCelsius, now > 0 {
                        Text(String(format: "сейчас %.1f °C", now)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.leading, 20)
            }
        }
    }
}

struct MenuBarLabel: View {
    var battery: BatteryService

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
            if let pct = battery.snapshot?.currentCapacity {
                Text("\(pct)%").monospacedDigit()
            }
        }
    }

    private var icon: String {
        if battery.smcState.chargingInhibited { return "bolt.slash.fill" }
        if battery.snapshot?.isCharging == true { return "bolt.fill" }
        return "battery.75"
    }
}
