import Foundation

/// Tells whether a folder or installer name belongs to one of the installed applications.
struct AppNameIndex {
    private let exactBundleIDs: Set<String>
    private let normalizedNames: [(normalized: String, displayName: String)]
    private let tokens: Set<String>

    init(apps: [InstalledAppItem]) {
        var bundles = Set<String>()
        var names: [(String, String)] = []
        var tok = Set<String>()

        for app in apps {
            let b = app.bundleID.lowercased()
            if !b.isEmpty {
                bundles.insert(b)
                let parts = b.split(separator: ".").map(String.init)
                if let last = parts.last, last.count >= 4 {
                    tok.insert(last)
                }
                if parts.count >= 2 && parts[1].count >= 4 {
                    tok.insert(parts[1])
                }
            }
            let low = app.name.lowercased()
            let norm = Self.normalize(low)
            if norm.count >= 4 {
                names.append((norm, app.name))
                tok.insert(norm)
            }
            let folderNorm = Self.normalize(app.url.deletingPathExtension().lastPathComponent.lowercased())
            if folderNorm.count >= 4 {
                names.append((folderNorm, app.name))
                tok.insert(folderNorm)
            }
            for word in low.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
                let w = String(word)
                if w.count >= 5 { tok.insert(w) }
            }
        }

        self.exactBundleIDs = bundles
        self.normalizedNames = names
        self.tokens = tok
    }

    func matchesAnyInstalledApp(entryName: String) -> Bool {
        let low = entryName.lowercased()
        if exactBundleIDs.contains(low) { return true }
        for b in exactBundleIDs where b.count >= 6 {
            if low.hasPrefix(b + ".") || low.hasPrefix(b + "-") || low.hasSuffix("." + b) {
                return true
            }
        }
        let norm = Self.normalize(low)
        for t in tokens where t.count >= 4 {
            if norm == t || norm.contains(t) {
                return true
            }
        }
        return false
    }

    func matchInstallerName(_ baseName: String) -> String? {
        let norm = Self.normalize(baseName.lowercased())
        for (appNorm, display) in normalizedNames where appNorm.count >= 4 {
            if norm.contains(appNorm) {
                return display
            }
        }
        return nil
    }

    private static func normalize(_ s: String) -> String {
        s.unicodeScalars
            .filter { CharacterSet.alphanumerics.contains($0) }
            .map(String.init)
            .joined()
    }
}
