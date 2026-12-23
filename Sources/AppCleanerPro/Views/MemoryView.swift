import SwiftUI
import Charts
import SharedCore

struct MemoryView: View {
    @Bindable var memory: MemoryService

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
                        Text("Память и Скорость")
                            .font(.system(size: 28, weight: .bold))
                        Text("Мониторинг RAM, Swap, процессов и быстрая оптимизация производительности Mac.")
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

                            HStack(spacing: 10) {
                                Button {
                                    memory.purgeMemory()
                                } label: {
                                    Label("Освободить память (RAM)", systemImage: "bolt.fill")
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(memory.isWorking)

                                Button {
                                    memory.flushDNS()
                                } label: {
                                    Label("Сбросить DNS-кэш", systemImage: "network")
                                }
                                .disabled(memory.isWorking)
                            }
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

                CardSurface {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Локальные снимки Time Machine", systemImage: "clock.arrow.circlepath")
                            .font(.headline)
                        if memory.tmSnapshots.isEmpty {
                            Text("Пользовательских локальных снимков Time Machine нет (системные снимки обновлений macOS защищены и скрыты).")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(memory.tmSnapshots, id: \.self) { snap in
                                Text(snap).font(.system(.caption, design: .monospaced))
                            }
                        }
                    }
                }
            }
            .padding(20)
        }
        .onAppear { memory.refreshAll() }
    }
}
