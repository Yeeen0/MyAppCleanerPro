import Foundation

/// Ranking for the ⌘K palette: every typed word must be found, and matches at the start of a word win.
public enum FuzzyMatcher {
    /// Returns nil when `text` does not match. Higher is better.
    public static func score(query: String, in text: String) -> Int? {
        let words = normalize(query).split(separator: " ")
        guard !words.isEmpty else { return 0 }
        let target = normalize(text)
        var total = 0
        for word in words {
            guard let best = score(word: String(word), in: target) else { return nil }
            total += best
        }
        // Prefer the shorter of two equally good matches.
        return total * 100 - min(99, target.count)
    }

    private static func score(word: String, in target: String) -> Int? {
        if target == word { return 100 }
        if target.hasPrefix(word) { return 80 }
        if target.contains(" " + word) { return 60 }
        if target.contains(word) { return 40 }
        guard word.count >= 3 else { return nil }
        // Letters in order, for example "фкп" → "финал кат про".
        var rest = Substring(word)
        for char in target where char == rest.first {
            rest = rest.dropFirst()
            if rest.isEmpty { return 10 }
        }
        return nil
    }

    static func normalize(_ text: String) -> String {
        text.lowercased()
            .replacingOccurrences(of: "ё", with: "е")
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .joined(separator: " ")
    }
}
