import Foundation

extension HiddenDataScanner {
    private static func isWrapperDirectory(name: String, parentName: String) -> Bool {
        let low = name.lowercased()
        let parentLow = parentName.lowercased()
        if wrapperDirNames.contains(low) { return true }
        if parentLow == "partitions" || parentLow == "profiles" { return true }
        if low.hasPrefix("profile ") || low.hasPrefix("wv2profile_") || low.hasPrefix("account-") || low == "guest profile" { return true }
        return false
    }

    private static func relativeDisplayPath(of url: URL, from rootURL: URL) -> String {
        let rootPath = rootURL.standardizedFileURL.path
        let fullPath = url.standardizedFileURL.path
        if fullPath.hasPrefix(rootPath + "/") {
            return String(fullPath.dropFirst(rootPath.count + 1))
        }
        return url.lastPathComponent
    }

    public static func auditAppDirectory(
        rootURL: URL,
        appName: String,
        appBundlePath: String?,
        maxDepth: Int = 6
    ) -> [AppInternalDataItem] {
        guard fm.fileExists(atPath: rootURL.path) else { return [] }
        var findings: [AppInternalDataItem] = []
        let skipNames: Set<String> = [".ds_store", ".localized", ".git", "node_modules"]

        func walk(dir: URL, depth: Int) {
            guard depth <= maxDepth else { return }
            let parentName = dir.lastPathComponent
            let parentLow = parentName.lowercased()
            guard let children = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: []
            ) else { return }

            for child in children {
                let name = child.lastPathComponent
                let low = name.lowercased()
                if skipNames.contains(low) { continue }
                if low.hasSuffix(".app") || low.hasSuffix(".appbundle") || low.hasSuffix(".framework") { continue }
                // Skip Steam game install folder — handled by account-aware SteamAuditResult.
                if appName.lowercased() == "steam" && parentLow == "steamapps" && low == "common" { continue }
                if MetadataHelper.isSymbolicLink(at: child) { continue }
                let std = child.standardizedFileURL.path
                if VerdictEngine.isHardCriticalPath(std) { continue }

                let isDir = (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                let size = MetadataHelper.fastDirectorySizeIncludingHidden(at: child)
                let minThreshold: Int64 = (low == "saves" || low.hasPrefix("worlds") || low == "servers.dat") ? 1_000_000 : 5_000_000
                guard size >= minThreshold else { continue }

                // Check wrapper directories first so we drill down cleanly instead of flagging them as leaves.
                if isDir && isWrapperDirectory(name: name, parentName: parentName) {
                    walk(dir: child, depth: depth + 1)
                    continue
                }

                if let info = classifyInternalEntry(name: name, parentName: parentName, appName: appName, sizeBytes: size) {
                    let meta = MetadataHelper.readMetadata(url: child)
                    findings.append(AppInternalDataItem(
                        appName: appName,
                        appBundlePath: appBundlePath,
                        title: info.title,
                        relativePath: relativeDisplayPath(of: child, from: rootURL),
                        url: child,
                        sizeBytes: size,
                        ageDays: meta.ageDays,
                        safety: info.safety,
                        explanation: info.explanation,
                        kindLabel: info.kindLabel
                    ))
                    // Stop descending once emitted as a leaf finding to avoid double counting.
                    continue
                }

                // For unclassified directories, descend if there's still room; or flag as heavy review item at depth 1-2.
                if isDir && depth < maxDepth {
                    let countBefore = findings.count
                    walk(dir: child, depth: depth + 1)
                    if findings.count == countBefore && depth <= 2 && size >= 100_000_000 {
                        let meta = MetadataHelper.readMetadata(url: child)
                        findings.append(AppInternalDataItem(
                            appName: appName,
                            appBundlePath: appBundlePath,
                            title: name,
                            relativePath: relativeDisplayPath(of: child, from: rootURL),
                            url: child,
                            sizeBytes: size,
                            ageDays: meta.ageDays,
                            safety: .reviewHeavy,
                            explanation: "Крупная внутренняя папка приложения — проверьте содержимое перед удалением.",
                            kindLabel: "Внутренняя папка"
                        ))
                    }
                } else if isDir && depth <= 2 && size >= 100_000_000 {
                    let meta = MetadataHelper.readMetadata(url: child)
                    findings.append(AppInternalDataItem(
                        appName: appName,
                        appBundlePath: appBundlePath,
                        title: name,
                        relativePath: relativeDisplayPath(of: child, from: rootURL),
                        url: child,
                        sizeBytes: size,
                        ageDays: meta.ageDays,
                        safety: .reviewHeavy,
                        explanation: "Крупная внутренняя папка приложения — проверьте содержимое перед удалением.",
                        kindLabel: "Внутренняя папка"
                    ))
                }
            }
        }

        walk(dir: rootURL, depth: 0)
        return findings
    }

    private static func resolveAppIdentity(
        rawName: String,
        vendor: String? = nil,
        installedApps: [InstalledAppItem]
    ) -> (appName: String, bundlePath: String?) {
        let low = rawName.lowercased()
        let fullKey = vendor.map { "\($0.lowercased())/\(low)" } ?? low

        let explicitMap: [String: (name: String, bundleMatch: String)] = [
            "google/chrome": ("Google Chrome", "chrome"),
            "chrome": ("Google Chrome", "chrome"),
            "arc": ("Arc", "arc"),
            "arc/user data": ("Arc", "arc"),
            "bravesoftware/brave-browser": ("Brave Browser", "brave"),
            "brave-browser": ("Brave Browser", "brave"),
            "microsoft edge": ("Microsoft Edge", "edge"),
            "yandex/yandexbrowser": ("Yandex Browser", "yandex"),
            "yandexbrowser": ("Yandex Browser", "yandex"),
            "com.operasoftware.opera": ("Opera", "opera"),
            "com.operasoftware.operagx": ("Opera GX", "operagx"),
            "vivaldi": ("Vivaldi", "vivaldi"),
            "firefox": ("Firefox", "firefox"),
            "mozilla/firefox": ("Firefox", "firefox"),
            "com.microsoft.teams2": ("Microsoft Teams", "teams"),
            "ubf8t346g9.com.microsoft.teams": ("Microsoft Teams", "teams"),
            "ubf8t346g9.office": ("Microsoft Office", "microsoft word"),
            "com.microsoft.word": ("Microsoft Office", "microsoft word"),
            "com.microsoft.excel": ("Microsoft Office", "microsoft excel"),
            "com.microsoft.powerpoint": ("Microsoft Office", "microsoft powerpoint"),
            "com.microsoft.outlook": ("Microsoft Office", "microsoft outlook"),
            "com.microsoft.onedrive-mac": ("Microsoft OneDrive", "onedrive"),
            "ubf8t346g9.onedrivesyncclientsuite": ("Microsoft OneDrive", "onedrive"),
            "code": ("Visual Studio Code", "visual studio code"),
            "minecraft": ("Minecraft / TLauncher", "tlauncher"),
            "tlauncher": ("Minecraft / TLauncher", "tlauncher"),
            "antigravity": ("Antigravity", "antigravity"),
            "antigravity ide": ("Antigravity", "antigravity"),
            "yandexmusic": ("Yandex Music", "yandex"),
            "steam": ("Steam", "steam"),
            "wineskin": ("Wineskin", "wineskin"),
            "com.apple.podcasts": ("Подкасты Apple", "podcasts"),
            "243lu875e5.groups.com.apple.podcasts": ("Подкасты Apple", "podcasts"),
            "com.apple.ibooksx": ("Книги Apple", "books"),
            "ru.keepcoder.telegram": ("Telegram", "telegram"),
            "6n38vws5bx.ru.keepcoder.telegram": ("Telegram", "telegram"),
            "telegram desktop": ("Telegram Desktop", "telegram"),
            "net.whatsapp.whatsapp": ("WhatsApp", "whatsapp"),
            "group.net.whatsapp.whatsapp.shared": ("WhatsApp", "whatsapp"),
            "discord": ("Discord", "discord")
        ]

        if low.hasSuffix(".ru.keepcoder.telegram") {
            let bundle = installedApps.first { $0.name.lowercased().contains("telegram") || $0.bundleID.lowercased().contains("telegram") }?.url.path
            return ("Telegram", bundle)
        }
        if low.hasSuffix(".whatsapp.shared") {
            let bundle = installedApps.first { $0.name.lowercased().contains("whatsapp") || $0.bundleID.lowercased().contains("whatsapp") }?.url.path
            return ("WhatsApp", bundle)
        }

        if let mapped = explicitMap[fullKey] ?? explicitMap[low] {
            let bundle = installedApps.first {
                $0.name.lowercased().contains(mapped.bundleMatch) || $0.bundleID.lowercased().contains(mapped.bundleMatch)
            }?.url.path
            return (mapped.name, bundle)
        }

        // Exact or fuzzy match against installed apps by bundleID or normalized name.
        if let match = installedApps.first(where: {
            let bID = $0.bundleID.lowercased()
            let n = $0.name.lowercased()
            return (!bID.isEmpty && (low == bID || low.hasSuffix("." + bID)))
                || n == low
                || (low.count >= 4 && n.replacingOccurrences(of: " ", with: "") == low.replacingOccurrences(of: " ", with: ""))
        }) {
            return (match.name, match.url.path)
        }

        return (rawName, nil)
    }

    public static func scanAllAppsInternalData(
        installedApps: [InstalledAppItem] = [],
        homeDirectory: String? = nil,
        isCancelled: (() -> Bool)? = nil
    ) -> [AppInternalAuditGroup] {
        let baseHome = homeDirectory ?? home
        var groupsByKey: [String: (name: String, bundlePath: String?, roots: [String], items: [AppInternalDataItem])] = [:]
        var seenItemPaths = Set<String>()

        func merge(appName: String, bundlePath: String?, rootPath: String, items: [AppInternalDataItem]) {
            guard !items.isEmpty else { return }
            let key = appName.lowercased()
            var entry = groupsByKey[key] ?? (name: appName, bundlePath: bundlePath, roots: [], items: [])
            if entry.bundlePath == nil, let bp = bundlePath { entry.bundlePath = bp }
            if !entry.roots.contains(rootPath) { entry.roots.append(rootPath) }
            for item in items {
                let p = item.url.standardizedFileURL.path
                if seenItemPaths.insert(p).inserted {
                    entry.items.append(item)
                }
            }
            groupsByKey[key] = entry
        }

        // 1. ~/Library/Application Support
        let appSupportRoot = URL(fileURLWithPath: "\(baseHome)/Library/Application Support")
        let skippedAppSupport: Set<String> = [
            "cloudkit", "addressbook", "knowledge", "syncservices", "dock",
            "mobilesync", "appcleanerpro", "icloud", "icdd", "animoji"
        ]
        let vendorWrappers: Set<String> = ["google", "microsoft", "adobe", "bravesoftware", "yandex", "mozilla"]

        if let children = try? fm.contentsOfDirectory(at: appSupportRoot, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            for child in children {
                if isCancelled?() == true { return [] }
                let name = child.lastPathComponent
                let low = name.lowercased()
                if low.hasPrefix("com.apple.") || skippedAppSupport.contains(low) || low.hasPrefix("callhistory") { continue }
                if MetadataHelper.isSymbolicLink(at: child) { continue }
                guard (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }

                if vendorWrappers.contains(low) {
                    if let subKids = try? fm.contentsOfDirectory(at: child, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
                        for sub in subKids {
                            guard (try? sub.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
                            let sz = MetadataHelper.fastDirectorySizeIncludingHidden(at: sub)
                            guard sz >= 15_000_000 else { continue }
                            let identity = resolveAppIdentity(rawName: sub.lastPathComponent, vendor: name, installedApps: installedApps)
                            let items = auditAppDirectory(rootURL: sub, appName: identity.appName, appBundlePath: identity.bundlePath)
                            merge(appName: identity.appName, bundlePath: identity.bundlePath, rootPath: sub.path, items: items)
                        }
                    }
                    continue
                }

                let sz = MetadataHelper.fastDirectorySizeIncludingHidden(at: child)
                guard sz >= 15_000_000 else { continue }
                let identity = resolveAppIdentity(rawName: name, installedApps: installedApps)
                let items = auditAppDirectory(rootURL: child, appName: identity.appName, appBundlePath: identity.bundlePath)
                merge(appName: identity.appName, bundlePath: identity.bundlePath, rootPath: child.path, items: items)
            }
        }

        // 2. ~/Library/Containers
        let containersRoot = URL(fileURLWithPath: "\(baseHome)/Library/Containers")
        let allowedAppleContainers: Set<String> = ["com.apple.podcasts", "com.apple.ibooksx"]
        if let containers = try? fm.contentsOfDirectory(at: containersRoot, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for container in containers {
                if isCancelled?() == true { return [] }
                let name = container.lastPathComponent
                let low = name.lowercased()
                if low.hasPrefix("com.apple.") && !allowedAppleContainers.contains(low) { continue }
                let sz = MetadataHelper.fastDirectorySizeIncludingHidden(at: container)
                guard sz >= 20_000_000 else { continue }

                let identity = resolveAppIdentity(rawName: name, installedApps: installedApps)
                var items: [AppInternalDataItem] = []

                // Directly report sandbox Data/Library/Caches if >= 5 MB (avoids noisy sub-entries).
                let sandboxCaches = container.appendingPathComponent("Data/Library/Caches")
                if fm.fileExists(atPath: sandboxCaches.path) {
                    let cSize = MetadataHelper.fastDirectorySizeIncludingHidden(at: sandboxCaches)
                    if cSize >= 5_000_000 {
                        let meta = MetadataHelper.readMetadata(url: sandboxCaches)
                        items.append(AppInternalDataItem(
                            appName: identity.appName,
                            appBundlePath: identity.bundlePath,
                            title: "Кэш контейнера (Library/Caches)",
                            relativePath: "Data/Library/Caches",
                            url: sandboxCaches,
                            sizeBytes: cSize,
                            ageDays: meta.ageDays,
                            safety: .safeToDelete,
                            explanation: "Временный кэш приложения внутри песочницы macOS — безопасно очистить.",
                            kindLabel: "Кэш контейнера"
                        ))
                    }
                }

                let sandboxAppSupport = container.appendingPathComponent("Data/Library/Application Support")
                if fm.fileExists(atPath: sandboxAppSupport.path) {
                    items.append(contentsOf: auditAppDirectory(
                        rootURL: sandboxAppSupport,
                        appName: identity.appName,
                        appBundlePath: identity.bundlePath
                    ))
                }

                let sandboxDocs = container.appendingPathComponent("Data/Documents")
                if fm.fileExists(atPath: sandboxDocs.path) && allowedAppleContainers.contains(low) {
                    items.append(contentsOf: auditAppDirectory(
                        rootURL: sandboxDocs,
                        appName: identity.appName,
                        appBundlePath: identity.bundlePath
                    ))
                }

                merge(appName: identity.appName, bundlePath: identity.bundlePath, rootPath: container.path, items: items)
            }
        }

        // 3. ~/Library/Group Containers
        let groupRoot = URL(fileURLWithPath: "\(baseHome)/Library/Group Containers")
        let allowedAppleGroups: Set<String> = ["243lu875e5.groups.com.apple.podcasts"]
        if let groups = try? fm.contentsOfDirectory(at: groupRoot, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for grp in groups {
                if isCancelled?() == true { return [] }
                let name = grp.lastPathComponent
                let low = name.lowercased()
                if (low.hasPrefix("group.com.apple.") || low.hasPrefix("com.apple.")) && !allowedAppleGroups.contains(low) { continue }
                let sz = MetadataHelper.fastDirectorySizeIncludingHidden(at: grp)
                guard sz >= 20_000_000 else { continue }

                let identity = resolveAppIdentity(rawName: name, installedApps: installedApps)
                let items = auditAppDirectory(rootURL: grp, appName: identity.appName, appBundlePath: identity.bundlePath)
                merge(appName: identity.appName, bundlePath: identity.bundlePath, rootPath: grp.path, items: items)
            }
        }

        // Sort items inside each group and sort groups by reclaimable/review bytes descending.
        return groupsByKey.values.compactMap { entry in
            guard !entry.items.isEmpty else { return nil }
            let sortedItems = entry.items.sorted { lhs, rhs in
                if lhs.safety.sortRank != rhs.safety.sortRank {
                    return lhs.safety.sortRank < rhs.safety.sortRank
                }
                return lhs.sizeBytes > rhs.sizeBytes
            }
            return AppInternalAuditGroup(
                appName: entry.name,
                appBundlePath: entry.bundlePath,
                rootPaths: entry.roots,
                items: sortedItems
            )
        }
        .sorted { lhs, rhs in
            let lScore = lhs.safeToDeleteBytes + lhs.reviewBytes
            let rScore = rhs.safeToDeleteBytes + rhs.reviewBytes
            if lScore != rScore { return lScore > rScore }
            return lhs.totalAuditedBytes > rhs.totalAuditedBytes
        }
    }
}
