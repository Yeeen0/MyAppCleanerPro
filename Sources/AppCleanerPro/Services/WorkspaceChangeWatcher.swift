import Foundation
import CoreServices

/// Lightweight event-driven watcher (`FSEventStream`) for newly installed apps, games, and installers.
/// Uses almost zero CPU/battery compared to continuous polling.
public final class WorkspaceChangeWatcher: @unchecked Sendable {
    public struct ChangeSet: Equatable, Sendable {
        public var appsChanged: Bool
        public var gamesChanged: Bool
        public var downloadsChanged: Bool

        public var isEmpty: Bool { !appsChanged && !gamesChanged && !downloadsChanged }

        public init(appsChanged: Bool = false, gamesChanged: Bool = false, downloadsChanged: Bool = false) {
            self.appsChanged = appsChanged
            self.gamesChanged = gamesChanged
            self.downloadsChanged = downloadsChanged
        }
    }

    public var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stream != nil
    }

    private let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
    private let installerExtensions: Set<String> = ["dmg", "pkg", "mpkg", "iso", "xip", "app"]
    private let queue = DispatchQueue(label: "com.appcleanerpro.workspacewatch", qos: .utility)
    private let lock = NSLock()
    private var stream: FSEventStreamRef?
    private var pending = ChangeSet()
    private var debounceWork: DispatchWorkItem?
    private let onChanges: @Sendable (ChangeSet) -> Void

    public init(onChanges: @escaping @Sendable (ChangeSet) -> Void) {
        self.onChanges = onChanges
    }

    deinit {
        stop()
    }

    public func start() {
        lock.lock()
        defer { lock.unlock() }
        guard stream == nil else { return }

        let fm = FileManager.default
        let candidates = [
            "/Applications",
            "\(home)/Applications",
            "\(home)/Games",
            "\(home)/Downloads"
        ]
        let existing = candidates.filter { fm.fileExists(atPath: $0) }
        guard !existing.isEmpty else { return }

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )

        let callback: FSEventStreamCallback = { _, clientCallBackInfo, numEvents, eventPaths, _, _ in
            guard let info = clientCallBackInfo else { return }
            let watcher = Unmanaged<WorkspaceChangeWatcher>.fromOpaque(info).takeUnretainedValue()
            guard let paths = unsafeBitCast(eventPaths, to: NSArray.self) as? [String] else { return }
            watcher.handleEvents(Array(paths.prefix(numEvents)))
        }

        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes)
        guard let newStream = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            existing as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            2.0,
            flags
        ) else {
            return
        }

        FSEventStreamSetDispatchQueue(newStream, queue)
        if FSEventStreamStart(newStream) {
            stream = newStream
        } else {
            FSEventStreamInvalidate(newStream)
            FSEventStreamRelease(newStream)
        }
    }

    public func stop() {
        lock.lock()
        let active = stream
        stream = nil
        debounceWork?.cancel()
        debounceWork = nil
        pending = ChangeSet()
        lock.unlock()
        guard let active else { return }
        FSEventStreamStop(active)
        FSEventStreamInvalidate(active)
        FSEventStreamRelease(active)
    }

    private func handleEvents(_ paths: [String]) {
        let userAppsPrefix = "\(home)/Applications"
        let gamesPrefix = "\(home)/Games"
        let downloadsPrefix = "\(home)/Downloads"
        var batch = ChangeSet()

        for raw in paths {
            let std = URL(fileURLWithPath: raw).standardizedFileURL.path
            if std == "/Applications" || std.hasPrefix("/Applications/")
                || std == userAppsPrefix || std.hasPrefix(userAppsPrefix + "/") {
                // Ignore edits to AppCleaner Pro itself.
                if std.contains("/AppCleaner Pro.app") { continue }
                batch.appsChanged = true
            } else if std == gamesPrefix || std.hasPrefix(gamesPrefix + "/") {
                batch.gamesChanged = true
            } else if std.hasPrefix(downloadsPrefix + "/") {
                let ext = URL(fileURLWithPath: std).pathExtension.lowercased()
                if installerExtensions.contains(ext) {
                    batch.downloadsChanged = true
                }
            }
        }

        guard !batch.isEmpty else { return }

        lock.lock()
        pending.appsChanged = pending.appsChanged || batch.appsChanged
        pending.gamesChanged = pending.gamesChanged || batch.gamesChanged
        pending.downloadsChanged = pending.downloadsChanged || batch.downloadsChanged
        debounceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.flush()
        }
        debounceWork = work
        lock.unlock()
        queue.asyncAfter(deadline: .now() + 2.5, execute: work)
    }

    private func flush() {
        lock.lock()
        let toSend = pending
        pending = ChangeSet()
        debounceWork = nil
        lock.unlock()
        guard !toSend.isEmpty else { return }
        onChanges(toSend)
    }
}
