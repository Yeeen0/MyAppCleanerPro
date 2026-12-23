import Foundation

/// Finds which applications were installed with `brew install --cask`, by reading the Caskroom directly.
public struct HomebrewCaskIndex: Sendable {
    private let tokensByAppName: [String: String]

    public init(caskrooms: [URL] = [
        URL(fileURLWithPath: "/opt/homebrew/Caskroom"),
        URL(fileURLWithPath: "/usr/local/Caskroom")
    ]) {
        var map: [String: String] = [:]
        let fm = FileManager.default
        for room in caskrooms {
            for token in (try? fm.contentsOfDirectory(atPath: room.path)) ?? [] where !token.hasPrefix(".") {
                let cask = room.appendingPathComponent(token)
                for version in (try? fm.contentsOfDirectory(atPath: cask.path)) ?? [] where !version.hasPrefix(".") {
                    // Homebrew leaves "<version>/Firefox.app" here as a link to /Applications.
                    for entry in (try? fm.contentsOfDirectory(atPath: cask.appendingPathComponent(version).path)) ?? [] {
                        if entry.lowercased().hasSuffix(".app") { map[entry.lowercased()] = token }
                    }
                }
            }
        }
        tokensByAppName = map
    }

    public var isEmpty: Bool { tokensByAppName.isEmpty }

    public func token(forApp url: URL) -> String? {
        tokensByAppName[url.lastPathComponent.lowercased()]
    }

    /// Shown for copying. The app does not run it: `--zap` deletes settings and cannot be undone.
    public static func uninstallCommand(token: String) -> String {
        "brew uninstall --cask --zap \(token)"
    }
}
