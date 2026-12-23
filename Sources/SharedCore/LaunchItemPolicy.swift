import Foundation

/// Rules for judging LaunchAgents and LaunchDaemons that live outside /System.
public enum LaunchItemPolicy {
    public enum Origin: Equatable, Sendable {
        /// Part of macOS or of this app.
        case system
        /// The label starts with `com.apple.`, but the program is not Apple's. A classic malware disguise.
        case imitatesApple
        case thirdParty
    }

    public static func origin(label: String, executable: String?) -> Origin {
        let low = label.lowercased()
        if low.hasPrefix("com.appcleanerpro.") { return .system }
        guard low.hasPrefix("com.apple.") else { return .thirdParty }
        guard let executable, executable.hasPrefix("/") else { return .system }
        return MetadataHelper.isSIPProtected(url: URL(fileURLWithPath: executable)) ? .system : .imitatesApple
    }

    /// False only when the program is certainly gone. A bare name is resolved by launchd through PATH, and a
    /// program on an unmounted disk will be back, so neither makes the item "broken".
    public static func executableExists(_ path: String?) -> Bool {
        guard let path, path.hasPrefix("/") else { return true }
        if FileManager.default.fileExists(atPath: path) { return true }
        let parts = path.split(separator: "/")
        if parts.count >= 2, parts[0] == "Volumes" {
            return !FileManager.default.fileExists(atPath: "/Volumes/\(parts[1])")
        }
        return false
    }
}

enum BrowserExtensionName {
    /// Reads the name from the manifest, following the `__MSG_key__` placeholder into `_locales`.
    static func resolve(in folder: URL) -> String? {
        let versions = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        for version in versions {
            guard let manifest = json(at: version.appendingPathComponent("manifest.json")),
                  let name = manifest["name"] as? String else { continue }
            guard name.hasPrefix("__MSG_"), name.hasSuffix("__") else { return name }
            let key = String(name.dropFirst(6).dropLast(2)).lowercased()
            let fallback = (manifest["default_locale"] as? String) ?? "en"
            for locale in ["ru", fallback, "en"] {
                let file = version.appendingPathComponent("_locales/\(locale)/messages.json")
                guard let messages = json(at: file),
                      let entry = messages.first(where: { $0.key.lowercased() == key })?.value as? [String: Any],
                      let text = entry["message"] as? String, !text.isEmpty else { continue }
                return text
            }
        }
        return nil
    }

    private static func json(at url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}
