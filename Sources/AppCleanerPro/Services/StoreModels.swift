import Foundation
import SharedCore

public enum SidebarDestination: Hashable, Identifiable {
    case dashboard
    case apps
    case hiddenAndSteam
    case diskExplorer
    case devStorage
    case freeSpace
    case memory
    case absoluteDeleter
    case category(SafetyCategory)
    case deepFiles(ClutterSection)
    case startupAudit
    case battery
    case settings

    public var id: String {
        switch self {
        case .dashboard: return "dashboard"
        case .apps: return "apps"
        case .hiddenAndSteam: return "hiddenAndSteam"
        case .diskExplorer: return "diskExplorer"
        case .devStorage: return "devStorage"
        case .freeSpace: return "freeSpace"
        case .memory: return "memory"
        case .absoluteDeleter: return "absoluteDeleter"
        case .category(let c): return "cat:\(c.rawValue)"
        case .deepFiles(let s): return "sec:\(s.rawValue)"
        case .startupAudit: return "startupAudit"
        case .battery: return "battery"
        case .settings: return "settings"
        }
    }
}

public struct AbsoluteTargetItem: Identifiable, Hashable, Sendable {
    public var id: String { url.standardizedFileURL.path }
    public let url: URL
    public let title: String
    public let kindLabel: String
    public let sizeBytes: Int64

    public init(url: URL, title: String? = nil, kindLabel: String = "Объект", sizeBytes: Int64) {
        self.url = url
        self.title = title ?? url.lastPathComponent
        self.kindLabel = kindLabel
        self.sizeBytes = sizeBytes
    }
}

/// Stop signal shared between the UI and a background job.
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }
}

/// Weak reference that can be handed to background closures.
final class WeakRef<Value: AnyObject & Sendable>: @unchecked Sendable {
    private(set) weak var value: Value?
    init(_ value: Value) { self.value = value }
}

/// Lets through at most ten updates per second, so a fast scan does not flood the main thread.
final class ProgressThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private var last = 0.0

    func shouldPass() -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        defer { lock.unlock() }
        guard now - last >= 0.1 else { return false }
        last = now
        return true
    }
}

/// Finds the bundled `macguard-smc`. One place for all services that need administrator commands.
enum HelperLocator {
    static func path() -> String? {
        let candidates = [
            Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/macguard-smc").path,
            AppPaths.daemonBinaryPath,
            URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("macguard-smc").path
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Runs the helper behind the system password prompt. Blocks, so call it off the main thread.
    static func runAsAdministrator(_ helper: String, _ arguments: [String]) -> ProcessRunner.Result {
        let command = ([helper] + arguments).map(ProcessRunner.shellQuote).joined(separator: " ")
        // The prompt waits for a person, hence the long limit.
        return ProcessRunner.run(
            "/usr/bin/osascript", ["-e", ProcessRunner.administratorScript(for: command)],
            timeout: 600, captureOutput: true
        )
    }
}
