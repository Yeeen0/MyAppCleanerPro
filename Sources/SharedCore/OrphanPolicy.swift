import Foundation

/// Rules for folders that seem to belong to a removed application.
public enum OrphanPolicy {
    /// Names that mean "irreplaceable user data" wherever they appear in an app's folder.
    static let preciousNames: Set<String> = [
        "bookmarks", "login data", "cookies", "local storage", "session storage", "user", "saves",
        "servers.dat", "outlook", "solutionpackages", "keychains", ".ssh", ".gnupg", "documents",
        "backups", "backup", "projects", "wallets", "wallet", "keystore", "profiles", "databases"
    ]

    public static func isPrecious(name: String) -> Bool {
        let low = name.lowercased()
        return preciousNames.contains(low) || low.hasPrefix("worlds")
    }

    public struct Verdict: Equatable, Sendable {
        public let category: SafetyCategory
        public let isPreselected: Bool
        public let reason: String
    }

    /// The match between a folder and a missing app is a guess, so only leftovers that nobody has touched
    /// for a while and that hold no user data may be selected in advance.
    public static func evaluate(
        sizeBytes: Int64,
        daysSinceChange: Int?,
        containsPreciousData: Bool
    ) -> Verdict {
        let size = RUFormat.bytes(sizeBytes)
        if containsPreciousData {
            return Verdict(
                category: .review,
                isPreselected: false,
                reason: "Похоже на остаток удалённого приложения (\(size)), но внутри есть профили, сохранения или другие личные данные. Проверьте вручную."
            )
        }
        if let days = daysSinceChange, days < 30 {
            return Verdict(
                category: .review,
                isPreselected: false,
                reason: "Приложение не найдено, но папка менялась \(days == 0 ? "сегодня" : RUFormat.days(days) + " назад") (\(size)). Возможно, ею пользуется другая программа."
            )
        }
        return Verdict(
            category: .mustDelete,
            isPreselected: sizeBytes >= 5_000_000,
            reason: "Похоже на остаток уже удалённого приложения (\(size)). Проверьте перед удалением."
        )
    }

    /// Looks two levels deep: enough for `Default/Login Data`, cheap enough for a full scan.
    public static func containsPreciousData(at url: URL) -> Bool {
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(atPath: url.path) else { return false }
        for child in children.prefix(400) {
            let childURL = url.appendingPathComponent(child)
            if isPrecious(name: child), hasContent(childURL) { return true }
            guard let nested = try? fm.contentsOfDirectory(atPath: childURL.path) else { continue }
            for name in nested.prefix(400) where isPrecious(name: name) {
                if hasContent(childURL.appendingPathComponent(name)) { return true }
            }
        }
        return false
    }

    /// Every sandbox container has an empty `Data/Documents`; only a filled one means user data.
    private static func hasContent(_ url: URL) -> Bool {
        guard !MetadataHelper.isSymbolicLink(at: url) else { return false }
        guard let inside = try? FileManager.default.contentsOfDirectory(atPath: url.path) else {
            return MetadataHelper.measure(at: url).logicalBytes > 0
        }
        return inside.contains { $0 != ".DS_Store" && $0 != ".localized" }
    }

    /// Newest modification date among the folder and its direct children.
    public static func daysSinceChange(at url: URL, now: Date = Date()) -> Int? {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        var newest = (try? url.resourceValues(forKeys: keys))?.contentModificationDate
        let children = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: Array(keys))) ?? []
        for child in children.prefix(400) {
            guard let date = (try? child.resourceValues(forKeys: keys))?.contentModificationDate else { continue }
            if newest.map({ date > $0 }) ?? true { newest = date }
        }
        return newest.map { max(0, Int(now.timeIntervalSince($0) / 86_400)) }
    }
}
