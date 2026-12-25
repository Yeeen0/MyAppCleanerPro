import Foundation
import CoreServices
import SharedCore

/// Lightweight event-driven watcher (`FSEventStream`) for newly installed apps, games, and installers.
/// Filters out noisy internal `.app` writes, pauses in Low Power Mode, and throttles `~/Games` events.
public final class WorkspaceChangeWatcher: @unchecked Sendable {
    public typealias ChangeSet = WorkspaceChangeSet

    public var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stream != nil
    }

    private let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
    private let queue = DispatchQueue(label: "com.appcleanerpro.workspacewatch", qos: .utility)
    private let lock = NSLock()
    private var stream: FSEventStreamRef?
    private var filter: WorkspaceEventFilter
    private var pending = ChangeSet()
    private var debounceWork: DispatchWorkItem?
    private let onChanges: @Sendable (ChangeSet) -> Void

    public init(onChanges: @escaping @Sendable (ChangeSet) -> Void) {
        self.filter = WorkspaceEventFilter(
            homePath: FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path,
            gamesCooldownSeconds: 45
        )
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
        lock.lock()
        let batch = filter.process(
            paths: paths,
            now: Date(),
            isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled
        )
        guard !batch.isEmpty else {
            lock.unlock()
            return
        }
        pending.merge(batch)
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
        guard !toSend.isEmpty, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        onChanges(toSend)
    }
}
