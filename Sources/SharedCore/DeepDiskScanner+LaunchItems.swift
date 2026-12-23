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
    func scanPluginsAndWidgets() -> [ClutterItem] {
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
        // Extensions of Chromium browsers (strictly <browser>/<profile>/Extensions/<extId>/<version>/manifest.json)
        let browsers: [(path: String, title: String)] = [
            ("Google/Chrome", "Chrome"),
            ("BraveSoftware/Brave-Browser", "Brave"),
            ("Arc/User Data", "Arc"),
            ("Microsoft Edge", "Edge"),
            ("Vivaldi", "Vivaldi")
        ]
        for browser in browsers {
            let root = URL(fileURLWithPath: "\(home)/Library/Application Support/\(browser.path)")
            guard let profiles = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            for profile in profiles {
                let extensionsURL = profile.appendingPathComponent("Extensions")
                guard let folders = try? fm.contentsOfDirectory(at: extensionsURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
                for folder in folders where folder.lastPathComponent != "Temp" {
                    guard seen.insert(folder.standardizedFileURL.path).inserted else { continue }
                    let size = MetadataHelper.fastDirectorySizeIncludingHidden(at: folder)
                    let meta = MetadataHelper.readMetadata(url: folder)
                    let age = meta.ageDays ?? 0
                    items.append(ClutterItem(
                        title: BrowserExtensionName.resolve(in: folder) ?? folder.lastPathComponent,
                        subtitle: "Расширение \(browser.title) · \(profile.lastPathComponent)",
                        url: folder,
                        section: .pluginsAndWidgets,
                        sizeBytes: size,
                        ageDays: age,
                        unusedDays: meta.unusedDays,
                        category: .review,
                        verdictReason: "Установленное расширение \(browser.title) (\(profile.lastPathComponent)). Удалять лучше в самом браузере.",
                        tags: [
                            SmartTag(text: "Расширение \(browser.title)", icon: "globe", tone: .info),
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
