import Foundation

/// Commands accepted through `appcleanerpro://…`, used by the Finder extension, Shortcuts and scripts.
///
/// Any web page can open such a link, so nothing here deletes files: `absolute-delete` only fills the queue
/// that the user then confirms, and battery values are limited to the same safe range as the slider.
public enum AppURLCommand: Equatable, Sendable {
    case open
    case toggleHiddenFiles
    case setHidden(Bool, paths: [String])
    case queueForDeletion(paths: [String])
    case battery(BatteryChange)

    public struct BatteryChange: Equatable, Sendable {
        public var limitPercent: Int?
        public var enabled: Bool?
        public var topUpOnce: Bool?

        public init(limitPercent: Int? = nil, enabled: Bool? = nil, topUpOnce: Bool? = nil) {
            self.limitPercent = limitPercent
            self.enabled = enabled
            self.topUpOnce = topUpOnce
        }

        public func apply(to config: inout BatteryLimitConfig) {
            if let limitPercent {
                config.limitPercent = limitPercent
                config.enabled = limitPercent < 100
            }
            if let enabled { config.enabled = enabled }
            if let topUpOnce { config.topUpOnce = topUpOnce }
        }
    }

    public static func parse(_ url: URL) -> AppURLCommand? {
        guard url.scheme?.lowercased() == "appcleanerpro" else { return nil }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let paths = items.filter { $0.name == "path" }.compactMap(\.value).filter { $0.hasPrefix("/") }
        func value(_ name: String) -> String? { items.first { $0.name.lowercased() == name }?.value }

        switch (url.host ?? "").lowercased() {
        case "toggle-hidden":
            return .toggleHiddenFiles
        case "hide-item":
            return paths.isEmpty ? .open : .setHidden(true, paths: paths)
        case "unhide-item":
            return paths.isEmpty ? .open : .setHidden(false, paths: paths)
        case "absolute-delete":
            return .queueForDeletion(paths: paths)
        case "battery":
            let limit = value("limit").flatMap(Int.init).flatMap { (50...100).contains($0) ? $0 : nil }
            let change = BatteryChange(
                limitPercent: limit,
                enabled: value("enabled").flatMap(flag),
                topUpOnce: value("topup").flatMap(flag)
            )
            return change == BatteryChange() ? .open : .battery(change)
        default:
            return .open
        }
    }

    private static func flag(_ text: String) -> Bool? {
        switch text.lowercased() {
        case "1", "true", "yes", "on": return true
        case "0", "false", "no", "off": return false
        default: return nil
        }
    }
}
