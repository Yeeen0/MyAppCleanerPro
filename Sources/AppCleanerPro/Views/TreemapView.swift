import SwiftUI
import SharedCore

/// Kind of content, used only for colour.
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

    var color: Color {
        switch self {
        case .application: return .blue
        case .games: return .green
        case .cache: return .orange
        case .media: return .pink
        case .developer: return .purple
        case .archive: return .brown
        case .hidden: return .gray
        case .folder: return .teal
        case .file: return .indigo
        }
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
    private static let archiveExtensions: Set<String> = ["dmg", "zip", "pkg", "iso", "xip", "rar", "7z", "gz", "tar", "sparsebundle"]

    init(_ item: FolderChildItem) {
        let name = item.name.lowercased()
        let ext = item.url.pathExtension.lowercased()
        if Self.developerNames.contains(name) || Self.developerNames.contains(ext) {
            self = .developer
        } else if ext == "app" || name == "applications" {
            self = .application
        } else if Self.gameNames.contains(name) {
            self = .games
        } else if name.contains("cache") || name == "logs" {
            self = .cache
        } else if Self.mediaNames.contains(ext) || Self.mediaNames.contains(name) {
            self = .media
        } else if Self.archiveExtensions.contains(ext) {
            self = .archive
        } else if item.isHidden {
            self = .hidden
        } else {
            self = item.isDirectory ? .folder : .file
        }
    }
}

/// Interactive map of one folder: the area of a tile is the space it takes.
struct TreemapView: View {
    let items: [FolderChildItem]
    let isInBasket: (FolderChildItem) -> Bool
    let onOpen: (FolderChildItem) -> Void
    let onToggleBasket: (FolderChildItem) -> Void
    @Binding var hovered: FolderChildItem?

    var body: some View {
        GeometryReader { proxy in
            let tiles = layout(in: proxy.size)
            Canvas { context, _ in
                for tile in tiles { draw(tile, in: &context) }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): hovered = tile(at: point, in: tiles)?.item
                case .ended: hovered = nil
                }
            }
            .gesture(SpatialTapGesture().onEnded { value in
                guard let item = tile(at: value.location, in: tiles)?.item else { return }
                // The Command key picks a tile without leaving the folder.
                if NSEvent.modifierFlags.contains(.command) || !item.isDirectory { onToggleBasket(item) } else { onOpen(item) }
            })
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .accessibilityElement()
        .accessibilityLabel("Карта папки, \(RUFormat.items(items.count))")
        .accessibilityHint("Те же данные есть в списке ниже")
    }

    private struct Tile {
        let item: FolderChildItem
        let area: TreemapLayout.Rect
        let isHovered: Bool
        let isPicked: Bool

        var frame: CGRect { CGRect(x: area.x, y: area.y, width: area.width, height: area.height).insetBy(dx: 1, dy: 1) }
    }

    private func layout(in size: CGSize) -> [Tile] {
        let positiveItems = items.filter { $0.sizeBytes > 0 }
        let bounds = TreemapLayout.Rect(x: 0, y: 0, width: size.width, height: size.height)
        let rects = TreemapLayout.squarify(positiveItems.map { Double($0.sizeBytes) }, in: bounds)
        return zip(positiveItems, rects).compactMap { item, rect in
            guard rect.width >= 6, rect.height >= 6 else { return nil }
            return Tile(item: item, area: rect, isHovered: item.id == hovered?.id, isPicked: isInBasket(item))
        }
    }

    private func tile(at point: CGPoint, in tiles: [Tile]) -> Tile? {
        tiles.first { $0.area.contains(x: point.x, y: point.y) }
    }

    private func draw(_ tile: Tile, in context: inout GraphicsContext) {
        let frame = tile.frame
        let radius = min(7, min(frame.width, frame.height) / 2)
        let shape = Path(roundedRect: frame, cornerRadius: radius)
        let color = DiskItemKind(tile.item).color
        context.fill(shape, with: .color(color.opacity(tile.isHovered ? 0.96 : 0.78)))
        context.stroke(shape, with: .color(Color.white.opacity(0.18)), lineWidth: 1)

        if tile.isPicked {
            context.stroke(shape, with: .color(.red), lineWidth: 3)
            if frame.width >= 20, frame.height >= 20 {
                let dot = Path(ellipseIn: CGRect(x: frame.maxX - 13, y: frame.minY + 5, width: 8, height: 8))
                context.fill(dot, with: .color(.red))
                context.stroke(dot, with: .color(.white), lineWidth: 1.5)
            }
        } else if tile.isHovered {
            context.stroke(shape, with: .color(.white.opacity(0.92)), lineWidth: 2)
        }

        if tile.item.isHardProtected && !tile.isPicked && frame.width >= 60 && frame.height >= 30 {
            let lockIcon = Image(systemName: "lock.fill")
            context.draw(
                context.resolve(Text(lockIcon).font(.system(size: 10, weight: .semibold)).foregroundStyle(.white.opacity(0.75))),
                at: CGPoint(x: frame.maxX - 7, y: frame.minY + 6),
                anchor: .topTrailing
            )
        }

        guard frame.width >= 56, frame.height >= 22 else { return }
        let trailingReserve: CGFloat = (tile.item.isHardProtected || tile.isPicked) ? 18 : 6
        var inner = context
        inner.clip(to: Path(CGRect(
            x: frame.minX + 6,
            y: frame.minY + 4,
            width: max(0, frame.width - 6 - trailingReserve),
            height: max(0, frame.height - 8)
        )))
        let title = Text(tile.item.name)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
        inner.draw(title, at: CGPoint(x: frame.minX + 7, y: frame.minY + 5), anchor: .topLeading)
        if frame.height >= 36 {
            let size = Text(RUFormat.bytes(tile.item.sizeBytes))
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.9))
            inner.draw(size, at: CGPoint(x: frame.minX + 7, y: frame.minY + 19), anchor: .topLeading)
        }
        if frame.width >= 72, frame.height >= 52 {
            let pct = Text(String(format: "%.1f%%", tile.item.percentOfParent))
                .font(.system(size: 9).monospacedDigit())
                .foregroundStyle(.white.opacity(0.72))
            inner.draw(pct, at: CGPoint(x: frame.minX + 7, y: frame.minY + 32), anchor: .topLeading)
        }
    }
}
