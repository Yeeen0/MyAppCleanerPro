import Foundation

public struct SemanticVersion: Comparable, Equatable, Sendable {
    public let major: Int
    public let minor: Int
    public let patch: Int

    /// Strictly parses `v?MAJOR.MINOR(.PATCH)?(-prerelease|+build)?` rejecting malformed segments like `v5.bad.1` (`#33`).
    public init?(_ raw: String) {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned.count <= 64 else { return nil }
        if cleaned.hasPrefix("v") || cleaned.hasPrefix("V") {
            cleaned.removeFirst()
        }
        // Optional prerelease/build suffix allowed ONLY after valid dot-separated digits.
        if let suffixIdx = cleaned.firstIndex(where: { $0 == "-" || $0 == "+" }) {
            let suffix = String(cleaned[cleaned.index(after: suffixIdx)...])
            guard !suffix.isEmpty,
                  suffix.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }) else {
                return nil
            }
            cleaned = String(cleaned[..<suffixIdx])
        }
        let rawSegments = cleaned.split(separator: ".", omittingEmptySubsequences: false)
        guard rawSegments.count == 2 || rawSegments.count == 3 else { return nil }
        var nums: [Int] = []
        for seg in rawSegments {
            guard !seg.isEmpty, seg.count <= 6, seg.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let val = Int(seg), val >= 0 else {
                return nil
            }
            nums.append(val)
        }
        self.major = nums[0]
        self.minor = nums[1]
        self.patch = nums.count == 3 ? nums[2] : 0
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

/// Rejects redirects off `https://api.github.com` / `https://github.com` during manual update checks (`#33`).
private final class StrictGitHubRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let url = request.url,
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              (host == "api.github.com" || host == "github.com") else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

/// Voluntary, manual-only GitHub Release check for AppCleaner Pro itself (`#33`).
/// Zero automatic network requests on launch or in background; never downloads, unpacks, or executes binaries.
public enum SelfUpdateChecker {
    public static let latestReleaseEndpoint = URL(string: "https://api.github.com/repos/Yeeen0/MyAppCleanerPro/releases/latest")!
    public static let allowedReleaseHost = "github.com"
    public static let canonicalTagBaseURLString = "https://github.com/Yeeen0/MyAppCleanerPro/releases/tag/"

    private struct GitHubReleasePayload: Decodable {
        let tag_name: String
        let html_url: String
        let published_at: String?
        let body: String?
    }

    /// Strict whole-tag check preventing path traversal, query smuggling, or non-release paths (`#33`).
    public static func isValidReleaseTag(_ raw: String) -> Bool {
        guard !raw.isEmpty, raw.count <= 40 else { return false }
        guard raw.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }) else { return false }
        return SemanticVersion(raw) != nil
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
        let tag = payload.tag_name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidReleaseTag(tag), let remote = SemanticVersion(tag) else {
            return .failed("Неожиданный формат тега релиза: \(payload.tag_name)")
        }
        // Build canonical expected URL from fixed base + validated tag and require exact match (`#33`).
        let expectedURLString = canonicalTagBaseURLString + tag
        guard let canonicalURL = URL(string: expectedURLString),
              let reportedURL = URL(string: payload.html_url),
              reportedURL.scheme?.lowercased() == "https",
              reportedURL.host?.lowercased() == allowedReleaseHost,
              reportedURL.query == nil,
              reportedURL.fragment == nil,
              reportedURL.absoluteString == expectedURLString else {
            return .failed("Ссылка релиза не соответствует официальному тегу GitHub Releases")
        }
        let published = payload.published_at.flatMap { ISO8601DateFormatter().date(from: $0) }
        let preview = (payload.body ?? "")
            .split(whereSeparator: \.isNewline)
            .prefix(4)
            .joined(separator: "\n")

        if remote > current {
            return .updateAvailable(AppReleaseInfo(
                tagName: tag,
                version: remote,
                htmlURL: canonicalURL,
                publishedAt: published,
                notesPreview: preview
            ))
        }
        return .upToDate(current: current.string)
    }

    /// Performs a single read-only ephemeral HTTPS GET to GitHub Releases API when explicitly requested by user.
    public static func checkLatest(currentVersion: String = AppVersion.current) async -> SelfUpdateCheckResult {
        var req = URLRequest(url: latestReleaseEndpoint)
        req.timeoutInterval = 10
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("AppCleanerPro/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        let delegate = StrictGitHubRedirectDelegate()
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        do {
            let (data, response) = try await session.data(for: req)
            if let http = response as? HTTPURLResponse {
                guard (200...299).contains(http.statusCode) else {
                    return .failed("GitHub API вернул статус HTTP \(http.statusCode)")
                }
                if let finalHost = http.url?.host?.lowercased(), finalHost != "api.github.com" {
                    return .failed("Неожиданный редирект при проверке обновлений")
                }
            }
            return parseGitHubRelease(data: data, currentVersion: currentVersion)
        } catch {
            return .failed("Не удалось связаться с GitHub: \(error.localizedDescription)")
        }
    }
}
