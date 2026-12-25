import SwiftUI
import Charts
import SharedCore

struct MemoryView: View {
    var memory: MemoryService

    var body: some View {
        let s = memory.snapshot
        let slices: [(String, UInt64, Color)] = [
            ("Активная", s.activeBytes, .blue),
            ("Зарезерв.", s.wiredBytes, .purple),
            ("Сжатая", s.compressedBytes, .orange),
            ("Кэш файлов", s.inactiveCacheBytes, .teal),
            ("Свободно", s.freeBytes, .green.opacity(0.6))
        ].filter { $0.1 > 0 }

        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Память и обслуживание")
                            .font(.system(size: 28, weight: .bold))
                        Text("Оперативная память, подкачка, самые тяжёлые процессы и безопасное обслуживание macOS.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { memory.refreshAll() } label: {
                        Label("Обновить", systemImage: "arrow.clockwise")
                    }
                }

                if let msg = memory.lastMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        Text(msg).font(.subheadline.weight(.medium))
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                }

                CardSurface {
                    HStack(spacing: 24) {
                        ZStack {
                            Chart(slices, id: \.0) { item in
                                SectorMark(
                                    angle: .value("Байт", item.1),
                                    innerRadius: .ratio(0.65),
                                    angularInset: 2
                                )
                                .cornerRadius(4)
                                .foregroundStyle(item.2)
                            }
                            VStack(spacing: 1) {
                                Text("\(s.usedPercent)%")
                                    .font(.system(size: 24, weight: .bold, design: .rounded))
                                Text("занято")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(width: 150, height: 150)

                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 8) {
                                Text("Оперативная память (RAM): \(RUFormat.systemBytes(Int64(s.totalBytes)))")
                                    .font(.headline)
                                Text("Нагрузка: \(s.pressureLevel)")
                                    .font(.caption.weight(.bold))
                                    .padding(.horizontal, 8).padding(.vertical, 3)
                                    .foregroundStyle(s.pressureLevel == "Высокая" ? .red : (s.pressureLevel == "Повышенная" ? .orange : .green))
                                    .background((s.pressureLevel == "Высокая" ? Color.red : (s.pressureLevel == "Повышенная" ? Color.orange : Color.green)).opacity(0.14), in: Capsule())
                            }

                            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                                ForEach(slices, id: \.0) { item in
                                    HStack(spacing: 6) {
                                        Circle().fill(item.2).frame(width: 8, height: 8)
                                        Text(item.0).font(.caption).foregroundStyle(.secondary)
                                        Spacer()
                                        Text(RUFormat.systemBytes(Int64(item.1)))
                                            .font(.caption.weight(.semibold).monospacedDigit())
                                    }
                                }
                            }

                            Divider()

                            HStack {
                                Text("Файл подкачки (Swap): \(RUFormat.systemBytes(Int64(s.swapUsedBytes))) / \(RUFormat.systemBytes(Int64(s.swapTotalBytes)))")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(s.swapUsedBytes > 3 * 1_073_741_824 ? .orange : .secondary)
                                Spacer()
                            }

                            Text("macOS сама использует свободную RAM под кэш файлов для ускорения системы — реальная нехватка видна по уровню «Нагрузка» и росту Swap.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                CardSurface {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Топ-15 процессов по потреблению RAM")
                            .font(.headline)
                        ForEach(memory.topProcesses) { proc in
                            HStack(spacing: 10) {
                                if let bp = proc.bundlePath {
                                    FileIconView(path: bp, size: 22)
                                } else {
                                    Image(systemName: "gearshape").frame(width: 22)
                                }
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(proc.name).font(.subheadline.weight(.medium))
                                    Text("PID \(proc.pid) · CPU \(String(format: "%.1f%%", proc.cpuPercent))")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(RUFormat.systemBytes(Int64(proc.rssBytes)))
                                    .font(.caption.weight(.bold).monospacedDigit())
                                    .frame(width: 78, alignment: .trailing)
                                Button("Завершить") {
                                    memory.terminateProcess(proc)
                                }
                                .controlSize(.small)
                                .disabled(proc.isCurrentApp || proc.pid <= 1)
                            }
                            .padding(.vertical, 3)
                        }
                    }
                }

                maintenanceCard
            }
            .padding(20)
        }
        .onAppear {
            memory.refreshAll()
            memory.beginLiveProcesses()
        }
        .onDisappear { memory.endLiveProcesses() }
    }

    private var maintenanceCard: some View {
        CardSurface {
            VStack(alignment: .leading, spacing: 10) {
                Label("Обслуживание macOS", systemImage: "wrench.and.screwdriver.fill").font(.headline)
                maintenanceRow(
                    "Дубли в меню «Открыть с помощью»", "Убирает из базы LaunchServices записи о программах, которых больше нет.",
                    action: "Очистить базу", run: memory.cleanLaunchServices
                )
                maintenanceRow(
                    "Быстрый просмотр показывает старые миниатюры", "Сбрасывает кэш QuickLook. Миниатюры создадутся заново.",
                    action: "Сбросить кэш", run: memory.resetQuickLook
                )
                maintenanceRow(
                    "Сайты открываются по старому адресу", "Сбрасывает кэш DNS. Нужен пароль администратора.",
                    action: "Сбросить DNS", run: memory.flushDNS
                )
                maintenanceRow(
                    "Сброс дискового кэша ядра (purge)", "Временно сбрасывает неактивный кэш файлов (для диагностики; macOS заполнит его снова). Нужен пароль администратора.",
                    action: "Выполнить purge", run: memory.purgeMemory
                )
            }
        }
    }

    private func maintenanceRow(_ title: String, _ detail: String, action: String, run: @escaping () -> Void) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.medium))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(action, action: run)
                .controlSize(.small)
                .disabled(memory.isWorking)
        }
    }
}
