import SwiftUI
import Observation
import SharedCore

/// Expanded folders and their contents. One implementation for the three screens that can open a folder.
@MainActor
@Observable
final class FolderChildrenModel {
    private static let cacheLimit = 40

    private(set) var expanded: Set<String> = []
    private(set) var loading: Set<String> = []
    private var cache: [String: [FolderChildItem]] = [:]
    @ObservationIgnored private var order: [String] = []

    func isExpanded(_ url: URL) -> Bool { expanded.contains(url.path) }
    func isLoading(_ url: URL) -> Bool { loading.contains(url.path) }
    func children(of url: URL) -> [FolderChildItem] { cache[url.path] ?? [] }

    func toggle(_ url: URL) {
        let path = url.path
        if expanded.remove(path) != nil { return }
        expanded.insert(path)
        guard cache[path] == nil, loading.insert(path).inserted else { return }
        Task.detached(priority: .userInitiated) { [weak self] in
            let children = HiddenDataScanner.scanDirectoryChildren(at: url, includeHidden: true, maxChildren: 40)
            await self?.store(children, for: path)
        }
    }

    private func store(_ children: [FolderChildItem], for path: String) {
        loading.remove(path)
        cache[path] = children
        order.append(path)
        while order.count > Self.cacheLimit {
            let oldest = order.removeFirst()
            if !expanded.contains(oldest) { cache[oldest] = nil }
        }
    }

    func drop(_ child: FolderChildItem, from url: URL) {
        cache[url.path]?.removeAll { $0.id == child.id }
    }

    func pruneMissing(in url: URL) {
        let fm = FileManager.default
        cache[url.path]?.removeAll { !fm.fileExists(atPath: $0.url.path) }
    }

    func reset() {
        expanded.removeAll()
        cache.removeAll()
        order.removeAll()
    }
}

struct FolderChildrenView: View {
    let url: URL
    var model: FolderChildrenModel
    var limit: Int = 15
    var indent: CGFloat = 28
    var isDeleting: Bool = false
    let onTrash: (FolderChildItem) -> Void

    var body: some View {
        let children = model.children(of: url)
        VStack(spacing: 4) {
            if model.isLoading(url) {
                LoadingRow(text: "Подсчёт подпапок...")
            } else if children.isEmpty {
                EmptyNote(icon: "folder", text: "Папка пуста или недоступна")
            } else {
                ForEach(children.prefix(limit)) { child in
                    row(child)
                }
                if children.count > limit {
                    Text("Ещё \(RUFormat.items(children.count - limit)). Всё содержимое видно на карте диска.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.leading, indent)
        .onChange(of: isDeleting) { _, deleting in
            if !deleting { model.pruneMissing(in: url) }
        }
    }

    private func row(_ child: FolderChildItem) -> some View {
        HStack(spacing: 8) {
            FileIconView(path: child.url.path, size: 16)
            Text(child.name).font(.caption.weight(.medium)).lineLimit(1)
            if child.isHidden {
                Text("скрытый").font(.system(size: 9)).foregroundStyle(.orange)
            }
            Spacer()
            Text(String(format: "%.0f%%", child.percentOfParent))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.tertiary)
            Text(RUFormat.bytes(child.sizeBytes))
                .font(.caption.weight(.semibold).monospacedDigit())
                .frame(width: 72, alignment: .trailing)
            Button("В Корзину") {
                onTrash(child)
            }
            .controlSize(.mini)
            .disabled(child.isHardProtected || isDeleting)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 6))
    }
}
