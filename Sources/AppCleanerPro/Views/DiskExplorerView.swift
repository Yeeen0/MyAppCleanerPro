import SwiftUI
import Charts
import AppKit
import SharedCore

struct DiskExplorerView: View {
    @Bindable var store: ScannerStore

    @State private var currentURL: URL = FileManager.default.homeDirectoryForCurrentUser
    @State private var children: [FolderChildItem] = []
    @State private var isLoading: Bool = false
    @State private var includeHidden: Bool = true

    private let home = FileManager.default.homeDirectoryForCurrentUser

    private var chartSlices: [(name: String, bytes: Int64)] {
        let top = children.prefix(7).map { ($0.name, $0.sizeBytes) }
        let rest = children.dropFirst(7).reduce(Int64(0)) { $0 + $1.sizeBytes }
        var arr = Array(top)
        if rest > 0 { arr.append(("Остальное", rest)) }
        return arr.filter { $0.1 > 0 }
    }

    private var breadcrumbs: [URL] {
        var parts: [URL] = []
        var u = currentURL.standardizedFileURL
        while true {
            parts.insert(u, at: 0)
            let parent = u.deletingLastPathComponent()
            if parent.path == u.path { break }
            u = parent
        }
        return parts
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Карта диска")
                            .font(.system(size: 26, weight: .bold))
                        Text("Показывает абсолютно все файлы и скрытые папки, отсортированные от самых больших к меньшим.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("Скрытые файлы", isOn: $includeHidden)
                        .toggleStyle(.checkbox)
                        .onChange(of: includeHidden) { _, _ in loadDirectory(currentURL) }
                    Button("Выбрать папку...") { pickFolder() }
                }

                HStack(spacing: 6) {
                    quickChip("Дом (~)", url: home)
                    quickChip("~/Library", url: home.appendingPathComponent("Library"))
                    quickChip("Application Support", url: home.appendingPathComponent("Library/Application Support"))
                    quickChip("~/.cache", url: home.appendingPathComponent(".cache"))
                    quickChip("Загрузки", url: home.appendingPathComponent("Downloads"))
                    quickChip("Программы", url: URL(fileURLWithPath: "/Applications"))
                    Spacer()
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(Array(breadcrumbs.enumerated()), id: \.offset) { idx, bURL in
                            if idx > 0 {
                                Image(systemName: "chevron.right").font(.system(size: 9)).foregroundStyle(.tertiary)
                            }
                            Button(bURL.path == "/" ? "Mac" : bURL.lastPathComponent) {
                                loadDirectory(bURL)
                            }
                            .buttonStyle(.plain)
                            .font(.caption.weight(idx == breadcrumbs.count - 1 ? .bold : .regular))
                            .foregroundStyle(idx == breadcrumbs.count - 1 ? .primary : .secondary)
                        }
                    }
                }
            }
            .padding(18)

            Divider()

            if isLoading {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Подсчёт размеров в «\(currentURL.lastPathComponent)»...")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if !chartSlices.isEmpty {
                            CardSurface {
                                HStack(spacing: 24) {
                                    Chart(chartSlices, id: \.name) { slice in
                                        SectorMark(
                                            angle: .value("Байт", slice.bytes),
                                            innerRadius: .ratio(0.58),
                                            angularInset: 1.5
                                        )
                                        .cornerRadius(4)
                                        .foregroundStyle(by: .value("Имя", slice.name))
                                    }
                                    .chartLegend(position: .trailing, alignment: .center)
                                    .frame(height: 190)
                                }
                            }
                        }

                        VStack(spacing: 6) {
                            ForEach(children) { child in
                                HStack(spacing: 12) {
                                    FileIconView(path: child.url.path, size: 28)

                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text(child.name)
                                                .font(.subheadline.weight(.semibold))
                                                .lineLimit(1)
                                            if child.isHidden {
                                                Text("скрытый")
                                                    .font(.system(size: 9, weight: .semibold))
                                                    .padding(.horizontal, 5).padding(.vertical, 1.5)
                                                    .foregroundStyle(.orange)
                                                    .background(Color.orange.opacity(0.14), in: Capsule())
                                            }
                                            if child.isHardProtected {
                                                Image(systemName: "lock.shield.fill").font(.caption2).foregroundStyle(.blue)
                                            }
                                        }
                                        GeometryReader { geo in
                                            ZStack(alignment: .leading) {
                                                Capsule().fill(Color.secondary.opacity(0.12))
                                                Capsule()
                                                    .fill(child.isHidden ? Color.orange.opacity(0.8) : Color.blue.opacity(0.8))
                                                    .frame(width: max(4, geo.size.width * CGFloat(min(100, child.percentOfParent) / 100.0)))
                                            }
                                        }
                                        .frame(height: 5)
                                    }

                                    Spacer()

                                    VStack(alignment: .trailing, spacing: 2) {
                                        Text(RUFormat.bytes(child.sizeBytes))
                                            .font(.system(size: 13, weight: .bold, design: .rounded).monospacedDigit())
                                        Text(String(format: "%.1f%%", child.percentOfParent))
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.tertiary)
                                    }
                                    .frame(width: 82, alignment: .trailing)

                                    HStack(spacing: 5) {
                                        if child.isDirectory {
                                            Button {
                                                loadDirectory(child.url)
                                            } label: {
                                                Image(systemName: "arrow.right.circle")
                                            }
                                            .controlSize(.small)
                                            .help("Открыть папку")
                                        }
                                        Button {
                                            revealInFinder(child.url)
                                        } label: {
                                            Image(systemName: "folder")
                                        }
                                        .controlSize(.small)

                                        if !child.isHardProtected {
                                            Button("В Корзину") {
                                                store.deleteSubpaths([(child.url, child.sizeBytes)], summary: "Карта диска: \(child.name)", permanent: false)
                                                children.removeAll { $0.id == child.id }
                                            }
                                            .controlSize(.small)
                                        }
                                    }
                                }
                                .padding(10)
                                .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10))
                                .contentShape(Rectangle())
                                .onTapGesture(count: 2) {
                                    if child.isDirectory { loadDirectory(child.url) }
                                }
                            }
                        }
                    }
                    .padding(18)
                }
            }
        }
        .onAppear {
            if children.isEmpty {
                loadDirectory(currentURL)
            }
        }
    }

    private func quickChip(_ title: String, url: URL) -> some View {
        let active = currentURL.standardizedFileURL.path == url.standardizedFileURL.path
        return Button(title) { loadDirectory(url) }
            .font(.caption.weight(.medium))
            .controlSize(.small)
            .buttonStyle(.bordered)
            .tint(active ? .blue : .secondary)
    }

    private func loadDirectory(_ url: URL) {
        currentURL = url
        isLoading = true
        let showHidden = includeHidden
        Task.detached(priority: .userInitiated) {
            let items = HiddenDataScanner.scanDirectoryChildren(at: url, includeHidden: showHidden, maxChildren: 80)
            await MainActor.run {
                children = items
                isLoading = false
            }
        }
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.showsHiddenFiles = true
        if panel.runModal() == .OK, let u = panel.url {
            loadDirectory(u)
        }
    }
}
