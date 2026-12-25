import Foundation

extension DeepDiskScanner {
    // MARK: - 6. LaunchAgents / LaunchDaemons
    func scanLaunchItems() -> [ClutterItem] {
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

                let origin = LaunchItemPolicy.origin(label: label, executable: execPath)
                let targetExists = LaunchItemPolicy.executableExists(execPath)
                let size = MetadataHelper.fileOrDirectorySize(at: url)
                let meta = MetadataHelper.readMetadata(url: url)

                let category: SafetyCategory
                let reason: String
                var tags: [SmartTag] = [SmartTag(text: labelDesc, icon: "power.circle.fill", tone: isRootOwned ? .info : .warning)]
                var isProtected = false

                if origin == .system {
                    category = .protected
                    reason = "Системный фоновый процесс — удалять нельзя."
                    tags.append(SmartTag(text: "Защищено", icon: "lock.shield.fill", tone: .protected))
                    isProtected = true
                } else if !targetExists, let execPath {
                    category = .mustDelete
                    reason = "Сломанный автозапуск: файл \(execPath) больше не существует."
                    tags.append(SmartTag(text: "Программа удалена", icon: "exclamationmark.triangle.fill", tone: .danger))
                } else if origin == .imitatesApple {
                    category = .review
                    reason = "Имя как у службы Apple, но запускается посторонняя программа: \(execPath ?? "неизвестно"). Проверьте, откуда она."
                    tags.append(SmartTag(text: "Маскируется под Apple", icon: "theatermasks.fill", tone: .danger))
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
    public func scanPluginsAndWidgets() -> [ClutterItem] {
        var dirs: [(String, String, Bool)] = [
            ("\(home)/Library/PreferencePanes", "Панель настроек", false),
            ("\(home)/Library/QuickLook", "QuickLook плагин", false),
            ("\(home)/Library/Spotlight", "Spotlight плагин", false),
            ("\(home)/Library/Screen Savers", "Заставка", false),
            ("\(home)/Library/Internet Plug-Ins", "Браузерный плагин", false),
            ("\(home)/Library/Contextual Menu Items", "Пункт контекстного меню", false),
            ("\(home)/Library/Services", "Служба macOS", false),
            ("\(home)/Library/Widgets", "Виджет", false)
        ]
        if includeSystemLocations {
            dirs.append(contentsOf: [
                ("\(systemLibraryPath)/PreferencePanes", "Системная панель настроек", true),
                ("\(systemLibraryPath)/QuickLook", "QuickLook плагин", true),
                ("\(systemLibraryPath)/Spotlight", "Spotlight плагин", true),
                ("\(systemLibraryPath)/Screen Savers", "Заставка", true),
                ("\(systemLibraryPath)/Internet Plug-Ins", "Браузерный плагин", true),
                ("\(systemLibraryPath)/Contextual Menu Items", "Пункт контекстного меню", true),
                ("\(systemLibraryPath)/Services", "Служба macOS", true),
                ("\(systemLibraryPath)/Widgets", "Виджет", true),
                ("\(systemLibraryPath)/PrivilegedHelperTools", "Привилегированный хелпер", true)
            ])
        }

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
        // Extensions of Chromium browsers: Chrome, Arc, Brave, Edge, Yandex, Opera, Opera GX, Vivaldi
        let browsers: [(path: String, title: String)] = [
            ("Google/Chrome", "Chrome"),
            ("Arc/User Data", "Arc"),
            ("BraveSoftware/Brave-Browser", "Brave"),
            ("Microsoft Edge", "Edge"),
            ("Yandex/YandexBrowser", "Yandex"),
            ("com.operasoftware.Opera", "Opera"),
            ("com.operasoftware.OperaGX", "Opera GX"),
            ("Vivaldi", "Vivaldi")
        ]

        func appendChromiumExtensions(in extensionsURL: URL, browserTitle: String, profileLabel: String) {
            guard let folders = try? fm.contentsOfDirectory(at: extensionsURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return }
            for folder in folders where folder.lastPathComponent != "Temp" {
                guard seen.insert(folder.standardizedFileURL.path).inserted else { continue }
                let size = MetadataHelper.fastDirectorySizeIncludingHidden(at: folder)
                let meta = MetadataHelper.readMetadata(url: folder)
                let age = meta.ageDays ?? 0
                items.append(ClutterItem(
                    title: BrowserExtensionName.resolve(in: folder) ?? folder.lastPathComponent,
                    subtitle: "Расширение \(browserTitle) · \(profileLabel)",
                    url: folder,
                    section: .pluginsAndWidgets,
                    sizeBytes: size,
                    ageDays: age,
                    unusedDays: meta.unusedDays,
                    category: .review,
                    verdictReason: "Установленное расширение \(browserTitle) (\(profileLabel)). Удалять лучше в самом браузере.",
                    tags: [
                        SmartTag(text: "Расширение \(browserTitle)", icon: "globe", tone: .info),
                        SmartTag(text: RUFormat.ageTag(age), icon: "clock", tone: .info)
                    ],
                    isProtected: false,
                    isSelected: false
                ))
            }
        }

        for browser in browsers {
            let root = URL(fileURLWithPath: "\(home)/Library/Application Support/\(browser.path)")
            // Opera stores Extensions directly under its root directory as well as profile directories.
            appendChromiumExtensions(
                in: root.appendingPathComponent("Extensions"),
                browserTitle: browser.title,
                profileLabel: "Default"
            )
            guard let profiles = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { continue }
            for profile in profiles where profile.lastPathComponent != "Extensions" {
                appendChromiumExtensions(
                    in: profile.appendingPathComponent("Extensions"),
                    browserTitle: browser.title,
                    profileLabel: profile.lastPathComponent
                )
            }
        }

        // Firefox extensions (.xpi files inside ~/Library/Application Support/Firefox/Profiles/<profile>/extensions)
        let firefoxProfilesRoot = URL(fileURLWithPath: "\(home)/Library/Application Support/Firefox/Profiles")
        if let profiles = try? fm.contentsOfDirectory(at: firefoxProfilesRoot, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            for profile in profiles {
                let namesByID = firefoxAddonNames(in: profile)
                let extDir = profile.appendingPathComponent("extensions")
                guard let addons = try? fm.contentsOfDirectory(at: extDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
                for addon in addons where addon.pathExtension.lowercased() == "xpi" {
                    guard seen.insert(addon.standardizedFileURL.path).inserted else { continue }
                    let addonID = addon.deletingPathExtension().lastPathComponent
                    let displayTitle = namesByID[addonID] ?? addonID
                    let size = MetadataHelper.fastDirectorySizeIncludingHidden(at: addon)
                    let meta = MetadataHelper.readMetadata(url: addon)
                    let age = meta.ageDays ?? 0
                    items.append(ClutterItem(
                        title: displayTitle,
                        subtitle: "Расширение Firefox · \(profile.lastPathComponent)",
                        url: addon,
                        section: .pluginsAndWidgets,
                        sizeBytes: size,
                        ageDays: age,
                        unusedDays: meta.unusedDays,
                        category: .review,
                        verdictReason: "Установленное расширение Firefox (\(profile.lastPathComponent)). Удалять лучше в самом браузере.",
                        tags: [
                            SmartTag(text: "Расширение Firefox", icon: "globe", tone: .info),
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

    private func firefoxAddonNames(in profileURL: URL) -> [String: String] {
        let jsonURL = profileURL.appendingPathComponent("extensions.json")
        guard let data = try? Data(contentsOf: jsonURL),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let addons = root["addons"] as? [[String: Any]] else {
            return [:]
        }
        var map: [String: String] = [:]
        for addon in addons {
            guard let id = addon["id"] as? String else { continue }
            if let locale = addon["defaultLocale"] as? [String: Any],
               let name = locale["name"] as? String, !name.isEmpty {
                map[id] = name
            }
        }
        return map
    }
}
