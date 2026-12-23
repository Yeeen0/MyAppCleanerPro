import Foundation

/// Reads Ollama's on-disk store: small JSON manifests that point to shared, content-addressed blobs.
public struct OllamaLibrary: Sendable {
    public struct Model: Equatable, Sendable {
        /// `llama3.2:latest`, or with a host for models outside the main library.
        public let displayName: String
        public let manifestURL: URL
        public let totalBytes: Int64
        /// What deleting this model alone would free: blobs that no other model uses.
        public let exclusiveBytes: Int64
        public let exclusiveBlobs: [URL]
    }

    private struct Manifest: Decodable {
        struct Layer: Decodable {
            let digest: String
        }
        let config: Layer?
        let layers: [Layer]?
    }

    private let root: URL

    public init(root: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ollama/models")) {
        self.root = root
    }

    public func models() -> [Model] {
        guard let manifests = readManifests() else { return [] }
        var users: [String: Int] = [:]
        for digests in manifests.values { for digest in digests { users[digest, default: 0] += 1 } }

        return manifests.map { url, digests in
            let blobs = digests.compactMap { digest in blobURL(digest).map { (digest, $0) } }
            func size(_ list: [(String, URL)]) -> Int64 {
                list.reduce(Int64(0)) { $0 + MetadataHelper.fastDirectorySizeIncludingHidden(at: $1.1) }
            }
            let own = blobs.filter { users[$0.0] == 1 }
            return Model(
                displayName: displayName(for: url),
                manifestURL: url,
                totalBytes: size(blobs),
                exclusiveBytes: size(own),
                exclusiveBlobs: own.map(\.1).sorted { $0.path < $1.path }
            )
        }
        .sorted { $0.exclusiveBytes != $1.exclusiveBytes ? $0.exclusiveBytes > $1.exclusiveBytes : $0.displayName < $1.displayName }
    }

    /// Everything to remove together with one model. Computed from the current state of the disk right before
    /// deletion, because a model pulled after the scan may have started to share a blob.
    /// Returns an empty list if any manifest is unreadable: then it is unknown which blobs are still in use.
    public func removalURLs(forManifest manifest: URL) -> [URL] {
        guard let model = models().first(where: { $0.manifestURL.path == manifest.path }) else { return [] }
        return [model.manifestURL] + model.exclusiveBlobs
    }

    /// Nil when at least one manifest cannot be parsed.
    private func readManifests() -> [URL: Set<String>]? {
        let folder = root.appendingPathComponent("manifests").standardizedFileURL
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { return [:] }
        var result: [URL: Set<String>] = [:]
        for case let url as URL in walker {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            guard let data = try? Data(contentsOf: url),
                  let manifest = try? JSONDecoder().decode(Manifest.self, from: data) else { return nil }
            result[url.standardizedFileURL] = Set((manifest.layers ?? []).map(\.digest) + [manifest.config?.digest].compactMap { $0 })
        }
        return result
    }

    private func blobURL(_ digest: String) -> URL? {
        let hex = digest.hasPrefix("sha256:") ? String(digest.dropFirst(7)) : ""
        // The digest becomes a file name, so only a real hash is accepted.
        guard hex.count == 64, hex.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        let url = root.appendingPathComponent("blobs/sha256-\(hex)")
        return MetadataHelper.entryExists(atPath: url.path) ? url : nil
    }

    private func displayName(for manifest: URL) -> String {
        // manifests/<host>/<namespace>/<model>/<tag>
        let base = root.appendingPathComponent("manifests").standardizedFileURL.path + "/"
        var parts = String(manifest.path.dropFirst(base.count)).split(separator: "/").map(String.init)
        guard parts.count >= 2, let tag = parts.popLast() else { return manifest.lastPathComponent }
        if parts.first == "registry.ollama.ai" { parts.removeFirst() }
        if parts.first == "library" { parts.removeFirst() }
        return parts.joined(separator: "/") + ":" + tag
    }
}
