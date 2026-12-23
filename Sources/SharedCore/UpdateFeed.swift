import Foundation

public enum VersionComparator {
    /// Compares "1.10.2" with "1.9" by numbers. A pre-release suffix sorts before the release: 2.0b1 < 2.0.
    public static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let left = tokens(lhs)
        let right = tokens(rhs)
        for index in 0..<max(left.count, right.count) {
            let a = index < left.count ? left[index] : nil
            let b = index < right.count ? right[index] : nil
            switch (a, b) {
            case let (.number(x)?, .number(y)?):
                if x != y { return x < y ? .orderedAscending : .orderedDescending }
            case let (.text(x)?, .text(y)?):
                if x != y { return x < y ? .orderedAscending : .orderedDescending }
            case (.number?, .text?): return .orderedDescending
            case (.text?, .number?): return .orderedAscending
            case (nil, .number(let y)?): if y != 0 { return .orderedAscending }
            case (.number(let x)?, nil): if x != 0 { return .orderedDescending }
            case (nil, .text?): return .orderedDescending
            case (.text?, nil): return .orderedAscending
            case (nil, nil): break
            }
        }
        return .orderedSame
    }

    private enum Token {
        case number(UInt64)
        case text(String)
    }

    private static func tokens(_ version: String) -> [Token] {
        var result: [Token] = []
        var current = ""
        var isDigits = false
        func flush() {
            guard !current.isEmpty else { return }
            result.append(isDigits ? .number(UInt64(current) ?? .max) : .text(current))
            current = ""
        }
        for char in version.lowercased() {
            let digit = char.isASCII && char.isNumber
            guard digit || char.isLetter else {
                flush()
                continue
            }
            if digit != isDigits { flush() }
            isDigits = digit
            current.append(char)
        }
        flush()
        return result
    }
}

public struct AppcastItem: Equatable, Sendable {
    public var build: String?
    public var shortVersion: String?
    public var minimumSystemVersion: String?
    public var channel: String?

    public init(build: String? = nil, shortVersion: String? = nil, minimumSystemVersion: String? = nil, channel: String? = nil) {
        self.build = build
        self.shortVersion = shortVersion
        self.minimumSystemVersion = minimumSystemVersion
        self.channel = channel
    }

    public var displayVersion: String { shortVersion ?? build ?? "?" }
}

/// Parses a Sparkle appcast (RSS with `sparkle:` attributes and elements).
public final class AppcastParser: NSObject, XMLParserDelegate {
    private var items: [AppcastItem] = []
    private var current: AppcastItem?
    private var text = ""

    public static func parse(_ data: Data) -> [AppcastItem] {
        let delegate = AppcastParser()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        _ = parser.parse()
        return delegate.items
    }

    /// The newest release that fits this Mac. Beta channels are ignored.
    public static func latest(in items: [AppcastItem], systemVersion: String) -> AppcastItem? {
        items
            .filter { $0.channel == nil && ($0.build != nil || $0.shortVersion != nil) }
            .filter { item in
                item.minimumSystemVersion.map { VersionComparator.compare($0, systemVersion) != .orderedDescending } ?? true
            }
            .max { lhs, rhs in
                VersionComparator.compare(lhs.build ?? lhs.shortVersion ?? "", rhs.build ?? rhs.shortVersion ?? "") == .orderedAscending
            }
    }

    /// Sparkle compares build numbers; the short version is only for people.
    public static func isNewer(_ item: AppcastItem, thanBuild build: String?, shortVersion: String?) -> Bool {
        if let remote = item.build, let build, !build.isEmpty {
            return VersionComparator.compare(remote, build) == .orderedDescending
        }
        if let remote = item.shortVersion, let shortVersion, !shortVersion.isEmpty {
            return VersionComparator.compare(remote, shortVersion) == .orderedDescending
        }
        return false
    }

    public func parser(
        _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
        qualifiedName qName: String?, attributes: [String: String]
    ) {
        text = ""
        if elementName == "item" { current = AppcastItem() }
        if elementName == "enclosure" {
            if let build = attributes["sparkle:version"] { current?.build = build }
            if let short = attributes["sparkle:shortVersionString"] { current?.shortVersion = short }
        }
    }

    public func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    public func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch elementName {
        case "sparkle:version" where !value.isEmpty: current?.build = value
        case "sparkle:shortVersionString" where !value.isEmpty: current?.shortVersion = value
        case "sparkle:minimumSystemVersion" where !value.isEmpty: current?.minimumSystemVersion = value
        case "sparkle:channel" where !value.isEmpty: current?.channel = value
        case "item":
            if let current { items.append(current) }
            current = nil
        default: break
        }
        text = ""
    }
}

/// What the updater needs to know about an installed app.
public struct UpdateSource: Equatable, Sendable {
    public let appPath: String
    public let appName: String
    public let build: String?
    public let shortVersion: String?
    public let feedURL: URL

    /// Nil for apps without a Sparkle feed. Only HTTPS feeds are used.
    public init?(appURL: URL, name: String) {
        guard let data = try? Data(contentsOf: appURL.appendingPathComponent("Contents/Info.plist")),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let feed = (plist["SUFeedURL"] as? String).flatMap(URL.init(string:)),
              feed.scheme?.lowercased() == "https" else { return nil }
        appPath = appURL.path
        appName = name
        build = plist["CFBundleVersion"] as? String
        shortVersion = plist["CFBundleShortVersionString"] as? String
        feedURL = feed
    }
}
