import Foundation
import Darwin
import AppKit

public struct MemorySnapshot: Codable, Equatable, Sendable {
    public let totalBytes: UInt64
    public let activeBytes: UInt64
    public let wiredBytes: UInt64
    public let compressedBytes: UInt64
    public let inactiveCacheBytes: UInt64
    public let freeBytes: UInt64
    public let usedBytes: UInt64
    public let usedPercent: Int
    public let swapTotalBytes: UInt64
    public let swapUsedBytes: UInt64
    public let pressureLevel: String
    public let timestamp: Date

    public init(
        totalBytes: UInt64,
        activeBytes: UInt64,
        wiredBytes: UInt64,
        compressedBytes: UInt64,
        inactiveCacheBytes: UInt64,
        freeBytes: UInt64,
        usedBytes: UInt64,
        usedPercent: Int,
        swapTotalBytes: UInt64,
        swapUsedBytes: UInt64,
        pressureLevel: String,
        timestamp: Date = Date()
    ) {
        self.totalBytes = totalBytes
        self.activeBytes = activeBytes
        self.wiredBytes = wiredBytes
        self.compressedBytes = compressedBytes
        self.inactiveCacheBytes = inactiveCacheBytes
        self.freeBytes = freeBytes
        self.usedBytes = usedBytes
        self.usedPercent = usedPercent
        self.swapTotalBytes = swapTotalBytes
        self.swapUsedBytes = swapUsedBytes
        self.pressureLevel = pressureLevel
        self.timestamp = timestamp
    }
}

public struct ProcessMemoryItem: Identifiable, Sendable {
    public var id: Int32 { pid }
    public let pid: Int32
    public let name: String
    public let bundlePath: String?
    public let rssBytes: UInt64
    public let cpuPercent: Double
    public let isCurrentApp: Bool

    public init(pid: Int32, name: String, bundlePath: String?, rssBytes: UInt64, cpuPercent: Double, isCurrentApp: Bool) {
        self.pid = pid
        self.name = name
        self.bundlePath = bundlePath
        self.rssBytes = rssBytes
        self.cpuPercent = cpuPercent
        self.isCurrentApp = isCurrentApp
    }
}

public enum MemoryMonitor {
    public static func readSnapshot() -> MemorySnapshot {
        var totalMem: UInt64 = 0
        var size = MemoryLayout<UInt64>.size
        sysctlbyname("hw.memsize", &totalMem, &size, nil, 0)
        if totalMem == 0 {
            totalMem = ProcessInfo.processInfo.physicalMemory
        }

        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)
        let ps = UInt64(max(4096, pageSize))

        var vmStats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let kerr = withUnsafeMutablePointer(to: &vmStats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, intPtr, &count)
            }
        }

        var active: UInt64 = 0
        var wired: UInt64 = 0
        var compressed: UInt64 = 0
        var inactive: UInt64 = 0
        var free: UInt64 = 0

        if kerr == KERN_SUCCESS {
            active = UInt64(vmStats.active_count) * ps
            wired = UInt64(vmStats.wire_count) * ps
            compressed = UInt64(vmStats.compressor_page_count) * ps
            inactive = UInt64(vmStats.inactive_count) * ps
            free = UInt64(vmStats.free_count) * ps
        }

        let used = active + wired + compressed
        let usedPct = totalMem > 0 ? min(100, Int(round(Double(used) / Double(totalMem) * 100.0))) : 0

        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        var swapTotal: UInt64 = 0
        var swapUsed: UInt64 = 0
        if sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0 {
            swapTotal = swap.xsu_total
            swapUsed = swap.xsu_used
        }

        let pressure: String
        if usedPct >= 85 || swapUsed > 8 * 1_073_741_824 {
            pressure = "Высокая"
        } else if usedPct >= 65 || swapUsed > 3 * 1_073_741_824 {
            pressure = "Повышенная"
        } else {
            pressure = "Нормальная"
        }

        return MemorySnapshot(
            totalBytes: totalMem,
            activeBytes: active,
            wiredBytes: wired,
            compressedBytes: compressed,
            inactiveCacheBytes: inactive,
            freeBytes: free,
            usedBytes: used,
            usedPercent: usedPct,
            swapTotalBytes: swapTotal,
            swapUsedBytes: swapUsed,
            pressureLevel: pressure
        )
    }

    public static func readTopProcesses(limit: Int = 15) -> [ProcessMemoryItem] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-axo", "pid=,rss=,%cpu=,comm="]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = Pipe()
        guard (try? p.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()

        let text = String(data: data, encoding: .utf8) ?? ""
        let myPID = getpid()

        var runningByPID: [Int32: NSRunningApplication] = [:]
        for app in NSWorkspace.shared.runningApplications {
            runningByPID[app.processIdentifier] = app
        }

        var items: [ProcessMemoryItem] = []
        for line in text.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let parts = trimmed.split(maxSplits: 3, omittingEmptySubsequences: true, whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count >= 4,
                  let pid = Int32(parts[0]),
                  let rssKB = UInt64(parts[1]) else { continue }
            let cpu = Double(parts[2].replacingOccurrences(of: ",", with: ".")) ?? 0.0
            let comm = String(parts[3])
            let app = runningByPID[pid]
            let displayName = app?.localizedName ?? URL(fileURLWithPath: comm).lastPathComponent
            items.append(ProcessMemoryItem(
                pid: pid,
                name: displayName,
                bundlePath: app?.bundleURL?.path,
                rssBytes: rssKB * 1024,
                cpuPercent: cpu,
                isCurrentApp: pid == myPID
            ))
        }

        return Array(items.sorted { $0.rssBytes > $1.rssBytes }.prefix(limit))
    }

    /// Returns ONLY user Time Machine local snapshots (never system com.apple.os.update-* snapshots!).
    public static func listTimeMachineSnapshots() -> [String] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tmutil")
        p.arguments = ["listlocalsnapshots", "/"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = Pipe()
        guard (try? p.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()

        let text = String(data: data, encoding: .utf8) ?? ""
        return text
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.hasPrefix("com.apple.TimeMachine.") }
    }
}
