import SwiftUI
import SharedCore

/// Kind of content, used for colour coding across Treemap, Sunburst, and Disk Inspector.
enum DiskItemKind: CaseIterable {
    case application, games, cache, media, developer, archive, hidden, folder, file

    var title: String {
        switch self {
        case .application: return "Приложения"
        case .games: return "Игры"
        case .cache: return "Кэши"
        case .media: return "Медиа"
        case .developer: return "Dev и ИИ"
        case .archive: return "Архивы и образы"
        case .hidden: return "Скрытое"
        case .folder: return "Папки"
        case .file: return "Файлы"
        }
    }

    /// Canonical sRGB hex value used for both rendering and WCAG 2.1 contrast calculation (`#37`).
    var srgbHex: UInt32 {
        switch self {
        case .application: return 0x2265CC
        case .games: return 0x48B4AE
        case .cache: return 0x6DA4EF
        case .media: return 0x9C93DA
        case .developer: return 0x306BCD
        case .archive: return 0x77ACF3
        case .hidden: return 0xA1AEC3
        case .folder: return 0x59C6B8
        case .file: return 0x8F9BB0
        }
    }

    var color: Color { Color(srgbHex: srgbHex) }

    /// Computes WCAG 2.1 blended tile contrast and picks dark navy (`#10233B`) or pure white (`#FFFFFF`)
    /// so tile labels achieve >= 4.5:1 contrast across ALL tile fills in Light, Dark, and Increased Contrast modes (`#37`).
    static func contrastingInk(forTileHex tileHex: UInt32, opacity: Double, scheme: ColorScheme) -> Color {
        let bgHex: UInt32 = (scheme == .dark) ? 0x21252C : 0xFFFFFF
        let tr = Double((tileHex >> 16) & 0xFF) / 255.0
        let tg = Double((tileHex >> 8) & 0xFF) / 255.0
        let tb = Double(tileHex & 0xFF) / 255.0
        let br = Double((bgHex >> 16) & 0xFF) / 255.0
        let bg = Double((bgHex >> 8) & 0xFF) / 255.0
        let bb = Double(bgHex & 0xFF) / 255.0

        let r = tr * opacity + br * (1.0 - opacity)
        let g = tg * opacity + bg * (1.0 - opacity)
        let b = tb * opacity + bb * (1.0 - opacity)

        let tileLum = relativeLuminance(r: r, g: g, b: b)
        let whiteContrast = (1.0 + 0.05) / (tileLum + 0.05)
        let darkInkLum = relativeLuminance(r: 0x0B / 255.0, g: 0x16 / 255.0, b: 0x26 / 255.0)
        let darkContrast = (tileLum + 0.05) / (darkInkLum + 0.05)
        return darkContrast >= whiteContrast ? Color(srgbHex: 0x0B1626) : Color.white
    }

    private static func relativeLuminance(r: Double, g: Double, b: Double) -> Double {
        func linear(_ c: Double) -> Double {
            c <= 0.03928 ? (c / 12.92) : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    private static let gameNames: Set<String> = [
        "games", "generals", "generalsx", "generalszh", "steam", "steamapps", "minecraft", "tlauncher",
        "wineskin", "crossover", "whisky", "heroic", "epic games", "battle.net", "riot games", "gog.com",
        "prismlauncher"
    ]
    private static let mediaNames: Set<String> = [
        "mov", "mp4", "mkv", "avi", "m4v", "mp3", "m4a", "wav", "flac", "aiff", "jpg", "jpeg", "png", "heic", "raw",
        "photoslibrary", "imovielibrary", "tvlibrary", "musiclibrary", "fcpbundle", "movies", "music", "pictures"
    ]
    private static let developerNames: Set<String> = [
        "developer", "projects", "node_modules", "deriveddata", ".ollama", ".lmstudio", ".npm", ".cargo", ".gradle",
        ".rustup", ".docker", ".colima", ".orbstack", ".vscode", "go", "xcode.app", "gguf", "safetensors"
    ]
    private static let archiveExtensions: Set<String> = ["dmg", "zip", "pkg", "iso", "xip", "rar", "7z", "gz", "tar", "sparsebundle", "ipsw"]

    init(name: String, pathExtension: String, isDirectory: Bool, isHidden: Bool) {
        let low = name.lowercased()
        let ext = pathExtension.lowercased()
        if Self.developerNames.contains(low) || Self.developerNames.contains(ext) {
            self = .developer
        } else if ext == "app" || low == "applications" {
            self = .application
        } else if Self.gameNames.contains(low) {
            self = .games
        } else if low.contains("cache") || low == "logs" {
            self = .cache
        } else if Self.mediaNames.contains(ext) || Self.mediaNames.contains(low) {
            self = .media
        } else if Self.archiveExtensions.contains(ext) {
            self = .archive
        } else if isHidden {
            self = .hidden
        } else {
            self = isDirectory ? .folder : .file
        }
    }

    init(_ item: FolderChildItem) {
        self.init(
            name: item.name,
            pathExtension: item.url.pathExtension,
            isDirectory: item.isDirectory,
            isHidden: item.isHidden
        )
    }

    init(_ node: DiskTreeNode) {
        self.init(
            name: node.name,
            pathExtension: node.url.pathExtension,
            isDirectory: node.isDirectory,
            isHidden: node.isHidden
        )
    }
}

/// Interactive treemap with memoized squarify layout (zero 120Hz recompute on hover),
/// expandable "Прочее (N объектов)" tail aggregation, and bidirectional hover sync.
struct TreemapView: View {
    let nodes: [DiskTreeNode]
    let treeVersion: Int
    let filterKey: String
    var comparisons: [String: DiskSliceComparison] = [:]
    var showSliceOverlay: Bool = false
    let isInBasket: (DiskTreeNode) -> Bool
    let onOpen: (DiskTreeNode) -> Void
    let onToggleBasket: (DiskTreeNode) -> Void
    let onExpandOther: () -> Void
    @Binding var hoveredID: String?

    @State private var memo = TreemapLayoutMemo()
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        GeometryReader { proxy in
            let tiles = memo.tiles(
                version: treeVersion,
                filterKey: filterKey,
                width: proxy.size.width,
                height: proxy.size.height,
                nodes: nodes
            )
            Canvas { context, _ in
                for tile in tiles {
                    draw(tile, in: &context)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    hoveredID = tile(at: point, in: tiles)?.kind.id
                case .ended:
                    hoveredID = nil
                }
            }
            .gesture(SpatialTapGesture().onEnded { value in
                guard let hit = tile(at: value.location, in: tiles) else { return }
                switch hit.kind {
                case .other:
                    onExpandOther()
                case .node(let node):
                    if NSEvent.modifierFlags.contains(.command) || !node.isDirectory {
                        onToggleBasket(node)
                    } else {
                        onOpen(node)
                    }
                }
            })
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement()
        .accessibilityLabel("Карта папки в виде плиток, \(RUFormat.items(nodes.count))")
        .accessibilityHint("Тот же список доступен в панели справа")
    }

    private func tile(at point: CGPoint, in tiles: [MemoizedTreemapTile]) -> MemoizedTreemapTile? {
        tiles.first { $0.rect.contains(x: point.x, y: point.y) }
    }

    private func draw(_ tile: MemoizedTreemapTile, in context: inout GraphicsContext) {
        let frame = CGRect(x: tile.rect.x, y: tile.rect.y, width: tile.rect.width, height: tile.rect.height)
            .insetBy(dx: 1.25, dy: 1.25)
        guard frame.width > 2, frame.height > 2 else { return }

        let radius = min(8, min(frame.width, frame.height) / 2.5)
        let shape = Path(roundedRect: frame, cornerRadius: radius)
        let isHovered = (hoveredID == tile.kind.id)

        let baseColor: Color
        let tileHex: UInt32?
        let isPicked: Bool
        let isProtected: Bool
        let isOther: Bool
        switch tile.kind {
        case .node(let node):
            let kind = DiskItemKind(node)
            baseColor = kind.color
            tileHex = kind.srgbHex
            isPicked = isInBasket(node)
            isProtected = node.isHardProtected
            isOther = false
        case .other:
            baseColor = Color.secondary
            tileHex = nil
            isPicked = false
            isProtected = false
            isOther = true
        }

        let fillOpacity: Double = isOther
            ? (isHovered ? 0.55 : 0.35)
            : (contrast == .increased ? 0.96 : (isHovered ? 0.96 : 0.86))
        context.fill(shape, with: .color(baseColor.opacity(fillOpacity)))
        let textColor: Color = if let tileHex {
            DiskItemKind.contrastingInk(forTileHex: tileHex, opacity: fillOpacity, scheme: scheme)
        } else {
            .primary
        }

        // Signature v4.0 "Срез" overlay: horizontal cut line at `before / after` height + 45° diagonal hatching below
        if showSliceOverlay, case .node(let node) = tile.kind,
           let comp = comparisons[node.url.standardizedFileURL.path],
           let ratio = comp.cutRatio,
           frame.width >= 60, frame.height >= 44 {
            let cutY = min(frame.maxY - 2, max(frame.minY + 2, frame.minY + frame.height * CGFloat(ratio)))
            let growthRect = CGRect(x: frame.minX, y: cutY, width: frame.width, height: frame.maxY - cutY)
            context.drawLayer { layer in
                layer.clip(to: shape)
                layer.clip(to: Path(growthRect))
                var hatch = Path()
                let step: CGFloat = 7
                var x = growthRect.minX - growthRect.height
                while x < growthRect.maxX + growthRect.height {
                    hatch.move(to: CGPoint(x: x, y: growthRect.maxY))
                    hatch.addLine(to: CGPoint(x: x + growthRect.height, y: growthRect.minY))
                    x += step
                }
                layer.stroke(hatch, with: .color(textColor.opacity(0.24)), lineWidth: 1)
            }
            var cutLine = Path()
            cutLine.move(to: CGPoint(x: frame.minX + 1, y: cutY))
            cutLine.addLine(to: CGPoint(x: frame.maxX - 1, y: cutY))
            context.stroke(cutLine, with: .color(textColor.opacity(0.92)), lineWidth: 1.5)

            if frame.width >= 96, growthRect.height >= 26 {
                let deltaText = Text("+\(RUFormat.bytes(comp.deltaBytes))")
                    .font(.system(size: 13, weight: .bold).monospacedDigit())
                    .foregroundColor(textColor)
                context.draw(deltaText, at: CGPoint(x: frame.minX + 10, y: cutY + 14), anchor: .leading)
            }
        }

        if isOther {
            context.stroke(
                shape,
                with: .color(Color.primary.opacity(isHovered ? 0.65 : 0.32)),
                style: StrokeStyle(lineWidth: isHovered ? 1.8 : 1.0, dash: [4, 3])
            )
        } else {
            context.stroke(shape, with: .color(Color.white.opacity(0.18)), lineWidth: 1)
        }

        if isPicked {
            context.stroke(shape, with: .color(.red), lineWidth: 3)
            if frame.width >= 20, frame.height >= 20 {
                let dot = Path(ellipseIn: CGRect(x: frame.maxX - 13, y: frame.minY + 5, width: 8, height: 8))
                context.fill(dot, with: .color(.red))
                context.stroke(dot, with: .color(.white), lineWidth: 1.5)
            }
        } else if isHovered && !isOther {
            context.stroke(shape, with: .color(textColor.opacity(0.90)), lineWidth: 2.2)
        }

        if isProtected && !isPicked && frame.width >= 60 && frame.height >= 30 {
            let lockIcon = Image(systemName: "lock.fill")
            context.draw(
                context.resolve(Text(lockIcon).font(.system(size: 10, weight: .semibold)).foregroundStyle(textColor.opacity(0.85))),
                at: CGPoint(x: frame.maxX - 7, y: frame.minY + 6),
                anchor: .topTrailing
            )
        }

        guard frame.width >= 54, frame.height >= 22 else { return }
        let trailingReserve: CGFloat = (isProtected || isPicked) ? 18 : 6
        var inner = context
        inner.clip(to: Path(CGRect(
            x: frame.minX + 6,
            y: frame.minY + 4,
            width: max(0, frame.width - 6 - trailingReserve),
            height: max(0, frame.height - 8)
        )))
        let title = Text(tile.kind.title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(textColor)
        inner.draw(title, at: CGPoint(x: frame.minX + 7, y: frame.minY + 5), anchor: .topLeading)
        if frame.height >= 36 {
            let size = Text(RUFormat.bytes(tile.kind.bytes))
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundStyle(textColor.opacity(0.92))
            inner.draw(size, at: CGPoint(x: frame.minX + 7, y: frame.minY + 19), anchor: .topLeading)
        }
        if frame.width >= 72, frame.height >= 52 {
            let pct = Text(String(format: "%.1f%%", tile.sharePercent))
                .font(.system(size: 9, weight: .medium).monospacedDigit())
                .foregroundStyle(textColor.opacity(0.88))
            inner.draw(pct, at: CGPoint(x: frame.minX + 7, y: frame.minY + 32), anchor: .topLeading)
        }
    }
}
