import SwiftUI
import SharedCore

/// Honest APFS operation receipt matching Astra's `Receipt-Dark.png` / `Receipt-Light.png`.
/// Shows processed bytes separately from signed volume delta (`86,4 → 86,4 ГБ · 0 Б`),
/// collapsible item list, and linked `⌘Z` strictly bound to `receipt.undoEntryID`.
struct ReceiptCardView: View {
    let receipt: OperationReceipt
    let canUndoThisReceipt: Bool
    var showSoftLandingArtwork: Bool = false
    var onUndo: (() -> Void)? = nil
    var onRefreshMeasurement: (() -> Void)? = nil
    var onDismiss: (() -> Void)? = nil
    var onOpenFDA: (() -> Void)? = nil

    @State private var showItems: Bool = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let palette = AppPalette.resolve(scheme: scheme, contrast: contrast)
        let accent: Color = {
            if receipt.failed > 0 && receipt.totalSucceeded == 0 { return palette.irreversible }
            if receipt.permanentlyDeleted > 0 { return palette.actionInk }
            return palette.evidence
        }()

        CardSurface(padding: 20) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .center, spacing: 14) {
                    if showSoftLandingArtwork && receipt.isFullyReversible {
                        AppArtworkView(id: "06-SoftLanding", fallbackSymbol: "tray.and.arrow.down", size: 56)
                    } else {
                        Image(systemName: receiptIcon)
                            .font(.system(size: 24, weight: .medium))
                            .foregroundStyle(accent)
                            .frame(width: 40, height: 40)
                            .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text(receipt.headlineTitle)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(palette.ink)
                        Text(receipt.subtitleMetrics)
                            .font(.subheadline)
                            .foregroundStyle(palette.muted)
                    }
                    Spacer()
                    if let onDismiss {
                        Button(action: onDismiss) {
                            Image(systemName: "xmark")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(palette.muted)
                                .padding(6)
                        }
                        .buttonStyle(.plain)
                        .help("Скрыть квитанцию")
                    }
                }

                Divider()

                if !receipt.observations.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text(receipt.observations.count > 1 ? "Свободно на затронутых томах" : "Свободно на томе")
                                .font(DesignMetrics.metaFont)
                                .foregroundStyle(palette.muted)
                            Spacer()
                            if let onRefreshMeasurement {
                                Button("Обновить замер", action: onRefreshMeasurement)
                                    .buttonStyle(.plain)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(palette.actionInk)
                            }
                        }

                        ForEach(Array(receipt.observations.enumerated()), id: \.offset) { _, obs in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(obs.volumeName)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(palette.muted)
                                if let before = obs.before, let after = obs.after {
                                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                                        Text(RUFormat.bytes(before))
                                            .font(.system(size: 22, weight: .bold).monospacedDigit())
                                            .foregroundStyle(palette.ink)
                                        Image(systemName: "arrow.right")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(palette.muted)
                                        Text(RUFormat.bytes(after))
                                            .font(.system(size: 22, weight: .bold).monospacedDigit())
                                            .foregroundStyle(palette.ink)
                                        Spacer()
                                        let deltaColor: Color = {
                                            guard let d = obs.delta else { return palette.muted }
                                            if d > 0 { return palette.evidence }
                                            if d < 0 { return palette.review }
                                            return palette.ink
                                        }()
                                        Text(OperationReceipt.formattedSignedDelta(obs.delta))
                                            .font(.system(size: 20, weight: .semibold).monospacedDigit())
                                            .foregroundStyle(deltaColor)
                                    }
                                    if let lateAfter = obs.lateAfter, let lateDate = obs.lateMeasuredAt {
                                        Text("Повторный замер (\(RUFormat.shortDate(lateDate))): \(RUFormat.bytes(lateAfter)) (\(OperationReceipt.formattedSignedDelta(obs.lateDelta)))")
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(palette.muted)
                                    }
                                } else {
                                    Text("Замер свободного места недоступен (том отключён или UUID не подтверждён)")
                                        .font(.caption)
                                        .foregroundStyle(palette.muted)
                                }
                            }
                        }
                    }
                }

                Text(receipt.honestyExplanation)
                    .font(.subheadline)
                    .foregroundStyle(palette.muted)
                    .fixedSize(horizontal: false, vertical: true)

                if let opError = receipt.operationError {
                    Text(opError)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(palette.irreversible)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !receipt.itemNames.isEmpty {
                    DisclosureGroup(isExpanded: $showItems) {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(receipt.itemNames.prefix(12).enumerated()), id: \.offset) { _, name in
                                Text("• \(name)")
                                    .font(DesignMetrics.metaFont)
                                    .foregroundStyle(palette.muted)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            if receipt.itemNames.count > 12 {
                                Text("…и ещё \(receipt.itemNames.count - 12)")
                                    .font(DesignMetrics.metaFont)
                                    .foregroundStyle(palette.muted)
                            }
                        }
                        .padding(.top, 6)
                    } label: {
                        Text("Показать \(RUFormat.items(receipt.itemNames.count))")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(palette.actionInk)
                    }
                }

                if !receipt.errorSamples.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Ошибки (\(max(receipt.failed, receipt.errorSamples.count))):")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.irreversible)
                        ForEach(Array(receipt.errorSamples.prefix(4).enumerated()), id: \.offset) { _, err in
                            Text(err)
                                .font(.caption2)
                                .foregroundStyle(palette.muted)
                                .lineLimit(2)
                        }
                        if receipt.needsFDA, let onOpenFDA {
                            Button("Открыть «Доступ к диску» (FDA)", action: onOpenFDA)
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .padding(.top, 4)
                        }
                    }
                }

                Divider()

                HStack {
                    if canUndoThisReceipt {
                        Text(receipt.quarantined > 0
                             ? "Возврат доступен (для системного карантина потребуется пароль)."
                             : "Возврат доступен до очистки Корзины.")
                            .font(DesignMetrics.metaFont)
                            .foregroundStyle(palette.muted)
                    } else if receipt.permanentlyDeleted > 0 {
                        Text("Окончательное удаление — вернуть через ⌘Z нельзя.")
                            .font(DesignMetrics.metaFont)
                            .foregroundStyle(palette.muted)
                    } else {
                        Text(RUFormat.shortDate(receipt.date))
                            .font(DesignMetrics.metaFont)
                            .foregroundStyle(palette.muted)
                    }
                    Spacer()
                    if canUndoThisReceipt, let onUndo {
                        Button(action: onUndo) {
                            Text("Вернуть \(RUFormat.items(receipt.movedToTrash + receipt.quarantined))  ⌘Z")
                                .font(.subheadline.weight(.semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.actionFill)
                    }
                }
            }
        }
    }

    private var receiptIcon: String {
        if receipt.failed > 0 && receipt.totalSucceeded == 0 { return "exclamationmark.triangle" }
        if receipt.permanentlyDeleted > 0 { return "checkmark.circle" }
        if receipt.quarantined > 0 && receipt.movedToTrash == 0 { return "archivebox" }
        return "tray.and.arrow.down"
    }
}

/// Compact floating receipt pill shown in `StatusOverlay` right after a deletion completes.
struct CompactReceiptBanner: View {
    let receipt: OperationReceipt
    let canUndoThisReceipt: Bool
    let onInspect: () -> Void
    let onUndo: () -> Void
    let onDismiss: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let palette = AppPalette.resolve(scheme: scheme, contrast: contrast)
        let deltaText = OperationReceipt.formattedSignedDelta(receipt.primaryObservation?.delta)

        FloatingGlassSurface(cornerRadius: 18, paddingHorizontal: 16, paddingVertical: 11) {
            HStack(spacing: 12) {
                Image(systemName: receipt.permanentlyDeleted > 0 ? "checkmark.circle.fill" : "tray.and.arrow.down.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(receipt.permanentlyDeleted > 0 ? palette.actionInk : palette.evidence)

                VStack(alignment: .leading, spacing: 2) {
                    Text("\(receipt.headlineTitle) · \(receipt.subtitleMetrics)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                    if let obs = receipt.primaryObservation, let before = obs.before, let after = obs.after {
                        Text("Свободно \(RUFormat.bytes(before)) → \(RUFormat.bytes(after)) (\(deltaText))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(palette.muted)
                    }
                }

                Spacer(minLength: 8)

                Button("Квитанция", action: onInspect)
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                if canUndoThisReceipt {
                    Button("Вернуть ⌘Z", action: onUndo)
                        .buttonStyle(.borderedProminent)
                        .tint(palette.actionFill)
                        .controlSize(.small)
                }

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(palette.muted)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: 640)
    }
}
