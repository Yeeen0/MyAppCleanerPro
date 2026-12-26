import Foundation

public struct SemanticVersion: Comparable, Equatable, Sendable {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init?(_ raw: String) {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("v") || cleaned.hasPrefix("V") {
            cleaned.removeFirst()
        }
        // Strip prerelease/build suffixes (-beta, +123) for base version compare
        if let dash = cleaned.firstIndex(where: { $0 == "-" || $0 == "+" }) {
            cleaned = String(cleaned[..<dash])
        }
        let parts = cleaned.split(separator: ".").compactMap { Int($0) }
        guard !parts.isEmpty, parts.count <= 3 else { return nil }
        self.major = parts[0]
        self.minor = parts.count > 1 ? parts[1] : 0
        self.patch = parts.count > 2 ? parts[2] : 0
    }

    public var string: String { "\(major).\(minor).\(patch)" }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }
}

public struct AppReleaseInfo: Equatable, Sendable {
    public let tagName: String
    public let version: SemanticVersion
    public let htmlURL: URL
    public let publishedAt: Date?
    public let notesPreview: String

    public init(tagName: String, version: SemanticVersion, htmlURL: URL, publishedAt: Date? = nil, notesPreview: String = "") {
        self.tagName = tagName
        self.version = version
        self.htmlURL = htmlURL
        self.publishedAt = publishedAt
        self.notesPreview = notesPreview
    }
}

public enum SelfUpdateCheckResult: Equatable, Sendable {
    case upToDate(current: String)
    case updateAvailable(AppReleaseInfo)
    case failed(String)
}

/// Voluntary, opt-in GitHub Release check for AppCleaner Pro itself.
/// Never downloads, unpacks, or executes binaries automatically — only checks version and returns the HTTPS GitHub Releases link.
public enum SelfUpdateChecker {
    public static let latestReleaseEndpoint = URL(string: "https://api.github.com/repos/Yeeen0/MyAppCleanerPro/releases/latest")!
    public static let allowedReleaseHost = "github.com"
    public static let allowedReleasePathPrefix = "/Yeeen0/MyAppCleanerPro/releases"

    private struct GitHubReleasePayload: Decodable {
        let tag_name: String
        let html_url: String
        let published_at: String?
        let body: String?
    }

    /// Pure parser tested independently of network access.
    public static func parseGitHubRelease(
        data: Data,
        currentVersion: String = AppVersion.current
    ) -> SelfUpdateCheckResult {
        guard let current = SemanticVersion(currentVersion) else {
            return .failed("Некорректная текущая версия приложения")
        }
        let payload: GitHubReleasePayload
        do {
            payload = try JSONDecoder().decode(GitHubReleasePayload.self, from: data)
        } catch {
            return .failed("Не удалось разобрать ответ GitHub Releases")
        }
        guard let remote = SemanticVersion(payload.tag_name) else {
            return .failed("Неожиданный формат тега релиза: \(payload.tag_name)")
        }
        guard let url = URL(string: payload.html_url),
              url.scheme?.lowercased() == "https",
              url.host?.lowercased() == allowedReleaseHost,
              url.path.hasPrefix(allowedReleasePathPrefix) else {
            return .failed("Ссылка релиза не принадлежит официальному репозиторию GitHub")
        }
        let published = payload.published_at.flatMap { ISO8601DateFormatter().date(from: $0) }
        let preview = (payload.body ?? "")
            .split(whereSeparator: \.isNewline)
            .prefix(4)
            .joined(separator: "\n")

        if remote > current {
            return .updateAvailable(AppReleaseInfo(
                tagName: payload.tag_name,
                version: remote,
                htmlURL: url,
                publishedAt: published,
                notesPreview: preview
            ))
        }
        return .upToDate(current: current.string)
    }

    /// Performs a single read-only HTTPS GET to GitHub Releases API (only when explicitly triggered or opted in).
    public static func checkLatest(currentVersion: String = AppVersion.current) async -> SelfUpdateCheckResult {
        var req = URLRequest(url: latestReleaseEndpoint)
        req.timeoutInterval = 10
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("AppCleanerPro/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return .failed("GitHub API вернул статус HTTP \(http.statusCode)")
            }
            return parseGitHubRelease(data: data, currentVersion: currentVersion)
        } catch {
            return .failed("Не удалось связаться с GitHub: \(error.localizedDescription)")
        }
    }
}
