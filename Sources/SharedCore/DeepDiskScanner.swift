import Foundation
import CryptoKit

public final class DeepDiskScanner: @unchecked Sendable {
    private let fm = FileManager.default
    private let home = FileManager.default.homeDirectoryForCurrentUser.path

    // System, runtime, and legitimate non-.app directories that must NEVER be flagged as orphaned leftovers.
    private static let orphanWhitelist: Set<String> = [
        "addressbook", "animoji", "appcleanerpro", "apple", "askpermission", "assistantd",
        "audiocomponents", "avatars", "backups", "biome", "callhistorydb", "callhistorytransactions",
        "ces", "cloud", "cloudkit", "configurationprofiles", "contactsd", "controlcenter",
        "coreduet", "coreml", "coremediaio", "corespotlight", "crashreporter", "didi",
        "differentialprivacy", "diskimages", "dock", "dprivacyd", "facetime", "familycircled",
        "fileprovider", "finder", "fontcollections", "fonts", "geoservices", "homekit",
        "icloud", "icloudmailagent", "icdd", "identityservices", "imessage", "intelligenceplatform",
        "itunes", "keyboardservices", "knowledge", "launchagents", "linkd", "locationaccessstored",
        "mail", "maps", "messages", "metadata", "mobile", "mobilesync", "mozilla",
        "music", "network", "notificationcenter", "openssl", "passkit", "podcasts",
        "preferences", "privatecloudcompute", "proapps", "quicklook", "reminders", "safari",
        "screentime", "siri", "spotlight", "stickers", "suggestd", "syncservices", "tips",
        "transparencyd", "trial", "ubiquity", "videosubscriptions", "voicememos", "wallet",
        "weather", "windowmanager", "xcode", "swiftpm", "homebrew", "pip", "npm", "yarn",
        "pnpm", "cargo", "rustup", "gradle", "maven", "node", "python", "ruby", "go",
        "docker", "colima", "orbstack", "jetbrains", "vscode", "code", "ms-playwright",
        "playwright", "huggingface", "ollama", "lmstudio", "torch", "matplotlib", "fontconfig",
        "virtualenv", "conda", "anaconda", "uv", "poetry", "bun", "deno", "composer",
        "pgadmin", "pgadmin 4", "postgres", "postgresql", "mysql", "redis", "sqlite",
        "cef", "chromium", "electron", "sparkle", "keystone", "googleupdater", "adobe",
        "com.adobe.dunamis", "microsoft", "valvesoftware", "steam", "wineskin", "minecraft",
        "tlauncher", "caches", "logs", "saved application state", "httpstorages", "webkit",
        "cookies", "containers", "group containers", "scripts", "application scripts"
    ]

    public init() {}

    public func scanAll(
        installedApps: [InstalledAppItem],
        settings: AppSettings = AppSettingsStore.load(),
        onProgress: (@Sendable (ScanProgress) -> Void)? = nil,
        isCancelled: (@Sendable () -> Bool)? = nil
    ) -> [ClutterItem] {
        var results: [ClutterItem] = []

        let appIndex = AppNameIndex(apps: installedApps)

        if isCancelled?() == true { return results }
        onProgress?(ScanProgress(phase: "Поиск забытых установщиков (.dmg / .pkg)...", scannedCount: results.count, fraction: 0.1))
        results.append(contentsOf: scanInstallers(appIndex: appIndex))

        if isCancelled?() == true { return results }
        onProgress?(ScanProgress(phase: "Поиск остатков удалённых программ...", scannedCount: results.count, fraction: 0.3))
        results.append(contentsOf: scanOrphans(appIndex: appIndex))

        if isCancelled?() == true { return results }
        onProgress?(ScanProgress(phase: "Анализ кэшей и Dev-мусора...", scannedCount: results.count, fraction: 0.5))
        results.append(contentsOf: scanCachesAndDevJunk())

        if isCancelled?() == true { return results }
        onProgress?(ScanProgress(phase: "Поиск крупных файлов (> 100 МБ)...", scannedCount: results.count, fraction: 0.65))
        results.append(contentsOf: scanLargeFiles())

        if isCancelled?() == true { return results }
        onProgress?(ScanProgress(phase: "Поиск точных дубликатов (SHA-256)...", scannedCount: results.count, fraction: 0.8))
        results.append(contentsOf: scanDuplicates(keepRule: settings.duplicateKeepRule, isCancelled: isCancelled))

        if isCancelled?() == true { return results }
        onProgress?(ScanProgress(phase: "Анализ автозапуска (LaunchAgents / Daemons)...", scannedCount: results.count, fraction: 0.88))
        results.append(contentsOf: scanLaunchItems())

        if isCancelled?() == true { return results }
        onProgress?(ScanProgress(phase: "Поиск плагинов, виджетов и хелперов...", scannedCount: results.count, fraction: 0.95))
        results.append(contentsOf: scanPluginsAndWidgets())

        onProgress?(ScanProgress(phase: "Формирование отчёта...", scannedCount: results.count, fraction: 1.0))

        return results.sorted { lhs, rhs in
            if lhs.category.sortRank != rhs.category.sortRank {
                return lhs.category.sortRank < rhs.category.sortRank
            }
            return lhs.sizeBytes > rhs.sizeBytes
        }
    }

    // MARK: - 1. Installers
    private func scanInstallers(appIndex: AppNameIndex) -> [ClutterItem] {
        let searchDirs = ["\(home)/Downloads", "\(home)/Desktop"]
        let installerExtensions: Set<String> = ["dmg", "pkg", "mpkg", "iso", "xip"]
        var items: [ClutterItem] = []

        for dir in searchDirs {
            let dirURL = URL(fileURLWithPath: dir)
            guard let children = try? fm.contentsOfDirectory(
                at: dirURL,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for url in children {
                if MetadataHelper.isSymbolicLink(at: url) { continue }
                let ext = url.pathExtension.lowercased()
                let isInstallerZip = ext == "zip" && looksLikeAppInstallerZip(url.lastPathComponent)
                guard installerExtensions.contains(ext) || isInstallerZip else { continue }

                let size = MetadataHelper.fileOrDirectorySize(at: url)
                guard size > 500_000 else { continue }

                let meta = MetadataHelper.readMetadata(url: url)
                let age = meta.ageDays ?? 0
                let matchedApp = appIndex.matchInstallerName(url.deletingPathExtension().lastPathComponent)
                let (cat, reason, tags) = VerdictEngine.evaluateInstaller(
                    name: url.lastPathComponent,
                    sizeBytes: size,
                    ageDays: age,
                    matchesInstalledApp: matchedApp
                )

                items.append(ClutterItem(
                    title: url.lastPathComponent,
                    subtitle: abbreviatePath(url.deletingLastPathComponent().path),
                    url: url,
                    section: .installers,
                    sizeBytes: size,
                    ageDays: age,
                    unusedDays: meta.unusedDays,
                    category: cat,
                    verdictReason: reason,
                    tags: tags,
                    isProtected: false,
                    isSelected: cat == .mustDelete
                ))
            }
        }
        return items.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    private func looksLikeAppInstallerZip(_ filename: String) -> Bool {
        let low = filename.lowercased()
        let hints = ["mac", "arm64", "x64", "intel", "universal", "setup", "install", "appcleaner", "app", "pack"]
        return hints.contains { low.contains($0) } && !low.contains("табел")
    }

    // MARK: - 2. Orphaned Leftovers
    private func scanOrphans(appIndex: AppNameIndex) -> [ClutterItem] {
        let locations: [(String, String)] = [
            ("\(home)/Library/Application Support", "Application Support"),
            ("\(home)/Library/Containers", "Контейнер"),
            ("\(home)/Library/Caches", "Кэш"),
            ("\(home)/Library/Saved Application State", "Состояние окон")
        ]
        var items: [ClutterItem] = []

        for (dir, label) in locations {
            let dirURL = URL(fileURLWithPath: dir)
            guard let children = try? fm.contentsOfDirectory(
                at: dirURL,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for url in children {
                if MetadataHelper.isSymbolicLink(at: url) { continue }
                let name = url.lastPathComponent
                let low = name.lowercased()

                if low.hasPrefix("com.apple.") || low.hasPrefix("group.com.apple.") || low.hasPrefix(".") { continue }
                if VerdictEngine.isProtectedPath(url.path) { continue }
                if Self.orphanWhitelist.contains(low) { continue }
                if low.hasPrefix("com.apple") || low.contains("updater") { continue }

                // Skip entries belonging to any currently installed app.
                if appIndex.matchesAnyInstalledApp(entryName: name) { continue }

                let size = MetadataHelper.fastDirectorySizeIncludingHidden(at: url)
                guard size >= 1_000_000 else { continue } // >= 1 MB so we focus on meaningful leftovers

                let meta = MetadataHelper.readMetadata(url: url)
                let age = meta.ageDays ?? 0
                let tags = [
                    SmartTag(text: "Остаток удалённой программы", icon: "puzzlepiece.extension.fill", tone: .danger),
                    SmartTag(text: "Валяется \(RUFormat.days(age))", icon: "clock.fill", tone: .warning)
                ]

                items.append(ClutterItem(
                    title: name,
                    subtitle: "\(label) · \(abbreviatePath(dir))",
                    url: url,
                    section: .orphans,
                    sizeBytes: size,
                    ageDays: age,
                    unusedDays: meta.unusedDays,
                    category: .mustDelete,
                    verdictReason: "Похоже на остаток уже удалённого приложения (\(RUFormat.bytes(size))). Проверьте перед удалением.",
                    tags: tags,
                    isProtected: false,
                    isSelected: size >= 5_000_000
                ))
            }
        }
        return items.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    // MARK: - 3. Caches & Dev Junk
    private func scanCachesAndDevJunk() -> [ClutterItem] {
        var items: [ClutterItem] = []
        var seen = Set<String>()

        func addEntry(url: URL, title: String, subtitle: String, minBytes: Int64, category: SafetyCategory, reason: String, tagText: String, tone: TagTone) {
            let std = url.standardizedFileURL.path
            guard !seen.contains(std), fm.fileExists(atPath: std), !MetadataHelper.isSymbolicLink(at: url) else { return }
            if VerdictEngine.isProtectedPath(std) { return }
            let size = MetadataHelper.fastDirectorySizeIncludingHidden(at: url)
            guard size >= minBytes else { return }
            seen.insert(std)
            let meta = MetadataHelper.readMetadata(url: url)
            let age = meta.ageDays ?? 0
            let tags: [SmartTag] = [
                SmartTag(text: tagText, icon: "bolt.horizontal.circle.fill", tone: tone),
                SmartTag(text: RUFormat.ageTag(age), icon: "clock", tone: .info)
            ]
            items.append(ClutterItem(
                title: title,
                subtitle: subtitle,
                url: url,
                section: .cachesAndDev,
                sizeBytes: size,
                ageDays: age,
                unusedDays: meta.unusedDays,
                category: category,
                verdictReason: reason,
                tags: tags,
                isProtected: false,
                isSelected: category == .mustDelete
            ))
        }

        // User Library Caches (exclude Apple internal system caches including non-com.apple.* names)
        let appleInternalCaches: Set<String> = [
            "geoservices", "cloudkit", "icloudmailagent", "cloudd", "passkit",
            "biome", "siritts", "os_analytics", "familycircle", "knowledge",
            "familycircled", "homed", "askpermissiond"
        ]
        let cachesURL = URL(fileURLWithPath: "\(home)/Library/Caches")
        if let children = try? fm.contentsOfDirectory(at: cachesURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for url in children {
                let name = url.lastPathComponent
                let low = name.lowercased()
                if low.hasPrefix("com.apple.") || appleInternalCaches.contains(low) { continue }
                let isUpdater = low.contains("updater") || low.contains("shipit")
                addEntry(
                    url: url,
                    title: name,
                    subtitle: "Кэш приложения · ~/Library/Caches",
                    minBytes: 15_000_000,
                    category: isUpdater ? .mustDelete : .recommended,
                    reason: isUpdater
                        ? "Кэш старых обновлений — можно смело удалять."
                        : "Временный кэш приложения — при необходимости пересоздастся автоматически.",
                    tagText: isUpdater ? "Старый кэш апдейтера" : "Безопасный кэш",
                    tone: isUpdater ? .danger : .warning
                )
            }
        }

        // Logs
        let logsURL = URL(fileURLWithPath: "\(home)/Library/Logs")
        if let children = try? fm.contentsOfDirectory(at: logsURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for url in children {
                addEntry(
                    url: url,
                    title: url.lastPathComponent,
                    subtitle: "Журналы и логи · ~/Library/Logs",
                    minBytes: 5_000_000,
                    category: .mustDelete,
                    reason: "Файлы журналов работы программ — безопасно очистить.",
                    tagText: "Логи и отчёты",
                    tone: .danger
                )
            }
        }

        // ~/.cache/*
        let dotCacheURL = URL(fileURLWithPath: "\(home)/.cache")
        if let children = try? fm.contentsOfDirectory(at: dotCacheURL, includingPropertiesForKeys: nil, options: []) {
            for url in children {
                let name = url.lastPathComponent
                guard !name.hasPrefix(".") else { continue }
                addEntry(
                    url: url,
                    title: name,
                    subtitle: "Dev / ML кэш · ~/.cache",
                    minBytes: 40_000_000,
                    category: .recommended,
                    reason: "Кэш инструментов разработки или моделей — перекачается при следующем запуске.",
                    tagText: "Dev / ML кэш",
                    tone: .warning
                )
            }
        }

        // Named developer & iOS backup caches
        let devPaths: [(String, String, String)] = [
            ("\(home)/.npm", "Кэш npm", "Пакетный менеджер Node.js (~/.npm)"),
            ("\(home)/.gradle/caches", "Кэш Gradle", "Сборочный кэш Java / Android"),
            ("\(home)/.cargo/registry/cache", "Кэш Cargo", "Скачанные пакеты Rust"),
            ("\(home)/Library/Developer/Xcode/DerivedData", "Xcode DerivedData", "Промежуточные файлы сборок Xcode"),
            ("\(home)/Library/Developer/CoreSimulator/Caches", "Кэш симуляторов iOS", "Временные образы симуляторов"),
            ("\(home)/Library/Application Support/MobileSync/Backup", "Резервные копии iPhone / iPad", "Локальные бэкапы iOS-устройств")
        ]
        for (path, title, sub) in devPaths {
            addEntry(
                url: URL(fileURLWithPath: path),
                title: title,
                subtitle: sub,
                minBytes: 30_000_000,
                category: .recommended,
                reason: "Безопасный кэш разработчика — пересоздастся при следующей сборке.",
                tagText: "Dev-мусор",
                tone: .warning
            )
        }

        return items.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    // MARK: - 4. Large Files (> 100 MB)
    private func scanLargeFiles() -> [ClutterItem] {
        let roots: [(String, Bool)] = [
            ("\(home)/Downloads", true),
            ("\(home)/Desktop", false),
            ("\(home)/Documents", false),
            ("\(home)/Movies", false)
        ]
        let minBytes: Int64 = 100_000_000
        let installerExts: Set<String> = ["dmg", "pkg", "mpkg", "iso", "xip"]
        var items: [ClutterItem] = []
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileSizeKey, .isPackageKey]

        for (rootPath, isDownloads) in roots {
            let rootURL = URL(fileURLWithPath: rootPath)
            guard let enumerator = fm.enumerator(
                at: rootURL,
                includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles, .skipsPackageDescendants],
                errorHandler: { _, _ in true }
            ) else { continue }

            var visited = 0
            for case let fileURL as URL in enumerator {
                visited += 1
                if visited > 40_000 { break }
                guard let rv = try? fileURL.resourceValues(forKeys: keys),
                      rv.isRegularFile == true,
                      rv.isSymbolicLink != true else { continue }
                let ext = fileURL.pathExtension.lowercased()
                if isDownloads && installerExts.contains(ext) { continue } // already listed in Installers
                let size = Int64(rv.totalFileAllocatedSize ?? rv.fileSize ?? 0)
                guard size >= minBytes else { continue }

                let meta = MetadataHelper.readMetadata(url: fileURL)
                let age = meta.ageDays ?? 0
                let unused = meta.unusedDays ?? age

                let category: SafetyCategory
                let reason: String
                var tags: [SmartTag] = [
                    SmartTag(text: "Крупный файл", icon: "externaldrive.fill", tone: .info)
                ]
                if isDownloads && unused >= 60 {
                    category = .recommended
                    reason = "Крупная загрузка — не открывалась \(RUFormat.days(unused))."
                    tags.append(SmartTag(text: "Не открывался \(RUFormat.days(unused))", icon: "zzz", tone: .warning))
                } else {
                    category = .review
                    reason = isDownloads
                        ? "Крупный файл в «Загрузках» — проверьте перед удалением."
                        : "Личный крупный файл — не будет удалён без вашего выбора."
                    tags.append(SmartTag(text: RUFormat.ageTag(age), icon: "calendar", tone: .info))
                }

                items.append(ClutterItem(
                    title: fileURL.lastPathComponent,
                    subtitle: abbreviatePath(fileURL.deletingLastPathComponent().path),
                    url: fileURL,
                    section: .largeFiles,
                    sizeBytes: size,
                    ageDays: age,
                    unusedDays: meta.unusedDays,
                    category: category,
                    verdictReason: reason,
                    tags: tags,
                    isProtected: false,
                    isSelected: false
                ))
            }
        }
        return items.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    // MARK: - 5. Exact SHA-256 Duplicates
    private func scanDuplicates(keepRule: DuplicateKeepRule = .oldest, isCancelled: (@Sendable () -> Bool)?) -> [ClutterItem] {
        let roots = ["\(home)/Downloads", "\(home)/Desktop", "\(home)/Documents"]
        let minSize: Int64 = 512_000 // >= 512 KB
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        var bySize: [Int64: [URL]] = [:]

        for rootPath in roots {
            let rootURL = URL(fileURLWithPath: rootPath)
            guard let enumerator = fm.enumerator(
                at: rootURL,
                includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles, .skipsPackageDescendants],
                errorHandler: { _, _ in true }
            ) else { continue }

            var scanned = 0
            for case let fileURL as URL in enumerator {
                if isCancelled?() == true { return [] }
                scanned += 1
                if scanned > 25_000 { break }
                guard let rv = try? fileURL.resourceValues(forKeys: keys),
                      rv.isRegularFile == true,
                      rv.isSymbolicLink != true else { continue }
                let size = Int64(rv.fileSize ?? 0)
                guard size >= minSize else { continue }
                bySize[size, default: []].append(fileURL)
            }
        }

        let candidateGroups = bySize.filter { $0.value.count >= 2 }
        var items: [ClutterItem] = []

        for (size, urls) in candidateGroups {
            if isCancelled?() == true { break }
            // Stage 2: partial hash (first 64 KB + last 64 KB)
            var byPartial: [String: [URL]] = [:]
            for url in urls {
                if let h = partialSHA256(url: url, fileSize: size) {
                    byPartial[h, default: []].append(url)
                }
            }

            // Stage 3: full SHA-256
            for (_, pURLs) in byPartial where pURLs.count >= 2 {
                var byFull: [String: [URL]] = [:]
                for url in pURLs {
                    if let h = fullSHA256(url: url) {
                        byFull[h, default: []].append(url)
                    }
                }
                for (hash, dupURLs) in byFull where dupURLs.count >= 2 {
                    let sorted = dupURLs.sorted { lhs, rhs in
                        switch keepRule {
                        case .newest:
                            let lDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                            let rDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                            if lDate != rDate { return lDate > rDate }
                            return lhs.path.count < rhs.path.count
                        case .shortestPath:
                            if lhs.path.count != rhs.path.count { return lhs.path.count < rhs.path.count }
                            return lhs.lastPathComponent < rhs.lastPathComponent
                        case .oldest:
                            let lCopy = looksLikeDuplicateName(lhs.lastPathComponent)
                            let rCopy = looksLikeDuplicateName(rhs.lastPathComponent)
                            if lCopy != rCopy { return !lCopy }
                            let lDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantFuture
                            let rDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantFuture
                            if lDate != rDate { return lDate < rDate }
                            return lhs.path.count < rhs.path.count
                        }
                    }
                    let groupID = String(hash.prefix(12))
                    for (idx, url) in sorted.enumerated() {
                        let isOrig = (idx == 0)
                        let meta = MetadataHelper.readMetadata(url: url)
                        let age = meta.ageDays ?? 0
                        let tags: [SmartTag] = isOrig
                            ? [SmartTag(text: "Оригинал (сохранить)", icon: "checkmark.seal.fill", tone: .success)]
                            : [
                                SmartTag(text: "Точная копия (SHA-256)", icon: "doc.on.doc.fill", tone: .danger),
                                SmartTag(text: "Валяется \(RUFormat.days(age))", icon: "clock", tone: .warning)
                            ]
                        items.append(ClutterItem(
                            title: url.lastPathComponent,
                            subtitle: "Группа \(groupID) · \(abbreviatePath(url.deletingLastPathComponent().path))",
                            url: url,
                            section: .duplicates,
                            sizeBytes: size,
                            ageDays: age,
                            unusedDays: meta.unusedDays,
                            category: isOrig ? .keep : .mustDelete,
                            verdictReason: isOrig
                                ? "Исходная копия файла — защищена от случайного удаления."
                                : "Точная побайтовая копия файла «\(sorted[0].lastPathComponent)».",
                            tags: tags,
                            isProtected: isOrig,
                            isSelected: !isOrig,
                            duplicateGroupID: groupID,
                            isOriginalCopy: isOrig
                        ))
                    }
                }
            }
        }

        return items.sorted { lhs, rhs in
            if lhs.sizeBytes != rhs.sizeBytes { return lhs.sizeBytes > rhs.sizeBytes }
            return (lhs.duplicateGroupID ?? "") < (rhs.duplicateGroupID ?? "")
        }
    }

    private func looksLikeDuplicateName(_ name: String) -> Bool {
        let low = name.lowercased()
        return low.contains(" copy") || low.contains("копия") || name.range(of: #"\(\d+\)"#, options: .regularExpression) != nil
    }

    private func partialSHA256(url: URL, fileSize: Int64) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let chunk = 65_536
        var hasher = SHA256()
        if let head = try? handle.read(upToCount: chunk) {
            hasher.update(data: head)
        }
        if fileSize > Int64(chunk * 2) {
            try? handle.seek(toOffset: UInt64(fileSize - Int64(chunk)))
            if let tail = try? handle.read(upToCount: chunk) {
                hasher.update(data: tail)
            }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func fullSHA256(url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while let data = try? handle.read(upToCount: 1_048_576), !data.isEmpty {
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - 6. LaunchAgents / LaunchDaemons
    private func scanLaunchItems() -> [ClutterItem] {
        let dirs: [(String, String, Bool)] = [
            ("\(home)/Library/LaunchAgents", "Пользовательский агент", false),
            ("/Library/LaunchAgents", "Системный агент", true),
            ("/Library/LaunchDaemons", "Системный демон", true)
        ]
        var items: [ClutterItem] = []

        for (dir, labelDesc, isRootOwned) in dirs {
            let dirURL = URL(fileURLWithPath: dir)
            guard let children = try? fm.contentsOfDirectory(at: dirURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            for url in children where url.pathExtension.lowercased() == "plist" {
                let data = try? Data(contentsOf: url)
                let plist = data.flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
                let label = (plist?["Label"] as? String) ?? url.deletingPathExtension().lastPathComponent
                let progArgs = plist?["ProgramArguments"] as? [String]
                let execPath = (plist?["Program"] as? String) ?? progArgs?.first

                let isApple = label.lowercased().hasPrefix("com.apple.") || label.lowercased().hasPrefix("com.appcleanerpro.")
                let targetExists = execPath.map { fm.fileExists(atPath: $0) } ?? true
                let size = MetadataHelper.fileOrDirectorySize(at: url)
                let meta = MetadataHelper.readMetadata(url: url)

                let category: SafetyCategory
                let reason: String
                var tags: [SmartTag] = [SmartTag(text: labelDesc, icon: "power.circle.fill", tone: isRootOwned ? .info : .warning)]
                var isProtected = false

                if isApple {
                    category = .protected
                    reason = "Системный фоновый процесс — удалять нельзя."
                    tags.append(SmartTag(text: "Защищено", icon: "lock.shield.fill", tone: .protected))
                    isProtected = true
                } else if !targetExists, let execPath {
                    category = .mustDelete
                    reason = "Сломанный автозапуск: файл \(execPath) больше не существует."
                    tags.append(SmartTag(text: "Программа удалена", icon: "exclamationmark.triangle.fill", tone: .danger))
                } else {
                    category = .review
                    reason = execPath.map { "Запускает: \($0)" } ?? "Фоновый процесс сторонней программы."
                    if isRootOwned {
                        tags.append(SmartTag(text: "Нужен пароль админа", icon: "key.fill", tone: .info))
                    }
                }

                items.append(ClutterItem(
                    title: label,
                    subtitle: "\(abbreviatePath(url.path))",
                    url: url,
                    section: .launchItems,
                    sizeBytes: size,
                    ageDays: meta.ageDays,
                    unusedDays: meta.unusedDays,
                    category: category,
                    verdictReason: reason,
                    tags: tags,
                    isProtected: isProtected,
                    isSelected: category == .mustDelete && !isRootOwned
                ))
            }
        }
        return items.sorted { $0.category.sortRank < $1.category.sortRank }
    }

    // MARK: - 7. Plugins, Widgets & Privileged Helpers
    private func scanPluginsAndWidgets() -> [ClutterItem] {
        let dirs: [(String, String, Bool)] = [
            ("\(home)/Library/PreferencePanes", "Панель настроек", false),
            ("/Library/PreferencePanes", "Системная панель настроек", true),
            ("\(home)/Library/QuickLook", "QuickLook плагин", false),
            ("/Library/QuickLook", "QuickLook плагин", true),
            ("\(home)/Library/Spotlight", "Spotlight плагин", false),
            ("/Library/Spotlight", "Spotlight плагин", true),
            ("\(home)/Library/Screen Savers", "Заставка", false),
            ("/Library/Screen Savers", "Заставка", true),
            ("\(home)/Library/Internet Plug-Ins", "Браузерный плагин", false),
            ("/Library/Internet Plug-Ins", "Браузерный плагин", true),
            ("\(home)/Library/Contextual Menu Items", "Пункт контекстного меню", false),
            ("/Library/Contextual Menu Items", "Пункт контекстного меню", true),
            ("\(home)/Library/Services", "Служба macOS", false),
            ("/Library/Services", "Служба macOS", true),
            ("\(home)/Library/Widgets", "Виджет", false),
            ("/Library/Widgets", "Виджет", true),
            ("/Library/PrivilegedHelperTools", "Привилегированный хелпер", true)
        ]

        var items: [ClutterItem] = []
        var seen = Set<String>()

        for (dir, labelDesc, isRootOwned) in dirs {
            let dirURL = URL(fileURLWithPath: dir)
            guard let children = try? fm.contentsOfDirectory(
                at: dirURL,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else { continue }

            for url in children {
                let std = url.standardizedFileURL.path
                guard !seen.contains(std), !MetadataHelper.isSymbolicLink(at: url) else { continue }
                seen.insert(std)

                let name = url.lastPathComponent
                let low = name.lowercased()
                let isAppleOrSelf = low.hasPrefix("com.apple.") || low.hasPrefix("com.appcleanerpro.") || VerdictEngine.isProtectedPath(std)
                let size = MetadataHelper.fastDirectorySizeIncludingHidden(at: url)
                let meta = MetadataHelper.readMetadata(url: url)
                let age = meta.ageDays ?? 0

                var tags: [SmartTag] = [
                    SmartTag(text: labelDesc, icon: "puzzlepiece.fill", tone: isAppleOrSelf ? .protected : .info),
                    SmartTag(text: RUFormat.ageTag(age), icon: "clock", tone: age >= 180 ? .warning : .info)
                ]
                if isRootOwned && !isAppleOrSelf {
                    tags.append(SmartTag(text: "Нужен пароль админа", icon: "key.fill", tone: .info))
                }

                items.append(ClutterItem(
                    title: name,
                    subtitle: abbreviatePath(dir),
                    url: url,
                    section: .pluginsAndWidgets,
                    sizeBytes: size,
                    ageDays: age,
                    unusedDays: meta.unusedDays,
                    category: isAppleOrSelf ? .protected : .review,
                    verdictReason: isAppleOrSelf
                        ? "Системный компонент — удалять нельзя."
                        : "Установленный модуль (\(labelDesc)) — проверьте, пользуетесь ли вы им.",
                    tags: tags,
                    isProtected: isAppleOrSelf,
                    isSelected: false
                ))
            }
        }
        // Chrome Browser Extensions (strictly inside Chrome/*/Extensions/<extId>/<version>/manifest.json)
        let chromeRoot = URL(fileURLWithPath: "\(home)/Library/Application Support/Google/Chrome")
        if let profileDirs = try? fm.contentsOfDirectory(at: chromeRoot, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for profile in profileDirs {
                let extDir = profile.appendingPathComponent("Extensions")
                guard let extIDs = try? fm.contentsOfDirectory(at: extDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
                for extFolder in extIDs {
                    let std = extFolder.standardizedFileURL.path
                    guard !seen.contains(std) else { continue }
                    let versions = (try? fm.contentsOfDirectory(at: extFolder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
                    var displayName = extFolder.lastPathComponent
                    for v in versions {
                        let manifestURL = v.appendingPathComponent("manifest.json")
                        if let mData = try? Data(contentsOf: manifestURL),
                           let mJSON = try? JSONSerialization.jsonObject(with: mData) as? [String: Any],
                           let n = mJSON["name"] as? String, !n.hasPrefix("__MSG_") {
                            displayName = n
                            break
                        }
                    }
                    seen.insert(std)
                    let size = MetadataHelper.fastDirectorySizeIncludingHidden(at: extFolder)
                    let meta = MetadataHelper.readMetadata(url: extFolder)
                    let age = meta.ageDays ?? 0
                    items.append(ClutterItem(
                        title: displayName,
                        subtitle: "Расширение Chrome · \(profile.lastPathComponent)",
                        url: extFolder,
                        section: .pluginsAndWidgets,
                        sizeBytes: size,
                        ageDays: age,
                        unusedDays: meta.unusedDays,
                        category: .review,
                        verdictReason: "Установленное расширение Google Chrome (\(profile.lastPathComponent)).",
                        tags: [
                            SmartTag(text: "Chrome расширение", icon: "globe", tone: .info),
                            SmartTag(text: RUFormat.ageTag(age), icon: "clock", tone: .info)
                        ],
                        isProtected: false,
                        isSelected: false
                    ))
                }
            }
        }

        return items.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    private func abbreviatePath(_ path: String) -> String {
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }
}

private struct AppNameIndex {
    private let exactBundleIDs: Set<String>
    private let normalizedNames: [(normalized: String, displayName: String)]
    private let tokens: Set<String>

    init(apps: [InstalledAppItem]) {
        var bundles = Set<String>()
        var names: [(String, String)] = []
        var tok = Set<String>()

        for app in apps {
            let b = app.bundleID.lowercased()
            if !b.isEmpty {
                bundles.insert(b)
                let parts = b.split(separator: ".").map(String.init)
                if let last = parts.last, last.count >= 4 {
                    tok.insert(last)
                }
                if parts.count >= 2 && parts[1].count >= 4 {
                    tok.insert(parts[1])
                }
            }
            let low = app.name.lowercased()
            let norm = Self.normalize(low)
            if norm.count >= 4 {
                names.append((norm, app.name))
                tok.insert(norm)
            }
            let folderNorm = Self.normalize(app.url.deletingPathExtension().lastPathComponent.lowercased())
            if folderNorm.count >= 4 {
                names.append((folderNorm, app.name))
                tok.insert(folderNorm)
            }
            for word in low.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
                let w = String(word)
                if w.count >= 5 { tok.insert(w) }
            }
        }

        self.exactBundleIDs = bundles
        self.normalizedNames = names
        self.tokens = tok
    }

    func matchesAnyInstalledApp(entryName: String) -> Bool {
        let low = entryName.lowercased()
        if exactBundleIDs.contains(low) { return true }
        for b in exactBundleIDs where b.count >= 6 {
            if low.hasPrefix(b + ".") || low.hasPrefix(b + "-") || low.hasSuffix("." + b) {
                return true
            }
        }
        let norm = Self.normalize(low)
        for t in tokens where t.count >= 4 {
            if norm == t || norm.contains(t) {
                return true
            }
        }
        return false
    }

    func matchInstallerName(_ baseName: String) -> String? {
        let norm = Self.normalize(baseName.lowercased())
        for (appNorm, display) in normalizedNames where appNorm.count >= 4 {
            if norm.contains(appNorm) {
                return display
            }
        }
        return nil
    }

    private static func normalize(_ s: String) -> String {
        s.unicodeScalars
            .filter { CharacterSet.alphanumerics.contains($0) }
            .map(String.init)
            .joined()
    }
}
