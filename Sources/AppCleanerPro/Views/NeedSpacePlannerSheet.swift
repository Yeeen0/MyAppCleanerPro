import SwiftUI
import SharedCore

/// Guided "Мне нужно N ГБ" cleanup planner ordered strictly by cost of recovery.
/// Personal files, unused apps, and games are NEVER auto-selected.
struct NeedSpacePlannerSheet: View {
    var store: ScannerStore
    @Environment(\.dismiss) private var dismiss

    @State private var targetGB: Double = 10
    @State private var horizon: CleanupHorizonMode = .now
    @State private var plan: GuidedCleanupPlan = GuidedCleanupPlan(targetBytes: 10_000_000_000, candidates: [])
    @State private var selectedIDs: Set<String> = []

    private var targetBytes: Int64 { Int64(targetGB) * 1_000_000_000 }

    private var selectedCandidates: [CleanupPlanCandidate] {
        plan.candidates.filter { selectedIDs.contains($0.id) }
    }

    private var selectedBytes: Int64 {
        selectedCandidates.reduce(0) { $0 + $1.sizeBytes }
    }

    var body: some View {
        let provenCount = selectedCandidates.filter { !$0.provenance.isHeuristic }.count
        let heuristicCount = selectedCandidates.filter { $0.provenance.isHeuristic }.count
        let hasProjects = selectedCandidates.contains { $0.riskCategory.isUserProjectOrLibrary }

        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "wand.and.stars")
                    .font(.title2)
                    .foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Мне нужно освободить \(Int(targetGB)) ГБ")
                        .font(.title3.weight(.bold))
                    Text("План отсортирован по «цене возврата»: сначала то, что восстановится само. Личные данные и приложения никогда не отмечаются автоматически.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            // Preset chips + slider + horizon toggle (Now vs Keep for Week)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    ForEach([5.0, 10.0, 20.0, 50.0], id: \.self) { gb in
                        Button("\(Int(gb)) ГБ") {
                            targetGB = gb
                            rebuildPlan()
                        }
                        .controlSize(.small)
                        .buttonStyle(.bordered)
                        .tint(Int(targetGB) == Int(gb) ? .blue : .secondary)
                    }
                    Slider(value: $targetGB, in: 1...100, step: 1) { _ in }
                        .onChange(of: targetGB) { _, _ in rebuildPlan() }
                    Text("\(Int(targetGB)) ГБ")
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .frame(width: 56, alignment: .trailing)

                    if store.settings.storageTimelineEnabled {
                        Picker("", selection: $horizon) {
                            ForEach(CleanupHorizonMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 170)
                        .help("«На неделю» учитывает локальную историю повторного роста кэшей только внутри одного уровня безопасности")
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Выбрано: \(RUFormat.bytes(selectedBytes)) из \(RUFormat.bytes(targetBytes))")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(selectedBytes >= targetBytes ? .green : .primary)
                        Spacer()
                        if selectedBytes >= targetBytes {
                            Label("Объём набран (освободится после очистки Корзины)", systemImage: "checkmark.circle.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.green)
                        } else {
                            HStack(spacing: 8) {
                                AppArtworkView(id: "08-ReturnCost", fallbackSymbol: "slider.horizontal.3", size: 32, enableHoverTilt: false)
                                Text("Ещё \(RUFormat.bytes(targetBytes - selectedBytes)) требуют вашего ручного выбора ниже")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    ProgressView(value: min(Double(selectedBytes), Double(targetBytes)), total: max(1, Double(targetBytes)))
                        .tint(selectedBytes >= targetBytes ? .green : .blue)
                    Text("Перенос в Корзину macOS обратим (⌘Z), но само место на томе освободится после очистки Корзины.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            if !selectedCandidates.isEmpty {
                TrustPreviewStrip(
                    provenCount: provenCount,
                    heuristicCount: heuristicCount,
                    hasUserProjects: hasProjects,
                    reversible: true,
                    totalBytes: selectedBytes
                )
            }

            List {
                ForEach(RecoveryCostTier.allCases) { tier in
                    let items = store.orderedPlannerCandidates(plan.candidates(in: tier), horizon: horizon)
                    if !items.isEmpty {
                        Section {
                            ForEach(items) { item in
                                let regrowthNote = store.regrowthBand(forPath: item.url.path).russianNote
                                HStack(spacing: 10) {
                                    Toggle("", isOn: Binding(
                                        get: { selectedIDs.contains(item.id) },
                                        set: { on in
                                            if on { selectedIDs.insert(item.id) } else { selectedIDs.remove(item.id) }
                                        }
                                    ))
                                    .labelsHidden()

                                    FileIconView(path: item.url.path, size: 22)

                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(item.title)
                                            .font(.subheadline.weight(.medium))
                                            .lineLimit(1)
                                        Text("\(item.subtitle) · \(item.reason)")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                        if let regrowthNote {
                                            Text(regrowthNote)
                                                .font(.caption2.weight(.medium))
                                                .foregroundStyle(.orange)
                                                .lineLimit(1)
                                        }
                                    }

                                    Spacer()

                                    Text(RUFormat.bytes(item.sizeBytes))
                                        .font(.caption.weight(.semibold).monospacedDigit())
                                }
                            }
                        } header: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(tier.title).font(.caption.weight(.bold))
                                Text(tier.subtitle).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
            .frame(minHeight: 260, maxHeight: 380)

            HStack {
                Button("Отмена") { dismiss() }
                Spacer()
                Button(role: .destructive) {
                    let deletionPlan = CleanupPlanner.toDeletionPlan(
                        selected: selectedCandidates,
                        targetBytes: targetBytes,
                        allCandidates: plan.candidates
                    )
                    guard !deletionPlan.isEmpty else { return }
                    store.execute(deletionPlan)
                    dismiss()
                } label: {
                    Label("В Корзину (\(RUFormat.bytes(selectedBytes)))", systemImage: "trash.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(selectedCandidates.isEmpty || store.isDeleting)
            }
        }
        .padding(20)
        .frame(width: 720)
        .onAppear { rebuildPlan() }
    }

    private func rebuildPlan() {
        let next = CleanupPlanner.buildPlan(
            targetBytes: targetBytes,
            apps: store.apps,
            clutter: store.clutter,
            audits: store.appInternalAudits,
            localGames: store.localGames,
            unusedThresholdDays: store.settings.unusedAppDaysThreshold
        )
        plan = next
        selectedIDs = Set(next.candidates.filter(\.isAutoSelected).map(\.id))
    }
}
