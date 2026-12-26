import SwiftUI
import SharedCore

/// Interactive read-only App X-Ray sheet ("Что останется работать?", `P1.3`).
/// Displays 3 clear tracks: what leaves with the app, what is declared in launchd/plugins,
/// and what other installed apps still share/need. Strictly read-only (no kill/delete here).
struct AppRelationsView: View {
    let app: InstalledAppItem
    let allApps: [InstalledAppItem]
    let hasFullDiskAccess: Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var simulation: AppRemovalSimulation?

    var body: some View {
        let palette = AppPalette.resolve(scheme: scheme, contrast: contrast)

        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .center, spacing: 16) {
                AppArtworkView(id: "13-AppXRay", fallbackSymbol: "point.3.connected.trianglepath.dotted", size: 68)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Связи · «Если убрать \(app.name)»")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(palette.ink)
                    Text("Симуляция последствий (только чтение). Показывает, какие компоненты уйдут, какие останутся в автозапуске и что нужно другим программам.")
                        .font(DesignMetrics.metaFont)
                        .foregroundStyle(palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title2)
                        .foregroundStyle(palette.muted)
                }
                .buttonStyle(.plain)
            }

            if let sim = simulation {
                if let note = sim.partialInspectionNote {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(palette.review)
                        Text(note).font(DesignMetrics.metaFont).foregroundStyle(palette.muted)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.review.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        // Track 1: Needed by other installed apps
                        trackCard(
                            title: "Нужно другим приложениям (\(sim.neededByOtherApps.count))",
                            subtitle: "Эти контейнеры или общие данные останутся на месте, чтобы не сломать другие установленные программы.",
                            accent: palette.personal,
                            symbol: "person.2",
                            palette: palette
                        ) {
                            if sim.neededByOtherApps.isEmpty {
                                Text("Общих контейнеров и других копий с тем же bundle ID не обнаружено.")
                                    .font(DesignMetrics.metaFont)
                                    .foregroundStyle(palette.muted)
                            } else {
                                ForEach(sim.neededByOtherApps) { item in
                                    HStack(spacing: 10) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.title).font(DesignMetrics.rowTitleFont).foregroundStyle(palette.ink)
                                            Text("Также используют: \(item.otherOwners.joined(separator: ", ")) · \(item.reason)")
                                                .font(DesignMetrics.metaFont)
                                                .foregroundStyle(palette.muted)
                                        }
                                        Spacer()
                                        Text(RUFormat.bytes(item.sizeBytes))
                                            .font(.caption.weight(.semibold).monospacedDigit())
                                            .foregroundStyle(palette.ink)
                                    }
                                    .padding(.vertical, 4)
                                }
                            }
                        }

                        // Track 2: Declared in launchd / plugins
                        trackCard(
                            title: "Автозапуск, плагины и хелперы (\(sim.mayStayInLaunchd.count))",
                            subtitle: "Записи объявлены в системе. Проверьте галочки в карточке приложения, если хотите убрать их вместе с программой.",
                            accent: palette.review,
                            symbol: "power",
                            palette: palette
                        ) {
                            if sim.mayStayInLaunchd.isEmpty {
                                Text("Связанных LaunchAgents, LaunchDaemons или плагинов не найдено.")
                                    .font(DesignMetrics.metaFont)
                                    .foregroundStyle(palette.muted)
                            } else {
                                ForEach(sim.mayStayInLaunchd) { item in
                                    HStack(spacing: 10) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.title).font(DesignMetrics.rowTitleFont).foregroundStyle(palette.ink)
                                            Text("\(item.kindLabel) · \(item.note)")
                                                .font(DesignMetrics.metaFont)
                                                .foregroundStyle(palette.muted)
                                        }
                                        Spacer()
                                        Text(RUFormat.bytes(item.sizeBytes))
                                            .font(.caption.weight(.semibold).monospacedDigit())
                                            .foregroundStyle(palette.ink)
                                    }
                                    .padding(.vertical, 4)
                                }
                            }
                        }

                        // Track 3: Leaving with the app
                        trackCard(
                            title: "Уйдёт вместе с программой (\(sim.leavingWithApp.count) · \(RUFormat.bytes(sim.totalLeavingBytes)))",
                            subtitle: "Отмеченные файлы, принадлежащие исключительно этому экземпляру приложения.",
                            accent: palette.evidence,
                            symbol: "link",
                            palette: palette
                        ) {
                            if sim.leavingWithApp.isEmpty {
                                Text("Ни один файл не отмечен для удаления.")
                                    .font(DesignMetrics.metaFont)
                                    .foregroundStyle(palette.muted)
                            } else {
                                ForEach(sim.leavingWithApp.prefix(15)) { item in
                                    HStack(spacing: 10) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.title).font(DesignMetrics.rowTitleFont).foregroundStyle(palette.ink)
                                            Text("\(item.kindLabel) · \(item.note)")
                                                .font(DesignMetrics.metaFont)
                                                .foregroundStyle(palette.muted)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        Text(RUFormat.bytes(item.sizeBytes))
                                            .font(.caption.weight(.semibold).monospacedDigit())
                                            .foregroundStyle(palette.ink)
                                    }
                                    .padding(.vertical, 3)
                                }
                                if sim.leavingWithApp.count > 15 {
                                    Text("…и ещё \(sim.leavingWithApp.count - 15)")
                                        .font(DesignMetrics.metaFont)
                                        .foregroundStyle(palette.muted)
                                }
                            }
                        }
                    }
                }
            } else {
                LoadingRow(text: "Строим обратный индекс связей и подписанных App Groups…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            HStack {
                Text("Симуляция ничего не удаляет и не выключает фоновые процессы.")
                    .font(DesignMetrics.metaFont)
                    .foregroundStyle(palette.muted)
                Spacer()
                Button("Вернуться к проверке плана") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.actionFill)
            }
        }
        .padding(22)
        .frame(width: 720, height: 560)
        .background(CanvasBackground())
        .task {
            let appsCopy = allApps
            let target = app
            let fda = hasFullDiskAccess
            let result = await Task.detached(priority: .userInitiated) {
                let index = AppDependencyIndex(apps: appsCopy)
                return index.simulateRemoval(of: target, hasFullDiskAccess: fda)
            }.value
            simulation = result
        }
    }

    private func trackCard<Content: View>(
        title: String,
        subtitle: String,
        accent: Color,
        symbol: String,
        palette: AppPalette,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        CardSurface(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: symbol).foregroundStyle(accent)
                    Text(title).font(.headline).foregroundStyle(palette.ink)
                }
                Text(subtitle).font(DesignMetrics.metaFont).foregroundStyle(palette.muted)
                Divider()
                content()
            }
        }
    }
}
