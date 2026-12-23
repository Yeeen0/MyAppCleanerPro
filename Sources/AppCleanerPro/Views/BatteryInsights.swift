import SwiftUI
import Charts
import SharedCore

/// Adapter → Mac and battery, in watts.
struct PowerFlowCard: View {
    var battery: BatteryService

    var body: some View {
        CardSurface {
            VStack(alignment: .leading, spacing: 12) {
                Label("Куда идёт энергия", systemImage: "arrow.triangle.branch").font(.headline)
                if let flow = battery.snapshot?.powerFlow {
                    HStack(spacing: 14) {
                        node("Адаптер", watts: flow.adapterWatts, icon: "powerplug.fill", color: .green, isActive: flow.adapterWatts > 0.1)
                        arrow(isActive: flow.adapterWatts > 0.1)
                        node("Mac", watts: flow.systemWatts, icon: "laptopcomputer", color: .blue, isActive: true)
                        Divider().frame(height: 44)
                        node(batteryTitle(flow), watts: abs(flow.batteryWatts), icon: batteryIcon(flow), color: flow.batteryWatts > 0.1 ? .green : .orange,
                             isActive: abs(flow.batteryWatts) > 0.1)
                    }
                    if !flow.isMeasured {
                        Text("Потребление Mac рассчитано по току батареи и адаптера.")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                } else {
                    EmptyNote(icon: "bolt.slash", text: "Этот Mac не сообщает, сколько энергии берёт от адаптера.")
                }
            }
        }
    }

    private func batteryTitle(_ flow: PowerFlow) -> String {
        if flow.batteryWatts > 0.1 { return "Батарея заряжается" }
        if flow.batteryWatts < -0.1 { return "Батарея отдаёт" }
        return "Батарея отдыхает"
    }

    private func batteryIcon(_ flow: PowerFlow) -> String {
        flow.batteryWatts > 0.1 ? "battery.100percent.bolt" : "battery.75"
    }

    private func arrow(isActive: Bool) -> some View {
        Image(systemName: "arrow.right")
            .foregroundStyle(isActive ? .green : .secondary)
            .opacity(isActive ? 1 : 0.3)
            .accessibilityHidden(true)
    }

    private func node(_ title: String, watts: Double, icon: String, color: Color, isActive: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(isActive ? color : .secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(String(format: "%.1f Вт", watts))
                    .font(.system(size: 18, weight: .bold, design: .rounded).monospacedDigit())
                Text(title).font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Health and temperature for the last 90 days.
struct BatteryHistoryCard: View {
    var battery: BatteryService

    private enum Metric: String, CaseIterable, Identifiable {
        case health = "Здоровье"
        case temperature = "Температура"
        case charge = "Заряд"
        var id: String { rawValue }

        var unit: String { self == .temperature ? "°C" : "%" }

        func value(_ sample: BatteryHistorySample) -> Double {
            switch self {
            case .health: return sample.preciseHealth
            case .temperature: return sample.temperatureCelsius
            case .charge: return Double(sample.stateOfCharge)
            }
        }
    }

    @State private var metric: Metric = .health

    var body: some View {
        CardSurface {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("История за 90 дней", systemImage: "chart.xyaxis.line").font(.headline)
                    Spacer()
                    Picker("Показатель", selection: $metric) {
                        ForEach(Metric.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 300)
                }
                if battery.history.count < 2 {
                    EmptyNote(icon: "hourglass", text: "Данные копятся по одному замеру каждые шесть часов. График появится, когда их станет хотя бы два.")
                } else {
                    chart
                    Text(change).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var chart: some View {
        let samples = battery.history
        let values = samples.map { metric.value($0) }
        let low = values.min() ?? 0
        let high = values.max() ?? 100
        // Health changes by tenths of a percent, so the axis follows the data.
        let margin = max(0.5, (high - low) * 0.15)
        return Chart(samples) { sample in
            LineMark(x: .value("Дата", sample.date), y: .value(metric.rawValue, metric.value(sample)))
                .interpolationMethod(.monotone)
                .foregroundStyle(metric == .temperature ? .orange : .green)
        }
        .chartYScale(domain: (low - margin)...(high + margin))
        .chartYAxisLabel(metric.unit)
        .frame(height: 160)
    }

    private var change: String {
        guard let first = battery.history.first, let last = battery.history.last else { return "" }
        let start = first.date.formatted(date: .abbreviated, time: .omitted)
        let cycles = last.cycleCount - first.cycleCount
        return String(
            format: "С %@: здоровье %.1f%% → %.1f%%, циклов прибавилось %d", start, first.preciseHealth, last.preciseHealth, max(0, cycles)
        )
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
                    Text("Зарядка встаёт на паузу выше порога и продолжается, когда батарея остынет на 3 °C. Работает и без лимита. При заряде до 10% не действует, чтобы Mac не выключился.")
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
                    .frame(maxWidth: 260)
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
        HStack(spacing: 3) {
            Image(systemName: icon)
            if let percent = battery.snapshot?.currentCapacity {
                Text("\(percent)%")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
            }
        }
    }

    private var icon: String {
        guard battery.snapshot != nil else { return "sparkles" }
        if battery.isHeatPaused { return "thermometer.high" }
        return battery.config.enabled ? "shield.lefthalf.filled" : "battery.75"
    }
}
