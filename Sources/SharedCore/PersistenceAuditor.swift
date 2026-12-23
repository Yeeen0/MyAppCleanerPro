import Foundation

public struct PersistenceItem: Identifiable, Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case userAgent
        case globalAgent
        case daemon
        case helper
        case cron

        public var title: String {
            switch self {
            case .userAgent: return "Агент пользователя"
            case .globalAgent: return "Агент для всех пользователей"
            case .daemon: return "Системный демон (root)"
            case .helper: return "Привилегированный помощник (root)"
            case .cron: return "Задание cron"
            }
        }
    }

    public var id: String { kind.rawValue + ":" + (fileURL?.path ?? label) }
    public let kind: Kind
    public let label: String
    public let fileURL: URL?
    public let executable: String?
    public let trust: SigningTrust
    public let runsAtLoad: Bool
    public let isDisabled: Bool
    public let imitatesApple: Bool

    /// Agents can be switched in the user's own launchd domain. Daemons need root and are only shown.
    public var canToggle: Bool {
        (kind == .userAgent || kind == .globalAgent) && trust != .apple
            && !label.lowercased().hasPrefix("com.appcleanerpro.")
    }

    public init(
        kind: Kind, label: String, fileURL: URL?, executable: String?, trust: SigningTrust,
        runsAtLoad: Bool, isDisabled: Bool, imitatesApple: Bool
    ) {
        self.kind = kind
        self.label = label
        self.fileURL = fileURL
        self.executable = executable
        self.trust = trust
        self.runsAtLoad = runsAtLoad
        self.isDisabled = isDisabled
        self.imitatesApple = imitatesApple
    }
}

/// Lists everything that starts by itself, together with who signed it. Runs only on demand.
public enum PersistenceAuditor {
    public static func scan(isCancelled: (() -> Bool)? = nil) -> [PersistenceItem] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let disabled = disabledLabels()
        var items: [PersistenceItem] = []

        let folders: [(String, PersistenceItem.Kind)] = [
            ("\(home)/Library/LaunchAgents", .userAgent),
            ("/Library/LaunchAgents", .globalAgent),
            ("/Library/LaunchDaemons", .daemon)
        ]
        for (folder, kind) in folders {
            for url in contents(of: folder) where url.pathExtension.lowercased() == "plist" {
                if isCancelled?() == true { return items }
                items.append(inspect(plist: url, kind: kind, disabled: disabled))
            }
        }
        for url in contents(of: "/Library/PrivilegedHelperTools") {
            if isCancelled?() == true { return items }
            items.append(PersistenceItem(
                kind: .helper, label: url.lastPathComponent, fileURL: url, executable: url.path,
                trust: CodeSignatureInspector.trust(ofFileAt: url.path),
                runsAtLoad: false, isDisabled: false, imitatesApple: false
            ))
        }
        let cron = ProcessRunner.run("/usr/bin/crontab", ["-l"], timeout: 5, captureOutput: true)
        if cron.succeeded {
            items.append(contentsOf: parseCrontab(cron.stdout).map {
                PersistenceItem(kind: .cron, label: $0, fileURL: nil, executable: nil, trust: .adHoc,
                                runsAtLoad: false, isDisabled: false, imitatesApple: false)
            })
        }
        return items.sorted {
            if $0.imitatesApple != $1.imitatesApple { return $0.imitatesApple }
            if $0.trust.sortRank != $1.trust.sortRank { return $0.trust.sortRank < $1.trust.sortRank }
            return $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending
        }
    }

    static func inspect(plist url: URL, kind: PersistenceItem.Kind, disabled: Set<String>) -> PersistenceItem {
        let plist = (try? Data(contentsOf: url))
            .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] } ?? [:]
        let label = (plist["Label"] as? String) ?? url.deletingPathExtension().lastPathComponent
        let executable = (plist["Program"] as? String) ?? (plist["ProgramArguments"] as? [String])?.first
        let trust: SigningTrust
        if let executable, executable.hasPrefix("/") {
            trust = CodeSignatureInspector.trust(ofFileAt: executable)
        } else {
            trust = .unsigned
        }
        return PersistenceItem(
            kind: kind, label: label, fileURL: url, executable: executable, trust: trust,
            runsAtLoad: (plist["RunAtLoad"] as? Bool) ?? false,
            isDisabled: disabled.contains(label) || (plist["Disabled"] as? Bool) == true,
            imitatesApple: LaunchItemPolicy.origin(label: label, executable: executable) == .imitatesApple
        )
    }

    /// Understands both the current `"label" => disabled` and the older `"label" => true`.
    public static func parseDisabled(_ output: String) -> Set<String> {
        var labels = Set<String>()
        for line in output.split(whereSeparator: \.isNewline) {
            let parts = line.components(separatedBy: "=>")
            guard parts.count == 2 else { continue }
            let state = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: " \t;,")).lowercased()
            guard state == "disabled" || state == "true" else { continue }
            labels.insert(parts[0].trimmingCharacters(in: CharacterSet(charactersIn: " \t\"")))
        }
        return labels
    }

    static func parseCrontab(_ output: String) -> [String] {
        output.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
            // Lines such as PATH=/usr/bin only set variables.
            .filter { $0.range(of: "^[A-Za-z_][A-Za-z0-9_]*\\s*=", options: .regularExpression) == nil }
    }

    private static func disabledLabels() -> Set<String> {
        let result = ProcessRunner.run("/bin/launchctl", ["print-disabled", "gui/\(getuid())"], timeout: 5, captureOutput: true)
        return result.succeeded ? parseDisabled(result.stdout) : []
    }

    /// Reversible: the plist stays in place and launchd simply stops or starts loading it.
    /// Returns an error message, or nil on success.
    public static func setEnabled(_ enabled: Bool, item: PersistenceItem) -> String? {
        guard item.canToggle, let file = item.fileURL else {
            return "Этот элемент нельзя переключить без прав администратора."
        }
        let domain = "gui/\(getuid())"
        let target = "\(domain)/\(item.label)"
        let change = ProcessRunner.run("/bin/launchctl", [enabled ? "enable" : "disable", target], timeout: 10, captureOutput: true)
        guard change.succeeded else {
            let detail = change.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return "launchctl не изменил «\(item.label)»" + (detail.isEmpty ? "." : ": \(detail)")
        }
        // Loading can fail when the item is already in the wanted state; the setting above is what persists.
        if enabled {
            ProcessRunner.run("/bin/launchctl", ["bootstrap", domain, file.path], timeout: 10)
        } else {
            ProcessRunner.run("/bin/launchctl", ["bootout", target], timeout: 10)
        }
        return nil
    }

    private static func contents(of folder: String) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: URL(fileURLWithPath: folder), includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        )) ?? []
    }
}
