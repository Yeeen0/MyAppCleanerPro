import SwiftUI
import AppKit
import UniformTypeIdentifiers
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
        // A 64-point icon with its Retina version takes about 80 KB.
        cache.totalCostLimit = 32 * 1_048_576
    }

    func icon(forPath path: String) -> NSImage {
        let key = path as NSString
        if let hit = cache.object(forKey: key) {
            return hit
        }
        // System icons carry every size up to 1024 px. Drawing one small bitmap keeps the cache light.
        let raw = NSWorkspace.shared.icon(forFile: path)
        let side: CGFloat = 64
        let icon = NSImage(size: NSSize(width: side, height: side))
        icon.addRepresentation(Self.bitmap(of: raw, side: side))
        cache.setObject(icon, forKey: key, cost: Int(side * 2 * side * 2 * 4))
        return icon
    }

    private static func bitmap(of image: NSImage, side: CGFloat) -> NSImageRep {
        let pixels = Int(side * 2)
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
            return image.representations.first ?? NSImageRep()
        }
        bitmap.size = NSSize(width: side, height: side)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()
        return bitmap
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

    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let palette = AppPalette.resolve(scheme: scheme, contrast: contrast)
        let shape = RoundedRectangle(cornerRadius: DesignMetrics.radiusPanel, style: .continuous)
        let strokeColor: Color = highlightColor?.opacity(0.45) ?? palette.hairline
        let strokeWidth: CGFloat = highlightColor != nil ? 1.2 : (contrast == .increased ? 1.1 : 0.75)

        content()
            .padding(padding)
            .background(palette.panel, in: shape)
            .overlay(shape.strokeBorder(strokeColor, lineWidth: strokeWidth))
    }
}

enum SystemSettings {
    static func openFullDiskAccess() { open("com.apple.preference.security?Privacy_AllFiles") }
    static func openLoginItems() { open("com.apple.LoginItems-Settings.extension") }
    static func openExtensions() { open("com.apple.ExtensionsPreferences") }
    static func openBattery() { open("com.apple.Battery-Settings.extension") }

    private static func open(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:" + pane) { NSWorkspace.shared.open(url) }
    }
}

/// Reads dropped file URLs; every drop target in the app shares it.
enum FileDrop {
    static func load(_ providers: [NSItemProvider], handler: @escaping @MainActor @Sendable (URL) -> Void) -> Bool {
        var accepted = false
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            accepted = true
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in handler(url) }
            }
        }
        return accepted
    }
}

/// Title, explanation and buttons at the top of a screen.
struct ScreenHeader<Actions: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 28, weight: .bold))
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            actions()
        }
    }
}

struct LoadingRow: View {
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().scaleEffect(0.7)
            Text(text).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 12)
    }
}

struct EmptyNote: View {
    let icon: String
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(.secondary)
            Text(text).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 8)
    }
}

/// "12,4 ГБ" with "выглядит как 64 ГБ" under it when the file is sparse.
struct SizeText: View {
    let bytes: Int64
    var logicalBytes: Int64?
    var size: CGFloat = 13

    var body: some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text(RUFormat.bytes(bytes))
                .font(.system(size: size, weight: .bold, design: .rounded).monospacedDigit())
            if let logicalBytes {
                Text("выглядит как \(RUFormat.bytes(logicalBytes))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .help("Finder показывает полный размер файла, но на диске занята только часть. Удаление освободит меньшее число.")
            }
        }
    }
}

func isDirectoryAtPath(_ url: URL) -> Bool {
    (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
}

func revealInFinder(_ url: URL) {
    NSWorkspace.shared.activateFileViewerSelecting([url])
}

func copyPathToClipboard(_ url: URL) {
    copyToClipboard(url.path)
}

func copyToClipboard(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

/// Reusable "Почему это безопасно?" Trust Preview banner before deletion.
struct TrustPreviewStrip: View {
    let provenCount: Int
    let heuristicCount: Int
    let hasUserProjects: Bool
    let reversible: Bool
    let totalBytes: Int64

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: hasUserProjects ? "exclamationmark.shield.fill" : "checkmark.shield.fill")
                    .foregroundStyle(hasUserProjects ? .orange : .green)
                Text("Почему это безопасно?")
                    .font(.caption.weight(.bold))
                Spacer()
                Text(reversible ? "Обратимо (Корзина · ⌘Z)" : "Необратимо (минуя Корзину)")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .foregroundStyle(reversible ? .green : .red)
                    .background((reversible ? Color.green : Color.red).opacity(0.14), in: Capsule())
            }
            FlowLayout(spacing: 8) {
                if provenCount > 0 {
                    trustPill(icon: "checkmark.seal.fill", color: .green, text: "Доказано связью: \(provenCount)")
                }
                if heuristicCount > 0 {
                    trustPill(icon: "questionmark.circle.fill", color: .orange, text: "По имени (проверить): \(heuristicCount)")
                }
                if hasUserProjects {
                    trustPill(icon: "exclamationmark.triangle.fill", color: .red, text: "Есть проекты / медиатеки")
                }
                trustPill(icon: "internaldrive", color: .blue, text: "Оценка: ~\(RUFormat.bytes(totalBytes))")
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder((hasUserProjects ? Color.orange : Color.green).opacity(0.25), lineWidth: 0.8)
        )
    }

    private func trustPill(icon: String, color: Color, text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 10)).foregroundStyle(color)
            Text(text).font(.caption2.weight(.medium)).foregroundStyle(.secondary)
        }
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var lineHeight: CGFloat = 0
        var maxLineWidth: CGFloat = 0

        for sub in subviews {
            let size = sub.sizeThatFits(.unspecified)
            let needed = currentX > 0 ? currentX + spacing + size.width : size.width
            if needed > maxWidth && currentX > 0 {
                maxLineWidth = max(maxLineWidth, currentX)
                currentX = size.width
                currentY += lineHeight + spacing
                lineHeight = size.height
            } else {
                currentX = needed
                lineHeight = max(lineHeight, size.height)
            }
        }
        maxLineWidth = max(maxLineWidth, currentX)
        let finalWidth = maxWidth.isFinite ? min(maxWidth, maxLineWidth) : maxLineWidth
        return CGSize(width: finalWidth, height: currentY + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var lineHeight: CGFloat = 0

        for sub in subviews {
            let size = sub.sizeThatFits(.unspecified)
            let nextX = currentX > bounds.minX ? currentX + spacing : currentX
            if nextX + size.width > bounds.maxX && currentX > bounds.minX {
                currentX = bounds.minX
                currentY += lineHeight + spacing
                lineHeight = 0
                sub.place(at: CGPoint(x: currentX, y: currentY), proposal: ProposedViewSize(size))
                currentX += size.width
                lineHeight = size.height
            } else {
                sub.place(at: CGPoint(x: nextX, y: currentY), proposal: ProposedViewSize(size))
                currentX = nextX + size.width
                lineHeight = max(lineHeight, size.height)
            }
        }
    }
}
