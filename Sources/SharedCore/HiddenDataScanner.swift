import Foundation

/// Finds what applications keep out of sight: hidden folders, internal caches, Steam libraries.
/// The implementation is split by topic into `HiddenDataScanner+….swift`.
public enum HiddenDataScanner {
    static var fm: FileManager { .default }
    static let home = FileManager.default.homeDirectoryForCurrentUser.path

    // MARK: - Universal Directory Drill-Down (sorted largest-first, includes hidden dotfiles!)
    public static func scanDirectoryChildren(
        at dirURL: URL,
        includeHidden: Bool = true,
        maxChildren: Int = 80,
        cache: DirectorySizeCache? = .shared,
        isCancelled: (@Sendable () -> Bool)? = nil
    ) -> [FolderChildItem] {
        var opts: FileManager.DirectoryEnumerationOptions = []
        if !includeHidden {
            opts.insert(.skipsHiddenFiles)
        }
        guard let children = try? fm.contentsOfDirectory(
            at: dirURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isHiddenKey],
            options: opts
        ) else {
            return []
        }

        let isRootDir = dirURL.standardizedFileURL.path == "/"
        let rootVirtualEntries: Set<String> = [".vol", ".file", ".nofollow", ".resolve", "dev", "net", "home"]
        let raw = children.concurrentMap { child -> (URL, String, DirectoryMeasure, Bool, Bool)? in
            let name = child.lastPathComponent
            guard isCancelled?() != true, name != ".DS_Store", name != ".localized",
                  !(isRootDir && rootVirtualEntries.contains(name)),
                  !MetadataHelper.isSymbolicLink(at: child) else { return nil }
            let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isHiddenKey])
            return (
                child, name, MetadataHelper.measure(at: child, cache: cache, isCancelled: isCancelled),
                values?.isDirectory == true, name.hasPrefix(".") || values?.isHidden == true
            )
        }.compactMap { $0 }
        if isCancelled?() == true { return [] }
        let totalSize = raw.reduce(Int64(0)) { $0 + $1.2.allocatedBytes }

        let sorted = raw.sorted { $0.2.allocatedBytes > $1.2.allocatedBytes }.prefix(maxChildren)
        let denom = max(1.0, Double(totalSize))
        return sorted.map { entry in
            FolderChildItem(
                url: entry.0,
                name: entry.1,
                sizeBytes: entry.2.allocatedBytes,
                isDirectory: entry.3,
                isHidden: entry.4,
                // Spotlight is asked only about the rows that will be shown.
                ageDays: MetadataHelper.readMetadata(url: entry.0).ageDays,
                isHardProtected: VerdictEngine.isHardCriticalPath(entry.0.path),
                percentOfParent: (Double(entry.2.allocatedBytes) / denom) * 100.0,
                logicalBytes: entry.2.isNoticeablySparse ? entry.2.logicalBytes : nil
            )
        }
    }

    // MARK: - Hidden Heavyweights Across Home (~/.cache, ~/.npm, etc.) & Application Support
    public static func scanHiddenHeavyItems(isCancelled: (() -> Bool)? = nil) -> [HiddenDataItem] {
        var items: [HiddenDataItem] = []
        var seen = Set<String>()
        let skippedDotEntries: Set<String> = [".trash", ".ssh", ".gnupg", ".ds_store", ".cfusertextencoding", ".cups", ".zsh_history", ".bash_history", ".gitconfig"]

        func addItem(url: URL, title: String, subtitle: String, minBytes: Int64, isDot: Bool, category: SafetyCategory, reason: String, extraTags: [SmartTag]) {
            let std = url.standardizedFileURL.path
            guard !seen.contains(std), !MetadataHelper.isSymbolicLink(at: url), !VerdictEngine.isHardCriticalPath(std) else { return }
            let sz = MetadataHelper.fastDirectorySizeIncludingHidden(at: url)
            guard sz >= minBytes else { return }
            seen.insert(std)
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            let meta = MetadataHelper.readMetadata(url: url)
            var tags = extraTags
            if let age = meta.ageDays {
                tags.append(SmartTag(text: RUFormat.ageTag(age), icon: "clock", tone: age >= 90 ? .warning : .info))
            }
            items.append(HiddenDataItem(
                title: title,
                subtitle: subtitle,
                url: url,
                sizeBytes: sz,
                ageDays: meta.ageDays,
                isDirectory: isDir,
                isHiddenDotfile: isDot,
                category: category,
                verdictReason: reason,
                tags: tags
            ))
        }

        // 1. Hidden dotfiles & dotfolders in Home (~)
        let homeURL = URL(fileURLWithPath: home)
        if let children = try? fm.contentsOfDirectory(at: homeURL, includingPropertiesForKeys: nil, options: []) {
            for u in children where u.lastPathComponent.hasPrefix(".") {
                if isCancelled?() == true { return [] }
                let name = u.lastPathComponent
                let low = name.lowercased()
                if skippedDotEntries.contains(low) { continue }
                let isCacheLike = low == ".cache" || low == ".npm" || low == ".gradle" || low == ".cargo" || low == ".yarn"
                addItem(
                    url: u,
                    title: name,
                    subtitle: "Скрытая папка в домашней директории (~)",
                    minBytes: 10_000_000,
                    isDot: true,
                    category: isCacheLike ? .recommended : .review,
                    reason: isCacheLike
                        ? "Скрытый кэш разработчика / ML-моделей — раскройте, чтобы удалить ненужные подпапки."
                        : "Скрытая системная или пользовательская папка — проверьте содержимое перед удалением.",
                    extraTags: [SmartTag(text: "Скрытая папка", icon: "eye.slash.fill", tone: isCacheLike ? .warning : .info)]
                )
            }
        }

        // 2. Heavy folders in ~/Library/Application Support (>= 80 MB)
        let appSupportURL = URL(fileURLWithPath: "\(home)/Library/Application Support")
        if let children = try? fm.contentsOfDirectory(at: appSupportURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for u in children {
                if isCancelled?() == true { return [] }
                let name = u.lastPathComponent
                let low = name.lowercased()
                if low.hasPrefix("com.apple.") || low == "cloudkit" || low == "addressbook" { continue }
                addItem(
                    url: u,
                    title: name,
                    subtitle: "Скрытые данные · ~/Library/Application Support",
                    minBytes: 80_000_000,
                    isDot: false,
                    category: .review,
                    reason: "Крупная папка данных приложения — раскройте ▾, чтобы увидеть и удалить отдельные подпапки.",
                    extraTags: [SmartTag(text: "Данные приложений", icon: "externaldrive.fill", tone: .info)]
                )
            }
        }

        // 3. iOS Backups (~/Library/Application Support/MobileSync/Backup)
        let backupURL = URL(fileURLWithPath: "\(home)/Library/Application Support/MobileSync/Backup")
        if fm.fileExists(atPath: backupURL.path) {
            addItem(
                url: backupURL,
                title: "Резервные копии iPhone / iPad",
                subtitle: "~/Library/Application Support/MobileSync/Backup",
                minBytes: 10_000_000,
                isDot: false,
                category: .review,
                reason: "Локальные бэкапы iOS-устройств — часто занимают десятки гигабайт.",
                extraTags: [SmartTag(text: "iOS Backup", icon: "iphone", tone: .warning)]
            )
        }

        return items.sorted { $0.sizeBytes > $1.sizeBytes }
    }
}
