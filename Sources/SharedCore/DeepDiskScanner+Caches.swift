import Foundation

extension DeepDiskScanner {
    // MARK: - 3. Caches & Dev Junk
    func scanCachesAndDevJunk() -> [ClutterItem] {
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

        // Named developer caches
        let devPaths: [(String, String, String)] = [
            ("\(home)/.npm", "Кэш npm", "Пакетный менеджер Node.js (~/.npm)"),
            ("\(home)/.gradle/caches", "Кэш Gradle", "Сборочный кэш Java / Android"),
            ("\(home)/.cargo/registry/cache", "Кэш Cargo", "Скачанные пакеты Rust"),
            ("\(home)/Library/Developer/Xcode/DerivedData", "Xcode DerivedData", "Промежуточные файлы сборок Xcode"),
            ("\(home)/Library/Developer/CoreSimulator/Caches", "Кэш симуляторов iOS", "Временные образы симуляторов")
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

        // Backups are not a cache: nothing recreates them. They used to be listed above as "safe developer cache".
        addEntry(
            url: URL(fileURLWithPath: "\(home)/Library/Application Support/MobileSync/Backup"),
            title: "Резервные копии iPhone / iPad",
            subtitle: "Локальные бэкапы iOS-устройств",
            minBytes: 30_000_000,
            category: .review,
            reason: "Личные резервные копии. Если их удалить, восстановить iPhone или iPad из них будет нельзя.",
            tagText: "Резервная копия",
            tone: .danger
        )

        items.append(contentsOf: scanFinalCutRenderCaches())

        return items.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    /// Finds regenerable `Render Files` and `Transcoded Media` caches inside Final Cut Pro libraries (`.fcpbundle`).
    public func scanFinalCutRenderCaches(moviesDirectory: String? = nil) -> [ClutterItem] {
        let moviesURL = URL(fileURLWithPath: moviesDirectory ?? "\(home)/Movies")
        guard let bundles = try? fm.contentsOfDirectory(
            at: moviesURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        let skippedEventNames: Set<String> = ["__sync__", "__temp", "motion templates.localized"]
        let cacheSubnames = ["Render Files", "Transcoded Media"]
        var items: [ClutterItem] = []

        for bundle in bundles where bundle.pathExtension.lowercased() == "fcpbundle" {
            guard !MetadataHelper.isSymbolicLink(at: bundle),
                  (try? bundle.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            guard let eventDirs = try? fm.contentsOfDirectory(
                at: bundle,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for eventDir in eventDirs {
                let eventName = eventDir.lastPathComponent
                guard !eventName.hasPrefix("."),
                      !skippedEventNames.contains(eventName.lowercased()),
                      !MetadataHelper.isSymbolicLink(at: eventDir),
                      (try? eventDir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }

                for subName in cacheSubnames {
                    let target = eventDir.appendingPathComponent(subName)
                    guard fm.fileExists(atPath: target.path),
                          !MetadataHelper.isSymbolicLink(at: target),
                          (try? target.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
                    let size = MetadataHelper.fastDirectorySizeIncludingHidden(at: target)
                    guard size >= 50_000_000 else { continue }
                    let meta = MetadataHelper.readMetadata(url: target)
                    let age = meta.ageDays ?? 0
                    items.append(ClutterItem(
                        title: "\(bundle.lastPathComponent) → \(subName)",
                        subtitle: "Кэш рендера Final Cut Pro · \(abbreviatePath(eventDir.path))",
                        url: target,
                        section: .cachesAndDev,
                        sizeBytes: size,
                        ageDays: age,
                        unusedDays: meta.unusedDays,
                        category: .recommended,
                        verdictReason: "Кэш рендера / прокси Final Cut Pro — безопасно пересоздаётся при открытии проекта.",
                        tags: [
                            SmartTag(text: "Кэш Final Cut Pro", icon: "film.stack", tone: .warning),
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
}
