import SwiftUI
import SharedCore

/// Independent "Relationship" (Связь) badge for Astra v4.0's two-column Evidence model.
public enum EvidenceRelationship: Equatable, Sendable {
    case proven(detail: String)
    case heuristic(detail: String)
    case unknownLegacy(detail: String)
    case system
    case shared(otherOwners: [String])

    public var label: String {
        switch self {
        case .proven: return "Доказано"
        case .heuristic: return "Догадка"
        case .unknownLegacy: return "Старый скан"
        case .system: return "Система"
        case .shared: return "Доказано"
        }
    }

    public var symbol: String {
        switch self {
        case .proven, .shared: return "link"
        case .heuristic: return "questionmark.diamond"
        case .unknownLegacy: return "clock.badge.exclamationmark"
        case .system: return "minus"
        }
    }

    public var detail: String {
        switch self {
        case .proven(let d), .heuristic(let d), .unknownLegacy(let d): return d
        case .system: return "Системный компонент macOS"
        case .shared(let owners):
            return owners.isEmpty
                ? "Используется несколькими приложениями"
                : "Используется также: \(owners.joined(separator: ", "))"
        }
    }
}

/// Independent "Consequence" (Последствие) badge, orthogonal to EvidenceRelationship.
/// A single row can cleanly display `Доказано` + `Проект` simultaneously.
public enum EvidenceConsequence: Equatable, Sendable {
    case appBundle
    case rebuildable
    case appData
    case userProject
    case review
    case sharedOwners(Int)
    case systemProtected(isSIP: Bool)
    case userLocked

    public var label: String {
        switch self {
        case .appBundle: return "Приложение"
        case .rebuildable: return "Пересоздастся"
        case .appData: return "Настройки и данные"
        case .userProject: return "Проект"
        case .review: return "Проверить"
        case .sharedOwners(let n): return n > 0 ? "Ещё \(n) владелец" : "Общий контейнер"
        case .systemProtected(let isSIP): return isSIP ? "Защита macOS (SIP)" : "Защищённый путь"
        case .userLocked: return "Защищено вами"
        }
    }

    public var symbol: String? {
        switch self {
        case .userProject: return "folder.badge.person.crop"
        case .sharedOwners: return "person.2"
        case .systemProtected: return "lock.fill"
        case .userLocked: return "lock"
        default: return nil
        }
    }

    public static func from(file: RelatedFileItem, sharedOwnerCount: Int = 0, isUserLocked: Bool = false) -> EvidenceConsequence {
        if VerdictEngine.isHardCriticalPath(file.url.path) {
            return .systemProtected(isSIP: true)
        }
        if isUserLocked {
            return .userLocked
        }
        if file.isProtected {
            return .systemProtected(isSIP: false)
        }
        let totalShared = max(sharedOwnerCount, file.sharedOtherOwners.count)
        if totalShared > 0 {
            return .sharedOwners(totalShared)
        }
        if file.provenance.isUnknownLegacy {
            return .review
        }
        if file.riskCategory.isUserProjectOrLibrary {
            return .userProject
        }
        if file.provenance.isHeuristic {
            return .review
        }
        switch file.kind {
        case .appBundle: return .appBundle
        case .cache, .logs, .savedState, .httpStorage, .recentDocuments: return .rebuildable
        default: return .appData
        }
    }
}

/// Standardized 500ms-readable evidence badge pill (clickable to inspect exact proof).
struct EvidenceRelationshipBadge: View {
    let relationship: EvidenceRelationship
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var showProof = false

    var body: some View {
        let palette = AppPalette.resolve(scheme: scheme, contrast: contrast)
        let fg: Color = {
            switch relationship {
            case .proven, .shared: return palette.evidence
            case .heuristic, .unknownLegacy: return palette.review
            case .system: return palette.muted
            }
        }()

        Button {
            showProof.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: relationship.symbol)
                    .font(.system(size: 11, weight: .semibold))
                Text(relationship.label)
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(fg)
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showProof, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 6) {
                Label(relationship.label, systemImage: relationship.symbol)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(fg)
                Text(relationship.detail.isEmpty ? "Подтверждённая связь по метаданным пакета." : relationship.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(width: 280, alignment: .leading)
        }
        .help(relationship.detail)
    }
}

/// Independent Consequence column badge.
struct EvidenceConsequenceBadge: View {
    let consequence: EvidenceConsequence
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let palette = AppPalette.resolve(scheme: scheme, contrast: contrast)
        let fg: Color = {
            switch consequence {
            case .userProject: return palette.personal
            case .userLocked: return palette.actionInk
            case .review: return palette.review
            default: return palette.muted
            }
        }()

        HStack(spacing: 4) {
            if let sym = consequence.symbol {
                Image(systemName: sym)
                    .font(.system(size: 11, weight: .medium))
            }
            Text(consequence.label)
                .font(.system(size: 12, weight: consequence == .userProject ? .semibold : .regular))
        }
        .foregroundStyle(fg)
    }
}

/// Reusable two-column evidence row (`Связь` + `Последствие`) keeping the 18 pt leading selection slot fixed.
struct EvidenceRow: View {
    let title: String
    let subtitlePath: String
    let sizeBytes: Int64
    let isProtected: Bool
    let isUserLocked: Bool
    var isSelectionBlocked: Bool = false
    var selectionBlockedReason: String? = nil
    @Binding var isSelected: Bool
    let relationship: EvidenceRelationship
    let consequence: EvidenceConsequence
    var canExpand: Bool = false
    var isExpanded: Bool = false
    var onToggleExpand: (() -> Void)? = nil
    var onRevealInFinder: (() -> Void)? = nil

    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let palette = AppPalette.resolve(scheme: scheme, contrast: contrast)

        HStack(spacing: 10) {
            // Fixed 18 pt selection / lock indicator slot (never shifts layout)
            Group {
                if isProtected {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.muted)
                        .help("Жёсткая системная защита — выбор заблокирован")
                } else if isUserLocked {
                    Image(systemName: "lock")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.actionInk)
                        .help("Защищено вами — снимите замок отдельно")
                } else if isSelectionBlocked {
                    Image(systemName: "person.2")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(palette.review)
                        .help(selectionBlockedReason ?? "Нельзя выбрать автоматически — требуется проверка")
                } else {
                    Toggle("", isOn: $isSelected)
                        .labelsHidden()
                        .toggleStyle(.checkbox)
                }
            }
            .frame(width: 18, alignment: .center)

            if canExpand, let onToggleExpand {
                Button(action: onToggleExpand) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(palette.muted)
                        .frame(width: 14)
                }
                .buttonStyle(.plain)
                .help("Раскрыть содержимое и отсортировать по размеру")
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(DesignMetrics.rowTitleFont)
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(subtitlePath)
                    .font(DesignMetrics.metaFont)
                    .foregroundStyle(palette.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(minWidth: 160, maxWidth: .infinity, alignment: .leading)

            EvidenceRelationshipBadge(relationship: relationship)
                .frame(width: 108, alignment: .leading)

            EvidenceConsequenceBadge(consequence: consequence)
                .frame(width: 128, alignment: .leading)

            Text(sizeBytes > 0 ? RUFormat.bytes(sizeBytes) : "—")
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .foregroundStyle(palette.ink)
                .frame(width: 78, alignment: .trailing)

            if let onRevealInFinder {
                Button(action: onRevealInFinder) {
                    Image(systemName: "folder")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.muted)
                }
                .buttonStyle(.plain)
                .help("Показать в Finder")
            }
        }
        .padding(.vertical, 4)
        .frame(minHeight: 38)
    }
}
