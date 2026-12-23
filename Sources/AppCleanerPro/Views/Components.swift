import SwiftUI
import AppKit
import SharedCore

extension SafetyCategory {
    var color: Color {
        switch self {
        case .mustDelete: return .red
        case .recommended: return .orange
        case .review: return .yellow
        case .keep: return .green
        case .protected: return .blue
        }
    }
}

extension ClutterSection {
    var accentColor: Color {
        switch self {
        case .installers: return .red
        case .orphans: return .purple
        case .cachesAndDev: return .orange
        case .largeFiles: return .indigo
        case .duplicates: return .pink
        case .launchItems: return .teal
        case .pluginsAndWidgets: return .blue
        }
    }
}

extension TagTone {
    var color: Color {
        switch self {
        case .danger: return .red
        case .warning: return .orange
        case .info: return .secondary
        case .success: return .green
        case .protected: return .blue
        }
    }
}

final class IconCache: @unchecked Sendable {
    static let shared = IconCache()
    private let cache = NSCache<NSString, NSImage>()

    private init() {
        cache.countLimit = 400
    }

    func icon(forPath path: String) -> NSImage {
        let key = path as NSString
        if let hit = cache.object(forKey: key) {
            return hit
        }
        let raw = NSWorkspace.shared.icon(forFile: path)
        let copy = (raw.copy() as? NSImage) ?? raw
        copy.size = NSSize(width: 64, height: 64)
        cache.setObject(copy, forKey: key)
        return copy
    }
}

struct VerdictBadge: View {
    let category: SafetyCategory
    var compact: Bool = false

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: category.symbolName)
                .font(.system(size: compact ? 9 : 10, weight: .semibold))
            Text(compact ? category.shortTitle : category.title)
                .font(.system(size: compact ? 10 : 11, weight: .semibold))
        }
        .padding(.horizontal, compact ? 7 : 9)
        .padding(.vertical, compact ? 3 : 4)
        .foregroundStyle(category.color)
        .background(category.color.opacity(0.14), in: Capsule())
        .overlay(Capsule().strokeBorder(category.color.opacity(0.28), lineWidth: 0.7))
    }
}

struct TagPill: View {
    let tag: SmartTag

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: tag.icon)
                .font(.system(size: 9, weight: .medium))
            Text(tag.text)
                .font(.system(size: 10, weight: .medium))
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2.5)
        .foregroundStyle(tag.tone == .info ? Color.primary.opacity(0.75) : tag.tone.color)
        .background(
            (tag.tone == .info ? Color.secondary : tag.tone.color).opacity(0.11),
            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
        )
    }
}

struct StackedFootprintBar: View {
    let appBytes: Int64
    let supportBytes: Int64
    let cacheBytes: Int64
    let maxTotalBytes: Int64

    var body: some View {
        GeometryReader { geo in
            let safeMax = max(1, Double(maxTotalBytes))
            let total = max(1, Double(appBytes + supportBytes + cacheBytes))
            let scale = min(1.0, total / safeMax)
            let totalWidth = max(6, geo.size.width * scale)

            let appW = totalWidth * (Double(appBytes) / total)
            let supW = totalWidth * (Double(supportBytes) / total)
            let cacheW = totalWidth * (Double(cacheBytes) / total)

            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.12))
                HStack(spacing: 1) {
                    if appW > 0 {
                        Rectangle().fill(Color.blue.opacity(0.85)).frame(width: appW)
                    }
                    if supW > 0 {
                        Rectangle().fill(Color.purple.opacity(0.85)).frame(width: supW)
                    }
                    if cacheW > 0 {
                        Rectangle().fill(Color.orange.opacity(0.9)).frame(width: cacheW)
                    }
                }
                .clipShape(Capsule())
            }
        }
        .frame(height: 6)
    }
}

struct FileIconView: View {
    let path: String
    var size: CGFloat = 36

    var body: some View {
        Image(nsImage: IconCache.shared.icon(forPath: path))
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(width: size, height: size)
    }
}

struct CardSurface<Content: View>: View {
    var padding: CGFloat = 16
    var highlightColor: Color? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(padding)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        (highlightColor ?? Color.primary).opacity(highlightColor != nil ? 0.35 : 0.08),
                        lineWidth: highlightColor != nil ? 1.1 : 0.8
                    )
            )
    }
}

func revealInFinder(_ url: URL) {
    NSWorkspace.shared.activateFileViewerSelecting([url])
}

func copyPathToClipboard(_ url: URL) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(url.path, forType: .string)
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var lineHeight: CGFloat = 0

        for sub in subviews {
            let size = sub.sizeThatFits(.unspecified)
            if currentX + size.width > maxWidth && currentX > 0 {
                currentX = 0
                currentY += lineHeight + spacing
                lineHeight = 0
            }
            currentX += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(width: maxWidth.isFinite ? maxWidth : currentX, height: currentY + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var lineHeight: CGFloat = 0

        for sub in subviews {
            let size = sub.sizeThatFits(.unspecified)
            if currentX + size.width > bounds.maxX && currentX > bounds.minX {
                currentX = bounds.minX
                currentY += lineHeight + spacing
                lineHeight = 0
            }
            sub.place(at: CGPoint(x: currentX, y: currentY), proposal: ProposedViewSize(size))
            currentX += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}
