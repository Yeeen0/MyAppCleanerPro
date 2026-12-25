import Foundation

public struct AppVerdict: Sendable {
    public let category: SafetyCategory
    public let reason: String
    public let tags: [SmartTag]
    public let isProtected: Bool
    public let isHardProtected: Bool
}

public enum VerdictEngine {
    // Soft advisory apps: shown as protected by default in normal list,
    // but CAN be unlocked or removed via «Абсолютный удалильщик» because they are NOT SIP/OS files.
    private static let advisoryProtectedKeywords = [
        "ncalayer",
        "kz.pki.",
        "keychain",
        "1password",
        "bitwarden",
        "littlesnitch",
        "tailscale",
        "wireguard",
        "openvpn"
    ]

    /// Folders of a home directory that are never deleted as a whole. Checked for every user in /Users, not only
    /// the current one: the helper runs as root, whose own home is /var/root, so the user's folders used to be
    /// unprotected exactly where a mistake costs most.
    private static let criticalHomeFolders: Set<String> = [
        "Applications", "Desktop", "Documents", "Downloads", "Movies", "Pictures", "Music", "Public",
        "Library", "Library/Application Support", "Library/Caches", "Library/Preferences", "Library/Containers",
        "Library/Group Containers", "Library/Keychains", "Library/LaunchAgents", "Library/Accounts",
        "Library/Mail", "Library/Messages", "Library/Application Support/com.apple.TCC",
        // Deleting these would delete the same files from iCloud and from every other device.
        "Library/Mobile Documents", "Library/Mobile Documents/com~apple~CloudDocs", "Library/CloudStorage",
        ".ssh", ".gnupg", ".Trash"
    ]

    private static let criticalExactDirectories: Set<String> = {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        let rawList: [String] = [
            "/", "/System", "/Applications", "/Library", "/Users", "/private",
            "/private/var", "/private/var/db", "/private/var/db/receipts",
            "/var", "/var/db", "/var/db/receipts",
            "/tmp", "/private/tmp", "/etc", "/private/etc",
            "/usr", "/bin", "/sbin", "/dev",
            "/Library/Application Support", "/Library/Caches", "/Library/Preferences",
            "/Library/LaunchAgents", "/Library/LaunchDaemons", "/Library/PrivilegedHelperTools",
            "/Library/Containers", "/Library/Group Containers", "/Library/Frameworks", "/Library/Extensions",
            "/Volumes", "/opt", "/opt/homebrew", "/Users/Shared",
            home
        ]
        var expanded = Set<String>()
        for entry in rawList + criticalHomeFolders.map({ "\(home)/\($0)" }) {
            expanded.insert(entry)
            let u = URL(fileURLWithPath: entry)
            expanded.insert(u.standardizedFileURL.path)
            expanded.insert(u.resolvingSymlinksInPath().standardizedFileURL.path)
        }
        return expanded
    }()

    /// Hard Red-Line guard: TRUE ONLY for macOS SIP / kernel OS paths, critical root container dirs,
    /// and AppCleaner Pro itself. Never returns true for user-installed Apple apps like Final Cut Pro,
    /// GarageBand, Pages, Keynote, Numbers, or root-owned third-party receipts (.bom/.plist).
    public static func isHardCriticalPath(_ path: String) -> Bool {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.hasPrefix("/") else { return true }
        let url = URL(fileURLWithPath: trimmed)
        let std = url.standardizedFileURL.path
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path

        if criticalExactDirectories.contains(std) || criticalExactDirectories.contains(resolved) {
            return true
        }
        if std.contains("/../") || std.hasSuffix("/..") {
            return true
        }
        // A whole disk (/Volumes/Name) or somebody's whole home folder (/Users/name).
        let parts = std.split(separator: "/")
        if parts.count == 2, parts[0] == "Volumes" || parts[0] == "Users" {
            return true
        }
        if parts.count > 2, parts[0] == "Users",
           criticalHomeFolders.contains(parts.dropFirst(2).joined(separator: "/")) {
            return true
        }
        if MetadataHelper.isSIPProtected(url: url) {
            return true
        }
        let selfBundle = Bundle.main.bundleURL.standardizedFileURL.path
        if selfBundle.hasSuffix(".app") && (std == selfBundle || std.hasPrefix(selfBundle + "/")) {
            return true
        }
        let lowerLast = url.lastPathComponent.lowercased()
        if lowerLast == "appcleaner pro.app" || lowerLast.hasPrefix("com.appcleanerpro.") {
            return true
        }
        return false
    }

    public static func isHardProtectedApp(bundleID: String, url: URL) -> Bool {
        if isHardCriticalPath(url.path) {
            return true
        }
        if bundleID.lowercased().hasPrefix("com.appcleanerpro.") {
            return true
        }
        return false
    }

    public static func isAdvisoryProtectedApp(bundleID: String, name: String) -> Bool {
        let lowBundle = bundleID.lowercased()
        let lowName = name.lowercased()
        for kw in advisoryProtectedKeywords where lowBundle.contains(kw) || lowName.contains(kw) {
            return true
        }
        return false
    }

    /// Backwards-compatible wrapper pointing to the hard red-line guard.
    public static func isProtectedApp(bundleID: String, name: String, url: URL) -> Bool {
        isHardProtectedApp(bundleID: bundleID, url: url) || isAdvisoryProtectedApp(bundleID: bundleID, name: name)
    }

    /// Backwards-compatible path guard: ONLY hard SIP/OS critical paths block deletion.
    /// This allows deleting Final Cut Pro prefs/caches, Adobe .bom/.plist receipts, etc.
    public static func isProtectedPath(_ path: String) -> Bool {
        isHardCriticalPath(path)
    }

    public static func evaluateApp(
        name: String,
        bundleID: String,
        url: URL,
        architecture: AppArchitecture,
        isSystemApp: Bool,
        isRunning: Bool,
        isInDownloads: Bool,
        appBundleBytes: Int64,
        supportDataBytes: Int64,
        cacheBytes: Int64,
        totalBytes: Int64,
        unusedDays: Int?,
        ageDays: Int?,
        useCount: Int?,
        hasLaunchItems: Bool,
        userLocked: Bool = false,
        protectRunningApps: Bool = true,
        unusedThresholdDays: Int = 90
    ) -> AppVerdict {
        let hardProtected = isSystemApp || isHardProtectedApp(bundleID: bundleID, url: url)
        let advisoryProtected = !hardProtected && isAdvisoryProtectedApp(bundleID: bundleID, name: name)
        let runningProtected = isRunning && protectRunningApps
        var tags: [SmartTag] = []

        if hardProtected {
            tags.append(SmartTag(text: "SIP / Ядро macOS", icon: "lock.shield.fill", tone: .protected))
            if isRunning {
                tags.append(SmartTag(text: "Сейчас запущено", icon: "bolt.fill", tone: .success))
            }
            if let unused = unusedDays, unused >= 30 {
                tags.append(SmartTag(text: "Не открывалось \(RUFormat.days(unused))", icon: "clock", tone: .info))
            }
            return AppVerdict(
                category: .protected,
                reason: "Критический системный компонент macOS (SIP) — удалять категорически нельзя.",
                tags: tags,
                isProtected: true,
                isHardProtected: true
            )
        }

        if userLocked {
            tags.append(SmartTag(text: "Защищено вами", icon: "lock.fill", tone: .protected))
            if isRunning {
                tags.append(SmartTag(text: "Сейчас запущено", icon: "bolt.fill", tone: .success))
            }
            return AppVerdict(
                category: .protected,
                reason: "Приложение добавлено в ваш список защиты (замок 🔒). Можно снять защиту или удалить через Абсолютный удалильщик.",
                tags: tags,
                isProtected: true,
                isHardProtected: false
            )
        }

        if advisoryProtected {
            tags.append(SmartTag(text: "Важный сервис", icon: "shield.lefthalf.filled", tone: .protected))
            if isRunning {
                tags.append(SmartTag(text: "Сейчас запущено", icon: "bolt.fill", tone: .success))
            }
            return AppVerdict(
                category: .protected,
                reason: "Важный инструмент безопасности (ЭЦП / VPN / пароли). При необходимости можно удалить через Абсолютный удалильщик.",
                tags: tags,
                isProtected: true,
                isHardProtected: false
            )
        }

        if runningProtected {
            tags.append(SmartTag(text: "Сейчас запущено (закроем при удалении)", icon: "circle.fill", tone: .warning))
        } else if isRunning {
            tags.append(SmartTag(text: "Сейчас запущено", icon: "circle.fill", tone: .success))
        }
        if isInDownloads {
            tags.append(SmartTag(text: "В «Загрузках»", icon: "arrow.down.circle.fill", tone: .danger))
        }
        if let unused = unusedDays {
            if unused >= 180 {
                tags.append(SmartTag(text: "Не использовалось \(RUFormat.days(unused))", icon: "zzz", tone: .danger))
            } else if unused >= 90 {
                tags.append(SmartTag(text: "Не использовалось \(RUFormat.days(unused))", icon: "zzz", tone: .warning))
            } else if unused >= 30 {
                tags.append(SmartTag(text: "Не открывалось \(RUFormat.days(unused))", icon: "clock.fill", tone: .warning))
            } else if unused == 0 {
                tags.append(SmartTag(text: "Запускалось сегодня", icon: "flame.fill", tone: .success))
            } else {
                tags.append(SmartTag(text: "Открывалось \(RUFormat.days(unused)) назад", icon: "checkmark.circle", tone: .success))
            }
        } else if let count = useCount, count == 0, let age = ageDays {
            tags.append(SmartTag(text: "Ни разу не запускалось (\(RUFormat.days(age)))", icon: "questionmark.app.fill", tone: age >= 30 ? .warning : .info))
        } else if let age = ageDays, age >= 30 {
            tags.append(SmartTag(text: "На диске \(RUFormat.days(age))", icon: "calendar", tone: .info))
        }

        if let count = useCount, count > 0 {
            tags.append(SmartTag(text: RUFormat.launches(count), icon: "play.fill", tone: .info))
        }
        if architecture == .intelRosetta {
            tags.append(SmartTag(text: "Intel (Rosetta)", icon: "cpu", tone: .warning))
        }
        if supportDataBytes >= 300_000_000 {
            tags.append(SmartTag(text: "Скрытых данных: \(RUFormat.bytes(supportDataBytes))", icon: "externaldrive.fill", tone: .info))
        }
        if cacheBytes >= 100_000_000 {
            tags.append(SmartTag(text: "Кэш: \(RUFormat.bytes(cacheBytes))", icon: "sparkles", tone: .warning))
        }
        if hasLaunchItems {
            tags.append(SmartTag(text: "Есть автозапуск", icon: "power.circle.fill", tone: .info))
        }

        let lowerName = name.lowercased()
        let looksLikeInstallerApp = isInDownloads || lowerName.hasPrefix("install ") || lowerName.hasSuffix(" installer")

        if looksLikeInstallerApp && !isRunning {
            return AppVerdict(
                category: .mustDelete,
                reason: isInDownloads
                    ? "Приложение лежит прямо в папке «Загрузки» — лучше перенести в Программы или удалить."
                    : "Похоже на временный установщик — после установки его стоит удалить.",
                tags: tags,
                isProtected: false,
                isHardProtected: false
            )
        }

        if let unused = unusedDays, unused >= 180, !isRunning, (useCount ?? 0) <= 1, totalBytes >= 50_000_000 {
            return AppVerdict(
                category: .mustDelete,
                reason: "Не использовалось \(RUFormat.days(unused)) и занимает \(RUFormat.bytes(totalBytes)).",
                tags: tags,
                isProtected: false,
                isHardProtected: false
            )
        }

        if let unused = unusedDays, unused >= unusedThresholdDays, !isRunning {
            return AppVerdict(
                category: .recommended,
                reason: "Вы не открывали это приложение \(RUFormat.days(unused)) — можно освободить \(RUFormat.bytes(totalBytes)).",
                tags: tags,
                isProtected: false,
                isHardProtected: false
            )
        }

        if (useCount ?? -1) == 0, let age = ageDays, age >= 30, !isRunning {
            return AppVerdict(
                category: .recommended,
                reason: "Установлено \(RUFormat.days(age)) назад и ни разу не запускалось.",
                tags: tags,
                isProtected: false,
                isHardProtected: false
            )
        }

        if let unused = unusedDays, unused >= 30 {
            return AppVerdict(
                category: .review,
                reason: "Не запускалось \(RUFormat.days(unused)) — проверьте, нужно ли оно ещё.",
                tags: tags,
                isProtected: false,
                isHardProtected: false
            )
        }

        if totalBytes >= 2_000_000_000 {
            let cacheHint = cacheBytes >= 50_000_000
                ? " Можно безопасно очистить кэш (\(RUFormat.bytes(cacheBytes)))."
                : ""
            return AppVerdict(
                category: .review,
                reason: "Крупное приложение (\(RUFormat.bytes(totalBytes))).\(cacheHint)",
                tags: tags,
                isProtected: false,
                isHardProtected: false
            )
        }

        if let age = ageDays, unusedDays == nil, age >= 120, !isRunning {
            return AppVerdict(
                category: .review,
                reason: "Находится на Mac \(RUFormat.days(age)), дата последнего запуска неизвестна.",
                tags: tags,
                isProtected: false,
                isHardProtected: false
            )
        }

        return AppVerdict(
            category: .keep,
            reason: isRunning
                ? "Активно работает прямо сейчас."
                : "Вы регулярно пользуетесь этим приложением.",
            tags: tags,
            isProtected: false,
            isHardProtected: false
        )
    }

    public static func evaluateInstaller(
        name: String,
        sizeBytes: Int64,
        ageDays: Int,
        matchesInstalledApp: String?
    ) -> (SafetyCategory, String, [SmartTag]) {
        var tags: [SmartTag] = [
            SmartTag(text: "Валяется \(RUFormat.days(ageDays))", icon: "clock.fill", tone: ageDays >= 14 ? .danger : .warning)
        ]
        if let installed = matchesInstalledApp {
            tags.append(SmartTag(text: "Уже установлено: \(installed)", icon: "checkmark.circle.fill", tone: .danger))
            return (
                .mustDelete,
                "Установщик уже установленного приложения (\(installed)) — валяется \(RUFormat.days(ageDays)).",
                tags
            )
        }
        if ageDays >= 14 {
            return (
                .mustDelete,
                "Старый установщик валяется \(RUFormat.days(ageDays)) без дела (\(RUFormat.bytes(sizeBytes))).",
                tags
            )
        }
        return (
            .recommended,
            "Свежий установщик (\(RUFormat.days(ageDays))) — после установки файл не нужен.",
            tags
        )
    }
}
