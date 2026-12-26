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

/// Finds `macguard-smc` and builds safe administrator invocations (`B2`, `#01`).
/// Security invariant: NEVER executes a user-writable bundle or sibling copy directly as root.
/// Either uses a verified root-owned installed copy whose SHA-256 matches the current bundled binary,
/// OR stages a SHA-256-verified one-shot root copy under `/Library/Application Support/AppCleanerPro/`
/// and cleans it up immediately after execution (no LaunchDaemon required for one-off operations).
enum HelperLocator {
    /// Verified root-owned helper (`uid == 0`, entire ancestor chain root-owned & non-writable,
    /// AND SHA-256 matching the current bundled helper so stale v3.1.2/v2 copies are never invoked directly).
    static func installedRootHelperPath() -> String? {
        let path = AppPaths.daemonBinaryPath
        let bundled = bundledHelperPath()
        return AdminCommandPolicy.verifyRootOwnedExecutableMatching(installedPath: path, bundledSourcePath: bundled) ? path : nil
    }

    /// Bundled helper inside `AppCleaner Pro.app` (used for read-only `status` and as SHA-256-verified source during staging/install).
    static func bundledHelperPath() -> String? {
        let candidates = [
            Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/macguard-smc").path,
            URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("macguard-smc").path
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Returns the preferred helper path: matching verified root copy first, otherwise bundled source
    /// (which `runAsAdministrator` and `CleanupService.runPrivilegedOperation` ALWAYS stage via SHA-256 root copy before executing).
    static func path() -> String? {
        if let rootCopy = installedRootHelperPath() {
            return rootCopy
        }
        return bundledHelperPath()
    }

    /// Runs a pre-validated shell command behind the system password prompt. Blocks, so call it off the main thread.
    static func runShellAsAdministrator(_ shellCommand: String) -> ProcessRunner.Result {
        ProcessRunner.run(
            "/usr/bin/osascript", ["-e", ProcessRunner.administratorScript(for: shellCommand)],
            timeout: 600, captureOutput: true
        )
    }

    /// Runs a helper command behind the system password prompt (`#01`).
    /// Never executes a user-writable path directly as root: if `helper` is not a verified matching root-owned copy,
    /// stages a SHA-256-verified one-shot copy into root-owned storage, executes it, and removes the temp copy.
    static func runAsAdministrator(_ helper: String, _ arguments: [String]) -> ProcessRunner.Result {
        let bundled = bundledHelperPath()
        if AdminCommandPolicy.verifyRootOwnedExecutableMatching(installedPath: helper, bundledSourcePath: bundled) {
            let command = ([helper] + arguments).map(ProcessRunner.shellQuote).joined(separator: " ")
            return runShellAsAdministrator(command)
        }
        guard let sha256 = try? AdminCommandPolicy.sha256Hex(ofFileAtPath: helper),
              let stagedScript = AdminCommandPolicy.stagedOneShotShellScript(
                  sourcePath: helper,
                  expectedSHA256: sha256,
                  arguments: arguments
              ) else {
            return ProcessRunner.Result(
                launched: false, timedOut: false, exitCode: -1,
                stdout: "", stderr: "Не удалось проверить контрольную сумму SHA-256 helper-модуля macguard-smc."
            )
        }
        return runShellAsAdministrator(stagedScript)
    }

    /// Atomically stages the bundled `macguard-smc` into root-owned `/Library/Application Support/AppCleanerPro/`,
    /// verifies its SHA-256 via `/usr/bin/shasum` against a digest computed before the password prompt,
    /// and executes `install-daemon` strictly from the verified root-owned binary (`B2`).
    static func installDaemonAsAdministrator() -> ProcessRunner.Result {
        guard let source = bundledHelperPath() else {
            return ProcessRunner.Result(launched: false, timedOut: false, exitCode: -1, stdout: "", stderr: "Не найден helper macguard-smc в бандле приложения.")
        }
        guard let sha256 = try? AdminCommandPolicy.sha256Hex(ofFileAtPath: source),
              let script = AdminCommandPolicy.daemonInstallShellScript(sourcePath: source, expectedSHA256: sha256) else {
            return ProcessRunner.Result(launched: false, timedOut: false, exitCode: -1, stdout: "", stderr: "Не удалось вычислить контрольную сумму SHA-256 для macguard-smc.")
        }
        return runShellAsAdministrator(script)
    }
}
