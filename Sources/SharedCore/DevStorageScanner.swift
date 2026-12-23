import Foundation

public enum DevStorageGroup: String, CaseIterable, Identifiable, Sendable {
    case aiModels
    case xcode
    case packages
    case virtualMachines

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .aiModels: return "Локальные ИИ-модели"
        case .xcode: return "Xcode"
        case .packages: return "Кэши пакетных менеджеров"
        case .virtualMachines: return "Docker и виртуальные машины"
        }
    }

    public var symbolName: String {
        switch self {
        case .aiModels: return "brain"
        case .xcode: return "hammer.fill"
        case .packages: return "shippingbox.fill"
        case .virtualMachines: return "cube.transparent.fill"
        }
    }
}

public struct DevStorageItem: Identifiable, Equatable, Sendable {
    public enum Removal: Equatable, Sendable {
        /// Recreated or downloaded again automatically.
        case rebuildable
        /// Needs a decision: a model has to be downloaded again, an archive cannot be recreated.
        case needsReview
        /// Must be cleaned by its own tool; the string says how.
        case managedElsewhere(String)
    }

    public var id: String { url.path }
    public let group: DevStorageGroup
    public let title: String
    public let detail: String
    public let url: URL
    public let sizeBytes: Int64
    public let logicalBytes: Int64?
    public let ageDays: Int?
    public let removal: Removal

    public var canDelete: Bool {
        if case .managedElsewhere = removal { return false }
        return true
    }
}

/// Developer tools and local AI models. Runs only on demand: a full scan must not wait for it.
public struct DevStorageScanner: Sendable {
    private let home: URL
    private let minimumBytes: Int64

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser, minimumBytes: Int64 = 20_000_000) {
        self.home = home
        self.minimumBytes = minimumBytes
    }

    public func scan(isCancelled: (() -> Bool)? = nil) -> [DevStorageItem] {
        var items: [DevStorageItem] = []
        for step in [scanModels, scanXcode, scanPackages, scanVirtualMachines] {
            if isCancelled?() == true { return items }
            items.append(contentsOf: step())
        }
        return items.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    // MARK: - AI models

    private static let modelExtensions: Set<String> = ["gguf", "safetensors", "pt", "pth", "ckpt", "bin", "onnx", "mlpackage"]

    func scanModels() -> [DevStorageItem] {
        var items = OllamaLibrary(root: home.appendingPathComponent(".ollama/models")).models().map { model in
            DevStorageItem(
                group: .aiModels, title: model.displayName, detail: "Ollama · GGUF",
                url: model.manifestURL, sizeBytes: model.exclusiveBytes,
                logicalBytes: model.totalBytes > model.exclusiveBytes ? model.totalBytes : nil,
                ageDays: age(of: model.manifestURL), removal: .needsReview
            )
        }

        for child in folders(in: ".cache/huggingface/hub") {
            let parts = child.lastPathComponent.components(separatedBy: "--")
            guard parts.count >= 2, ["models", "datasets", "spaces"].contains(parts[0]) else { continue }
            let kind = parts[0] == "models" ? "модель" : (parts[0] == "datasets" ? "набор данных" : "space")
            append(child, .aiModels, title: parts.dropFirst().joined(separator: "/"),
                   detail: "Hugging Face · \(kind)", removal: .needsReview, to: &items)
        }

        for root in [".lmstudio/models", ".cache/lm-studio/models"] {
            for publisher in folders(in: root) {
                for model in subfolders(of: publisher) {
                    append(model, .aiModels, title: "\(publisher.lastPathComponent)/\(model.lastPathComponent)",
                           detail: "LM Studio\(format(in: model))", removal: .needsReview, to: &items)
                }
            }
        }

        appendModelFiles(in: ".cache/whisper", tool: "Whisper", to: &items)
        appendModelFiles(in: "Library/Application Support/nomic.ai/GPT4All", tool: "GPT4All", to: &items)
        for root in ["ComfyUI/models", "Documents/ComfyUI/models"] {
            for category in folders(in: root) {
                appendModelFiles(at: category, tool: "ComfyUI · \(category.lastPathComponent)", to: &items)
            }
        }
        return items
    }

    private func appendModelFiles(in relative: String, tool: String, to items: inout [DevStorageItem]) {
        appendModelFiles(at: home.appendingPathComponent(relative), tool: tool, to: &items)
    }

    private func appendModelFiles(at folder: URL, tool: String, to items: inout [DevStorageItem]) {
        for file in contents(of: folder) {
            let ext = file.pathExtension.lowercased()
            guard Self.modelExtensions.contains(ext), !MetadataHelper.isSymbolicLink(at: file) else { continue }
            append(file, .aiModels, title: file.deletingPathExtension().lastPathComponent,
                   detail: "\(tool) · \(ext.uppercased())", removal: .needsReview, to: &items)
        }
    }

    private func format(in folder: URL) -> String {
        let found = Set(contents(of: folder).map { $0.pathExtension.lowercased() }).intersection(Self.modelExtensions)
        return found.isEmpty ? "" : " · " + found.sorted().map { $0.uppercased() }.joined(separator: ", ")
    }

    // MARK: - Xcode

    func scanXcode() -> [DevStorageItem] {
        var items: [DevStorageItem] = []
        let xcode = "Library/Developer/Xcode"
        for project in folders(in: "\(xcode)/DerivedData") {
            // "MyApp-abcdefghijklmnop" → "MyApp"
            let name = project.lastPathComponent
            let title = name.range(of: "-[a-z]{20,}$", options: .regularExpression).map { String(name[..<$0.lowerBound]) } ?? name
            append(project, .xcode, title: title, detail: "DerivedData · соберётся заново", removal: .rebuildable, to: &items)
        }
        for platform in ["iOS", "watchOS", "tvOS", "visionOS", "macOS"] {
            for version in folders(in: "\(xcode)/\(platform) DeviceSupport") {
                append(version, .xcode, title: version.lastPathComponent,
                       detail: "\(platform) DeviceSupport · появится снова при подключении устройства",
                       removal: .rebuildable, to: &items)
            }
        }
        for day in folders(in: "\(xcode)/Archives") {
            for archive in subfolders(of: day) where archive.pathExtension == "xcarchive" {
                append(archive, .xcode, title: archive.deletingPathExtension().lastPathComponent,
                       detail: "Архив сборки с dSYM · восстановить нельзя", removal: .needsReview, to: &items)
            }
        }
        append(home.appendingPathComponent("Library/Developer/CoreSimulator/Caches"), .xcode,
               title: "Кэш симуляторов", detail: "CoreSimulator/Caches", removal: .rebuildable, to: &items)
        return items
    }

    // MARK: - Package managers

    func scanPackages() -> [DevStorageItem] {
        let locations: [(title: String, path: String)] = [
            ("npm", ".npm/_cacache"),
            ("pnpm", "Library/pnpm/store"), ("pnpm", ".pnpm-store"), ("pnpm", "Library/Caches/pnpm"),
            ("Yarn", "Library/Caches/Yarn"), ("Yarn Berry", ".yarn/berry/cache"),
            ("Bun", ".bun/install/cache"),
            ("uv", ".cache/uv"), ("pip", "Library/Caches/pip"), ("pip", ".cache/pip"),
            ("Cargo", ".cargo/registry"),
            ("Go: сборки", "Library/Caches/go-build"), ("Go: модули", "go/pkg/mod"),
            ("Gradle", ".gradle/caches"), ("Maven", ".m2/repository"),
            ("CocoaPods", "Library/Caches/CocoaPods"), ("SwiftPM", "Library/Caches/org.swift.swiftpm"),
            ("Homebrew", "Library/Caches/Homebrew"), ("Playwright", "Library/Caches/ms-playwright")
        ]
        var items: [DevStorageItem] = []
        for location in locations {
            append(home.appendingPathComponent(location.path), .packages, title: location.title,
                   detail: "~/\(location.path)", removal: .rebuildable, to: &items)
        }
        return items
    }

    // MARK: - Docker and virtual machines

    func scanVirtualMachines() -> [DevStorageItem] {
        var items: [DevStorageItem] = []
        let managed: [(title: String, path: String, hint: String)] = [
            ("Docker Desktop", "Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw", "Очистка: docker system prune"),
            ("OrbStack", "Library/Group Containers/HUAQ24HBR6.dev.orbstack/data", "Очистка: docker system prune"),
            ("OrbStack", ".orbstack/data", "Очистка: docker system prune"),
            ("Colima", ".colima", "Очистка: colima prune или colima delete"),
            ("Lima", ".lima", "Очистка: limactl prune")
        ]
        for entry in managed {
            append(home.appendingPathComponent(entry.path), .virtualMachines, title: entry.title,
                   detail: "~/\(entry.path)", removal: .managedElsewhere(entry.hint), to: &items)
        }
        for (folder, tool) in [("Library/Containers/com.utmapp.UTM/Data/Documents", "UTM"), ("Parallels", "Parallels"), ("VirtualBox VMs", "VirtualBox")] {
            for machine in contents(of: home.appendingPathComponent(folder)) {
                let isMachine = ["utm", "pvm"].contains(machine.pathExtension.lowercased()) || tool == "VirtualBox"
                guard isMachine else { continue }
                append(machine, .virtualMachines, title: machine.deletingPathExtension().lastPathComponent,
                       detail: "Виртуальная машина \(tool) со всеми данными внутри", removal: .needsReview, to: &items)
            }
        }
        return items
    }

    // MARK: - Helpers

    private func append(
        _ url: URL, _ group: DevStorageGroup, title: String, detail: String,
        removal: DevStorageItem.Removal, to items: inout [DevStorageItem]
    ) {
        guard MetadataHelper.entryExists(atPath: url.path), !MetadataHelper.isSymbolicLink(at: url) else { return }
        let measure = MetadataHelper.measure(at: url)
        guard measure.allocatedBytes >= minimumBytes else { return }
        items.append(DevStorageItem(
            group: group, title: title, detail: detail, url: url, sizeBytes: measure.allocatedBytes,
            logicalBytes: measure.isNoticeablySparse ? measure.logicalBytes : nil,
            ageDays: age(of: url), removal: removal
        ))
    }

    private func contents(of folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
    }

    private func subfolders(of folder: URL) -> [URL] {
        contents(of: folder).filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
    }

    private func folders(in relative: String) -> [URL] { subfolders(of: home.appendingPathComponent(relative)) }

    private func age(of url: URL) -> Int? {
        guard let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return nil }
        return max(0, Int(Date().timeIntervalSince(date) / 86_400))
    }
}
