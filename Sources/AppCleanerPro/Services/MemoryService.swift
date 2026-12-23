import Foundation
import Darwin
import Observation
import AppKit
import SharedCore

@MainActor
@Observable
public final class MemoryService {
    public var snapshot: MemorySnapshot = MemoryMonitor.readSnapshot()
    public var topProcesses: [ProcessMemoryItem] = []
    public var tmSnapshots: [String] = []
    public var isWorking: Bool = false
    public var lastMessage: String?

    private var timer: Timer?

    public init() {
        refreshAll()
        startPolling()
    }

    public func startPolling() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let next = MemoryMonitor.readSnapshot()
                let changed = next.usedPercent != self.snapshot.usedPercent
                    || abs(Int64(next.swapUsedBytes) - Int64(self.snapshot.swapUsedBytes)) >= 32_000_000
                    || next.pressureLevel != self.snapshot.pressureLevel
                if changed {
                    self.snapshot = next
                }
            }
        }
    }

    public func refreshAll() {
        snapshot = MemoryMonitor.readSnapshot()
        Task.detached(priority: .utility) { [weak self] in
            let procs = MemoryMonitor.readTopProcesses(limit: 15)
            let snaps = MemoryMonitor.listTimeMachineSnapshots()
            await MainActor.run { [weak self] in
                self?.topProcesses = procs
                self?.tmSnapshots = snaps
            }
        }
    }

    private func helperPath() -> String? {
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/macguard-smc").path
        if FileManager.default.isExecutableFile(atPath: bundled) { return bundled }
        if FileManager.default.isExecutableFile(atPath: AppPaths.daemonBinaryPath) { return AppPaths.daemonBinaryPath }
        return nil
    }

    public func purgeMemory() {
        guard let helper = helperPath() else {
            lastMessage = "Helper macguard-smc не найден."
            return
        }
        isWorking = true
        lastMessage = nil
        let before = snapshot
        let esc = "'" + helper.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let script = "do shell script \"\(esc) purge-memory\" with administrator privileges"

        Task.detached(priority: .userInitiated) { [weak self] in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            p.arguments = ["-e", script]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try? p.run()
            p.waitUntilExit()
            let after = MemoryMonitor.readSnapshot()
            let ok = (p.terminationStatus == 0)

            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isWorking = false
                self.snapshot = after
                self.refreshAll()
                if ok {
                    let delta = max(0, Int64(before.usedBytes + before.inactiveCacheBytes) - Int64(after.usedBytes + after.inactiveCacheBytes))
                    self.lastMessage = delta > 0
                        ? "Память оптимизирована — освобождено \(RUFormat.bytes(delta))"
                        : "Кэш неактивной памяти успешно сброшен"
                } else {
                    self.lastMessage = "Очистка памяти отменена"
                }
            }
        }
    }

    public func flushDNS() {
        guard let helper = helperPath() else { return }
        isWorking = true
        let esc = "'" + helper.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let script = "do shell script \"\(esc) flush-dns\" with administrator privileges"
        Task.detached(priority: .userInitiated) { [weak self] in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            p.arguments = ["-e", script]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try? p.run()
            p.waitUntilExit()
            let ok = (p.terminationStatus == 0)
            await MainActor.run { [weak self] in
                self?.isWorking = false
                self?.lastMessage = ok ? "DNS-кэш успешно очищен" : "Сброс DNS отменён"
            }
        }
    }

    public func terminateProcess(_ item: ProcessMemoryItem) {
        guard !item.isCurrentApp, item.pid > 1 else { return }
        if let app = NSRunningApplication(processIdentifier: item.pid) {
            app.terminate()
        } else {
            kill(item.pid, SIGTERM)
        }
        lastMessage = "Завершён процесс «\(item.name)» (PID \(item.pid))"
        Task {
            try? await Task.sleep(nanoseconds: 800_000_000)
            refreshAll()
        }
    }
}
