import Foundation
import Darwin
import Observation
import AppKit
import SharedCore

@MainActor
@Observable
public final class MemoryService {
    public private(set) var snapshot: MemorySnapshot = MemoryMonitor.readSnapshot()
    public private(set) var topProcesses: [ProcessMemoryItem] = []
    public private(set) var isWorking: Bool = false
    public var lastMessage: String?

    @ObservationIgnored private var poller: AdaptivePoller?
    @ObservationIgnored private var pollingPolicy = MemoryPollingPolicy()

    public init() {
        let poller = AdaptivePoller(live: 3, idle: 30) { [weak self] in self?.refreshSnapshot() }
        poller.start()
        self.poller = poller
    }

    /// Lightweight RAM stats polling (`host_statistics64` only) for Dashboard and Menu Bar.
    public func beginLiveStats() {
        pollingPolicy.beginLiveStats()
        poller?.addViewer()
    }

    public func endLiveStats() {
        pollingPolicy.endLiveStats()
        poller?.removeViewer()
    }

    /// Live stats + top-process list polling — use ONLY while `MemoryView` is visible.
    public func beginLiveProcesses() {
        pollingPolicy.beginLiveProcesses()
        poller?.addViewer()
    }

    public func endLiveProcesses() {
        pollingPolicy.endLiveProcesses()
        poller?.removeViewer()
    }

    /// Legacy alias forwarding to lightweight stats only (never polls top processes).
    public func beginLiveUpdates() { beginLiveStats() }
    public func endLiveUpdates() { endLiveStats() }

    private func refreshSnapshot() {
        let next = MemoryMonitor.readSnapshot()
        let changed = next.usedPercent != snapshot.usedPercent
            || abs(Int64(next.swapUsedBytes) - Int64(snapshot.swapUsedBytes)) >= 32_000_000
            || next.pressureLevel != snapshot.pressureLevel
        if changed { snapshot = next }

        if pollingPolicy.shouldPollProcessesOnTick() {
            Task.detached(priority: .utility) { [weak self] in
                let processes = MemoryMonitor.readTopProcesses(limit: 15)
                await self?.setProcesses(processes)
            }
        }
    }

    public func refreshAll() {
        snapshot = MemoryMonitor.readSnapshot()
        Task.detached(priority: .utility) { [weak self] in
            let processes = MemoryMonitor.readTopProcesses(limit: 15)
            await self?.setProcesses(processes)
        }
    }

    private func setProcesses(_ processes: [ProcessMemoryItem]) { topProcesses = processes }

    // MARK: - Maintenance

    public func purgeMemory() {
        let before = snapshot
        administrator(["purge-memory"], cancelled: "Очистка памяти отменена") {
            let after = MemoryMonitor.readSnapshot()
            let freed = Int64(before.usedBytes + before.inactiveCacheBytes) - Int64(after.usedBytes + after.inactiveCacheBytes)
            return freed > 0 ? "Освобождено \(RUFormat.bytes(freed)) памяти" : "Кэш неактивной памяти сброшен"
        }
    }

    public func flushDNS() {
        administrator(["flush-dns"], cancelled: "Сброс DNS отменён") { "DNS-кэш очищен" }
    }

    /// Removes records of deleted apps, which is what puts duplicates into the "Open With" menu.
    public func cleanLaunchServices() {
        let tool = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
        userTool(tool, ["-gc"], done: "База «Открыть с помощью» очищена от удалённых программ")
    }

    public func resetQuickLook() {
        userTool("/usr/bin/qlmanage", ["-r", "cache"], done: "Кэш быстрого просмотра сброшен")
    }

    private func userTool(_ tool: String, _ arguments: [String], done: String) {
        perform {
            let result = ProcessRunner.run(tool, arguments, timeout: 120)
            return result.succeeded ? done : "Команда не выполнена (код \(result.exitCode))"
        }
    }

    private func administrator(_ arguments: [String], cancelled: String, done: @escaping @Sendable () -> String) {
        guard let helper = HelperLocator.path() else {
            lastMessage = "Helper macguard-smc не найден."
            return
        }
        perform {
            let result = HelperLocator.runAsAdministrator(helper, arguments)
            if result.succeeded { return done() }
            return result.stderr.contains("-128") ? cancelled : "Команда не выполнена"
        }
    }

    private func perform(_ work: @escaping @Sendable () -> String) {
        guard !isWorking else { return }
        isWorking = true
        lastMessage = nil
        Task.detached(priority: .userInitiated) { [weak self] in
            let message = work()
            await self?.finish(message)
        }
    }

    private func finish(_ message: String) {
        isWorking = false
        lastMessage = message
        refreshAll()
    }

    public func terminateProcess(_ item: ProcessMemoryItem) {
        guard !item.isCurrentApp, item.pid > 1 else { return }
        let accepted: Bool
        if let app = NSRunningApplication(processIdentifier: item.pid) {
            accepted = app.terminate()
        } else {
            accepted = kill(item.pid, SIGTERM) == 0
        }
        lastMessage = accepted
            ? "Процессу «\(item.name)» отправлена просьба завершиться"
            : "Нет прав завершить «\(item.name)»"
        Task {
            try? await Task.sleep(nanoseconds: 800_000_000)
            refreshAll()
        }
    }
}
