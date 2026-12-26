import Foundation

/// Frozen confirmation envelope for one incoming `appcleanerpro://` URL (`#32`).
/// Ensures a second incoming URL NEVER overwrites an already-displayed confirmation dialog.
public struct PendingURLRequest: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let receivedAt: Date
    public let command: AppURLCommand

    public init(id: UUID = UUID(), receivedAt: Date = Date(), command: AppURLCommand) {
        self.id = id
        self.receivedAt = receivedAt
        self.command = command
    }
}

/// Commands accepted through `appcleanerpro://…`.
///
/// Custom URL schemes do NOT authenticate the caller (any webpage, script, or extension can open them).
/// Therefore ALL incoming URLs are treated as untrusted input: strictly validated with length/count/path
/// limits, and every state-mutating action requires explicit UI confirmation before execution.
public enum AppURLCommand: Equatable, Sendable {
    public static let maxURLLength = 8192
    public static let maxPathCount = 50
    public static let maxPathLength = 1024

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

    /// Default confirmation policy (`#32`):
    /// - `.open` brings the window to front immediately;
    /// - `.toggleHiddenFiles`, `.setHidden`, and `.queueForDeletion` ALWAYS require explicit UI confirmation;
    /// - `.battery` requires confirmation unless the user opted into `allowUnconfirmedBatteryURLs` (applies to ALL callers).
    public var requiresConfirmation: Bool {
        requiresConfirmation(allowUnconfirmedBatteryURLs: false)
    }

    public func requiresConfirmation(allowUnconfirmedBatteryURLs: Bool) -> Bool {
        switch self {
        case .open:
            return false
        case .toggleHiddenFiles, .setHidden, .queueForDeletion:
            return true
        case .battery:
            return !allowUnconfirmedBatteryURLs
        }
    }

    public var confirmationTitle: String {
        switch self {
        case .open:
            return "Открыть AppCleaner Pro"
        case .toggleHiddenFiles:
            return "Переключить скрытые файлы в Finder?"
        case .setHidden(let hidden, _):
            return hidden ? "Скрыть выбранные объекты?" : "Сделать выбранные объекты видимыми?"
        case .queueForDeletion:
            return "Добавить объекты в очередь удаления?"
        case .battery:
            return "Изменить настройки зарядки батареи?"
        }
    }

    public var confirmationMessage: String {
        switch self {
        case .open:
            return ""
        case .toggleHiddenFiles:
            return "Поступила внешняя ссылка appcleanerpro://toggle-hidden. Изменить настройку показа скрытых файлов в Finder?"
        case .setHidden(let hidden, let paths):
            let verb = hidden ? "скрыть (chflags hidden)" : "сделать видимыми (chflags nohidden)"
            let preview = paths.prefix(5).joined(separator: "\n")
            let suffix = paths.count > 5 ? "\n…и ещё \(paths.count - 5)" : ""
            return "Поступила внешняя ссылка. Вы хотите \(verb) \(RUFormat.items(paths.count))?\n\n\(preview)\(suffix)"
        case .queueForDeletion(let paths):
            let preview = paths.prefix(5).joined(separator: "\n")
            let suffix = paths.count > 5 ? "\n…и ещё \(paths.count - 5)" : ""
            return "Поступила внешняя ссылка для добавления \(RUFormat.items(paths.count)) в очередь «Абсолютного удалильщика» (удаление НЕ запустится автоматически):\n\n\(preview)\(suffix)"
        case .battery(let change):
            var parts: [String] = []
            if let limit = change.limitPercent { parts.append("лимит \(limit)%") }
            if let enabled = change.enabled { parts.append(enabled ? "включить лимит" : "выключить лимит") }
            if let topUp = change.topUpOnce { parts.append(topUp ? "разовая дозарядка до 100%" : "отменить разовую дозарядку") }
            return "Поступила внешняя ссылка на изменение параметров зарядки AppleSMC: \(parts.joined(separator: ", ")). Применить?"
        }
    }

    public static func parse(_ url: URL) -> AppURLCommand? {
        guard url.scheme?.lowercased() == "appcleanerpro" else { return nil }
        guard url.absoluteString.count <= maxURLLength else { return nil }

        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let rawPaths = items.filter { $0.name == "path" }.compactMap(\.value)
        guard rawPaths.count <= maxPathCount else { return nil }

        var validPaths: [String] = []
        for raw in rawPaths {
            guard raw.count <= maxPathLength else { return nil }
            guard !containsControlCharacters(raw) else { return nil }
            guard !containsParentTraversal(raw) else { return nil }
            if raw.hasPrefix("/") {
                validPaths.append(raw)
            }
        }

        func value(_ name: String) -> String? {
            guard let v = items.first(where: { $0.name.lowercased() == name })?.value,
                  v.count <= 64,
                  !containsControlCharacters(v) else { return nil }
            return v
        }

        switch (url.host ?? "").lowercased() {
        case "toggle-hidden":
            return .toggleHiddenFiles
        case "hide-item":
            return validPaths.isEmpty ? .open : .setHidden(true, paths: validPaths)
        case "unhide-item":
            return validPaths.isEmpty ? .open : .setHidden(false, paths: validPaths)
        case "absolute-delete":
            return .queueForDeletion(paths: validPaths)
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

    private static func containsControlCharacters(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
    }

    private static func containsParentTraversal(_ path: String) -> Bool {
        path.split(separator: "/").contains("..")
    }

    private static func flag(_ text: String) -> Bool? {
        switch text.lowercased() {
        case "1", "true", "yes", "on": return true
        case "0", "false", "no", "off": return false
        default: return nil
        }
    }
}
