import Foundation
import AppKit

public final class DeepDiskScanner: @unchecked Sendable {
    let fm = FileManager.default
    let home: String
    let systemLibraryPath: String
    let applicationsRoots: [String]
    let includeSystemLocations: Bool
    let checkLaunchServices: Bool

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

    public init(
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        systemLibraryPath: String = "/Library",
        applicationsRoots: [String]? = nil,
        includeSystemLocations: Bool = true,
        checkLaunchServices: Bool = true
    ) {
        let stdHome = URL(fileURLWithPath: homeDirectory).standardizedFileURL.path
        self.home = stdHome
        self.systemLibraryPath = URL(fileURLWithPath: systemLibraryPath).standardizedFileURL.path
        self.applicationsRoots = applicationsRoots ?? ["/Applications", "\(stdHome)/Applications"]
        self.includeSystemLocations = includeSystemLocations
        self.checkLaunchServices = checkLaunchServices
    }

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
        // One walk over the personal folders serves both this section and the duplicates below.
        let personalFiles = PersonalFileIndex.scan(
            roots: ["Downloads", "Desktop", "Documents", "Movies"].map { "\(home)/\($0)" },
            isCancelled: isCancelled
        )
        results.append(contentsOf: scanLargeFiles(in: personalFiles, installedApps: installedApps))

        if isCancelled?() == true { return results }
        onProgress?(ScanProgress(phase: "Поиск точных дубликатов (SHA-256)...", scannedCount: results.count, fraction: 0.8))
        results.append(contentsOf: scanDuplicates(in: personalFiles, keepRule: settings.duplicateKeepRule, isCancelled: isCancelled))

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
    public func scanInstallers(installedApps: [InstalledAppItem]) -> [ClutterItem] {
        scanInstallers(appIndex: AppNameIndex(apps: installedApps))
    }

    func scanInstallers(appIndex: AppNameIndex) -> [ClutterItem] {
        let searchDirs = ["\(home)/Downloads", "\(home)/Desktop"]
        let installerExtensions: Set<String> = ["dmg", "pkg", "mpkg", "iso", "xip", "ipsw"]
        var items: [ClutterItem] = []
        var seen = Set<String>()

        for dir in searchDirs {
            let dirURL = URL(fileURLWithPath: dir)
            guard let children = try? fm.contentsOfDirectory(
                at: dirURL,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for url in children {
                let std = url.standardizedFileURL.path
                guard !seen.contains(std), !MetadataHelper.isSymbolicLink(at: url) else { continue }
                let ext = url.pathExtension.lowercased()
                let isInstallerZip = ext == "zip" && !MetadataHelper.isDataless(path: url.path)
                    && InstallerArchive.containsApplication(at: url)
                guard installerExtensions.contains(ext) || isInstallerZip else { continue }

                let size = MetadataHelper.fileOrDirectorySize(at: url)
                guard size > 500_000 else { continue }
                seen.insert(std)

                let meta = MetadataHelper.readMetadata(url: url)
                let age = meta.ageDays ?? 0
                if ext == "ipsw" {
                    items.append(ClutterItem(
                        title: url.lastPathComponent,
                        subtitle: "Прошивка iOS / iPadOS · \(abbreviatePath(url.deletingLastPathComponent().path))",
                        url: url,
                        section: .installers,
                        sizeBytes: size,
                        ageDays: age,
                        unusedDays: meta.unusedDays,
                        category: .recommended,
                        verdictReason: "Файл прошивки Apple (.ipsw) — после обновления устройства обычно не нужен.",
                        tags: [
                            SmartTag(text: "Прошивка .ipsw", icon: "iphone.and.arrow.forward", tone: .warning),
                            SmartTag(text: RUFormat.ageTag(age), icon: "clock.fill", tone: .info)
                        ],
                        isProtected: false,
                        isSelected: false
                    ))
                    continue
                }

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

        // iOS / iPadOS firmware images (.ipsw) stored in iTunes / MobileSync Software Updates
        let firmwareDirs = [
            "\(home)/Library/iTunes/iPhone Software Updates",
            "\(home)/Library/iTunes/iPad Software Updates",
            "\(home)/Library/iTunes/iPod Software Updates",
            "\(home)/Library/Application Support/MobileSync/Software Updates"
        ]
        for dir in firmwareDirs {
            let dirURL = URL(fileURLWithPath: dir)
            guard let children = try? fm.contentsOfDirectory(
                at: dirURL,
                includingPropertiesForKeys: [.isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for url in children where url.pathExtension.lowercased() == "ipsw" {
                let std = url.standardizedFileURL.path
                guard !seen.contains(std), !MetadataHelper.isSymbolicLink(at: url), !VerdictEngine.isHardCriticalPath(std) else { continue }
                let size = MetadataHelper.fileOrDirectorySize(at: url)
                guard size >= 1_000_000 else { continue }
                seen.insert(std)
                let meta = MetadataHelper.readMetadata(url: url)
                let age = meta.ageDays ?? 0
                items.append(ClutterItem(
                    title: url.lastPathComponent,
                    subtitle: "Прошивка Apple · \(abbreviatePath(dir))",
                    url: url,
                    section: .installers,
                    sizeBytes: size,
                    ageDays: age,
                    unusedDays: meta.unusedDays,
                    category: .recommended,
                    verdictReason: "Скачанный файл прошивки iPhone / iPad (.ipsw) — после установки обновления его можно безопасно удалить.",
                    tags: [
                        SmartTag(text: "Прошивка .ipsw", icon: "iphone.and.arrow.forward", tone: .warning),
                        SmartTag(text: RUFormat.ageTag(age), icon: "clock.fill", tone: .info)
                    ],
                    isProtected: false,
                    isSelected: false
                ))
            }
        }

        // macOS OS installers (`Install macOS *.app`) in /Applications, ~/Applications, and ~/Downloads
        let macOSInstallerRoots = applicationsRoots + ["\(home)/Downloads"]
        for dir in macOSInstallerRoots {
            let dirURL = URL(fileURLWithPath: dir)
            guard let children = try? fm.contentsOfDirectory(
                at: dirURL,
                includingPropertiesForKeys: [.isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for url in children {
                let name = url.lastPathComponent
                let low = name.lowercased()
                guard low.hasPrefix("install macos ") && low.hasSuffix(".app") else { continue }
                let std = url.standardizedFileURL.path
                guard !seen.contains(std), !MetadataHelper.isSymbolicLink(at: url), !VerdictEngine.isHardCriticalPath(std) else { continue }
                let size = MetadataHelper.fastDirectorySizeIncludingHidden(at: url)
                guard size >= 1_000_000 else { continue }
                seen.insert(std)
                let meta = MetadataHelper.readMetadata(url: url)
                let age = meta.ageDays ?? 0
                items.append(ClutterItem(
                    title: name,
                    subtitle: "Установщик macOS · \(abbreviatePath(dir))",
                    url: url,
                    section: .installers,
                    sizeBytes: size,
                    ageDays: age,
                    unusedDays: meta.unusedDays,
                    category: .recommended,
                    verdictReason: "Установщик macOS занимает гигабайты — если система уже обновлена, его можно удалить.",
                    tags: [
                        SmartTag(text: "Установщик macOS", icon: "laptopcomputer.and.arrow.down", tone: .warning),
                        SmartTag(text: RUFormat.ageTag(age), icon: "clock.fill", tone: .info)
                    ],
                    isProtected: false,
                    isSelected: false
                ))
            }
        }

        return items.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    // MARK: - 2. Orphaned Leftovers
    public func scanOrphans(installedApps: [InstalledAppItem]) -> [ClutterItem] {
        scanOrphans(appIndex: AppNameIndex(apps: installedApps))
    }

    func scanOrphans(appIndex: AppNameIndex) -> [ClutterItem] {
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
                // Apps outside /Applications (an external disk, a developer folder) are known to LaunchServices.
                if isBundleKnownToSystem(name) { continue }

                let size = MetadataHelper.fastDirectorySizeIncludingHidden(at: url)
                guard size >= 1_000_000 else { continue } // >= 1 MB so we focus on meaningful leftovers

                let meta = MetadataHelper.readMetadata(url: url)
                let age = meta.ageDays ?? 0
                let verdict = OrphanPolicy.evaluate(
                    sizeBytes: size,
                    daysSinceChange: OrphanPolicy.daysSinceChange(at: url),
                    containsPreciousData: OrphanPolicy.containsPreciousData(at: url)
                )
                let isSure = verdict.category == .mustDelete
                let tags = [
                    SmartTag(
                        text: isSure ? "Остаток удалённой программы" : "Возможный остаток",
                        icon: "puzzlepiece.extension.fill",
                        tone: isSure ? .danger : .warning
                    ),
                    SmartTag(text: RUFormat.ageTag(age), icon: "clock.fill", tone: .info)
                ]

                items.append(ClutterItem(
                    title: name,
                    subtitle: "\(label) · \(abbreviatePath(dir))",
                    url: url,
                    section: .orphans,
                    sizeBytes: size,
                    ageDays: age,
                    unusedDays: meta.unusedDays,
                    category: verdict.category,
                    verdictReason: verdict.reason,
                    tags: tags,
                    isProtected: false,
                    isSelected: verdict.isPreselected
                ))
            }
        }
        // Orphaned Final Cut Pro folders when FCP itself is no longer installed (strictly .review, never auto-selected).
        let fcpInstalled = appIndex.matchesAnyInstalledApp(entryName: "Final Cut Pro")
            || isBundleKnownToSystem("com.apple.FinalCut")
        if !fcpInstalled {
            var fcpOrphanCandidates: [(url: URL, title: String, subtitle: String, reason: String, needsAdmin: Bool)] = [
                (
                    URL(fileURLWithPath: "\(home)/Movies/Final Cut Backups.localized"),
                    "Final Cut Backups.localized",
                    "Автобэкапы · ~/Movies",
                    "Автобэкапы проектов удалённого Final Cut Pro — проверьте, нужны ли они ещё.",
                    false
                ),
                (
                    URL(fileURLWithPath: "\(home)/Movies/Motion Templates.localized"),
                    "Motion Templates.localized",
                    "Шаблоны и эффекты · ~/Movies",
                    "Шаблоны Motion / Final Cut Pro остались после удаления Final Cut Pro — проверьте перед удалением.",
                    false
                )
            ]
            if includeSystemLocations {
                fcpOrphanCandidates.append((
                    URL(fileURLWithPath: "\(systemLibraryPath)/Application Support/Final Cut Pro"),
                    "Final Cut Pro",
                    "Системные ресурсы · \(systemLibraryPath)/Application Support",
                    "Общие ресурсы и шаблоны удалённого Final Cut Pro — проверьте перед удалением.",
                    true
                ))
            }
            for candidate in fcpOrphanCandidates {
                guard fm.fileExists(atPath: candidate.url.path),
                      !MetadataHelper.isSymbolicLink(at: candidate.url),
                      !VerdictEngine.isHardCriticalPath(candidate.url.path) else { continue }
                let size = MetadataHelper.fastDirectorySizeIncludingHidden(at: candidate.url)
                guard size >= 1_000_000 else { continue }
                let meta = MetadataHelper.readMetadata(url: candidate.url)
                let age = meta.ageDays ?? 0
                var tags = [
                    SmartTag(text: "Приложение удалено (Final Cut Pro)", icon: "exclamationmark.triangle.fill", tone: .warning),
                    SmartTag(text: RUFormat.ageTag(age), icon: "clock.fill", tone: .info)
                ]
                if candidate.needsAdmin {
                    tags.append(SmartTag(text: "Нужен пароль админа", icon: "key.fill", tone: .info))
                }
                items.append(ClutterItem(
                    title: candidate.title,
                    subtitle: candidate.subtitle,
                    url: candidate.url,
                    section: .orphans,
                    sizeBytes: size,
                    ageDays: age,
                    unusedDays: meta.unusedDays,
                    category: .review,
                    verdictReason: candidate.reason,
                    tags: tags,
                    isProtected: false,
                    isSelected: false
                ))
            }
        }
        return items.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    // MARK: - 4. Large Files (> 100 MB)
    private static let creativeLibraryOwners: [String: (name: String, bundleMatch: String)] = [
        "fcpbundle": ("Final Cut Pro", "com.apple.finalcut"),
        "imovielibrary": ("iMovie", "com.apple.imovieapp"),
        "logicx": ("Logic Pro", "com.apple.logic10"),
        "band": ("GarageBand", "com.apple.garageband10"),
        "utm": ("UTM", "com.utmapp.utm"),
        "pvm": ("Parallels Desktop", "com.parallels.desktop"),
        "vmwarevm": ("VMware Fusion", "com.vmware.fusion")
    ]

    func scanLargeFiles(in files: [PersonalFile], installedApps: [InstalledAppItem] = []) -> [ClutterItem] {
        let downloads = "\(home)/Downloads/"
        let minBytes: Int64 = 100_000_000
        let installerExts: Set<String> = ["dmg", "pkg", "mpkg", "iso", "xip"]
        var items: [ClutterItem] = []

        for file in files where file.allocatedBytes >= minBytes {
            let url = file.url
            let ext = url.pathExtension.lowercased()
            let isDownloads = file.path.hasPrefix(downloads)
            if isDownloads && installerExts.contains(ext) { continue } // already listed in Installers

            let meta = MetadataHelper.readMetadata(url: url)
            let age = meta.ageDays ?? 0
            let unused = meta.unusedDays ?? age

            let category: SafetyCategory
            let reason: String
            var tags: [SmartTag]
            if file.isPackage {
                category = .review
                tags = [SmartTag(text: "Библиотека / Пакет", icon: "shippingbox.fill", tone: .info)]
                if let owner = Self.creativeLibraryOwners[ext] {
                    let isInstalled = installedApps.contains {
                        $0.bundleID.lowercased().contains(owner.bundleMatch)
                            || $0.name.lowercased().contains(owner.name.lowercased())
                    }
                    if !isInstalled {
                        reason = "Библиотека удалённого приложения \(owner.name) — само приложение не установлено. Если проекты больше не нужны, её можно удалить."
                        tags.insert(SmartTag(text: "Приложение удалено (\(owner.name))", icon: "exclamationmark.triangle.fill", tone: .warning), at: 0)
                    } else {
                        reason = "Крупная библиотека / пакет — удаляйте целиком только если данные внутри больше не нужны."
                    }
                } else {
                    reason = "Крупная библиотека / пакет — удаляйте целиком только если данные внутри больше не нужны."
                }
                tags.append(SmartTag(text: RUFormat.ageTag(age), icon: "calendar", tone: .info))
            } else if isDownloads && unused >= 60 {
                category = .recommended
                reason = "Крупная загрузка — не открывалась \(RUFormat.days(unused))."
                tags = [
                    SmartTag(text: "Крупный файл", icon: "externaldrive.fill", tone: .info),
                    SmartTag(text: "Не открывался \(RUFormat.days(unused))", icon: "zzz", tone: .warning)
                ]
            } else {
                category = .review
                reason = isDownloads
                    ? "Крупный файл в «Загрузках» — проверьте перед удалением."
                    : "Личный крупный файл — не будет удалён без вашего выбора."
                tags = [
                    SmartTag(text: "Крупный файл", icon: "externaldrive.fill", tone: .info),
                    SmartTag(text: RUFormat.ageTag(age), icon: "calendar", tone: .info)
                ]
            }

            let measure = DirectoryMeasure(allocatedBytes: file.allocatedBytes, logicalBytes: file.logicalBytes, fileCount: 1)
            if measure.isNoticeablySparse {
                tags.append(SmartTag(text: "Разреженный: выглядит как \(RUFormat.bytes(file.logicalBytes))", icon: "square.dashed", tone: .info))
            }

            items.append(ClutterItem(
                title: url.lastPathComponent,
                subtitle: abbreviatePath(url.deletingLastPathComponent().path),
                url: url,
                section: .largeFiles,
                sizeBytes: file.allocatedBytes,
                ageDays: age,
                unusedDays: meta.unusedDays,
                category: category,
                verdictReason: reason,
                tags: tags,
                isProtected: false,
                isSelected: false,
                logicalBytes: measure.isNoticeablySparse ? file.logicalBytes : nil
            ))
        }
        return items.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    // MARK: - 5. Exact SHA-256 Duplicates
    func scanDuplicates(
        in files: [PersonalFile],
        keepRule: DuplicateKeepRule = .oldest,
        isCancelled: (@Sendable () -> Bool)?
    ) -> [ClutterItem] {
        let movies = "\(home)/Movies/"
        let groups = DuplicateFinder.find(
            in: files.filter { !$0.isPackage && !$0.path.hasPrefix(movies) },
            keepRule: keepRule,
            isCancelled: isCancelled
        )
        var items: [ClutterItem] = []
        for group in groups {
            let groupID = String(group.hash.prefix(12))
            let originalName = group.files[0].url.lastPathComponent
            for (index, file) in group.files.enumerated() {
                let url = file.url
                let isOriginal = (index == 0)
                let isClone = group.sharedWithOriginal.contains(file.path)
                let meta = MetadataHelper.readMetadata(url: url)
                let age = meta.ageDays ?? 0

                let category: SafetyCategory
                let reason: String
                let tags: [SmartTag]
                if isOriginal {
                    category = .keep
                    reason = "Исходная копия файла — защищена от случайного удаления."
                    tags = [SmartTag(text: "Оригинал (сохранить)", icon: "checkmark.seal.fill", tone: .success)]
                } else if isClone {
                    category = .review
                    reason = "Клон APFS файла «\(originalName)»: место на диске у них общее, поэтому удаление почти ничего не освободит."
                    tags = [
                        SmartTag(text: "Клон APFS", icon: "square.on.square.dashed", tone: .info),
                        SmartTag(text: RUFormat.ageTag(age), icon: "clock", tone: .info)
                    ]
                } else {
                    category = .mustDelete
                    reason = "Точная побайтовая копия файла «\(originalName)»."
                    tags = [
                        SmartTag(text: "Точная копия (SHA-256)", icon: "doc.on.doc.fill", tone: .danger),
                        SmartTag(text: RUFormat.ageTag(age), icon: "clock", tone: .warning)
                    ]
                }

                items.append(ClutterItem(
                    title: url.lastPathComponent,
                    subtitle: "Группа \(groupID) · \(abbreviatePath(url.deletingLastPathComponent().path))",
                    url: url,
                    section: .duplicates,
                    sizeBytes: file.allocatedBytes,
                    ageDays: age,
                    unusedDays: meta.unusedDays,
                    category: category,
                    verdictReason: reason,
                    tags: tags,
                    isProtected: isOriginal,
                    isSelected: category == .mustDelete,
                    duplicateGroupID: groupID,
                    isOriginalCopy: isOriginal
                ))
            }
        }
        return items
    }

    func abbreviatePath(_ path: String) -> String {
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }

    private func isBundleKnownToSystem(_ name: String) -> Bool {
        guard checkLaunchServices else { return false }
        let identifier = name.hasSuffix(".savedState") ? String(name.dropLast(".savedState".count)) : name
        guard identifier.split(separator: ".").count >= 3,
              let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) else { return false }
        return !app.path.contains("/.Trash/") && fm.fileExists(atPath: app.path)
    }
}
