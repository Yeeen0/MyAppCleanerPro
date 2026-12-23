import Foundation
import CoreServices

public final class SmartDeleteWatcher: @unchecked Sendable {
    public private(set) var isRunning: Bool = false

    private let trashURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
    private let queue = DispatchQueue(label: "com.appcleanerpro.smartdelete", qos: .utility)
    private let lock = NSLock()
    private var stream: FSEventStreamRef?
    private var suppressedNames: [String: Date] = [:]
    private var seenPaths: Set<String> = []
    private let onTrashedAppDetected: @Sendable (URL) -> Void

    public init(onTrashedAppDetected: @escaping @Sendable (URL) -> Void) {
        self.onTrashedAppDetected = onTrashedAppDetected
        // Pre-seed existing apps in Trash so launching doesn't spam popups for old items.
        seedExistingTrashApps()
    }

    deinit {
        stop()
    }

    public func suppress(filenames: [String], seconds: TimeInterval = 12) {
        let expiry = Date().addingTimeInterval(seconds)
        lock.lock()
        for name in filenames {
            suppressedNames[name.lowercased()] = expiry
        }
        lock.unlock()
    }

    public func start() {
        guard !isRunning else { return }
        let pathToWatch = trashURL.path as CFString
        let pathsToWatch = [pathToWatch] as CFArray

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )

        let callback: FSEventStreamCallback = { _, clientCallBackInfo, numEvents, eventPaths, _, _ in
            guard let info = clientCallBackInfo else { return }
            let watcher = Unmanaged<SmartDeleteWatcher>.fromOpaque(info).takeUnretainedValue()
            guard let paths = unsafeBitCast(eventPaths, to: NSArray.self) as? [String] else { return }
            watcher.handleEvents(Array(paths.prefix(numEvents)))
        }

        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes)
        guard let newStream = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            pathsToWatch,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.8,
            flags
        ) else {
            return
        }

        FSEventStreamSetDispatchQueue(newStream, queue)
        if FSEventStreamStart(newStream) {
            stream = newStream
            isRunning = true
        } else {
            FSEventStreamInvalidate(newStream)
            FSEventStreamRelease(newStream)
        }
    }

    public func stop() {
        guard let s = stream else {
            isRunning = false
            return
        }
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
        stream = nil
        isRunning = false
    }

    private func seedExistingTrashApps() {
        guard let children = try? FileManager.default.contentsOfDirectory(atPath: trashURL.path) else { return }
        lock.lock()
        for name in children where name.lowercased().hasSuffix(".app") {
            seenPaths.insert(trashURL.appendingPathComponent(name).standardizedFileURL.path)
        }
        lock.unlock()
    }

    private func handleEvents(_ paths: [String]) {
        let now = Date()
        let fm = FileManager.default
        let trashPrefix = trashURL.standardizedFileURL.path + "/"

        var candidates: [URL] = []
        lock.lock()
        suppressedNames = suppressedNames.filter { $0.value > now }
        for rawPath in paths {
            let std = URL(fileURLWithPath: rawPath).standardizedFileURL.path
            guard std.hasPrefix(trashPrefix) else { continue }
            let relative = String(std.dropFirst(trashPrefix.count))
            // Only care about top-level .app bundles dropped into ~/.Trash.
            guard !relative.contains("/"), relative.lowercased().hasSuffix(".app") else { continue }
            guard !seenPaths.contains(std) else { continue }
            if let exp = suppressedNames[relative.lowercased()], exp > now {
                seenPaths.insert(std)
                continue
            }
            if fm.fileExists(atPath: std) {
                seenPaths.insert(std)
                candidates.append(URL(fileURLWithPath: std))
            }
        }
        lock.unlock()

        for url in candidates {
            onTrashedAppDetected(url)
        }
    }
}
