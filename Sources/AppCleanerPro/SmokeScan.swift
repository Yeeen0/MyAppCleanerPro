import Foundation
import Darwin
import SharedCore

/// `--smoke-scan`: the full scan without a window. Strictly read-only.
/// `--smoke-scan --json` prints a machine-readable summary to stdout and anonymized stage progress to stderr (`#42`).
enum SmokeScan {
    struct Stage: Encodable {
        let name: String
        let seconds: Double
        let cacheEntries: Int
    }

    private struct Report: Encodable {
        struct Total: Encodable {
            let items: Int
            let bytes: Int64
        }

        let version: String
        let completedAllStages: Bool
        let cancelled: Bool
        let elapsedSeconds: Double
        let cacheEntries: Int
        let cacheHits: Int
        let peakMemoryBytes: Int64
        let stages: [Stage]
        let apps: Int
        let categories: [String: Total]
        let sections: [String: Total]
        let steamGames: Int
        let localGames: Int
        let hiddenHeavyItems: Int
        let internalAuditGroups: Int
        let unsafeSystemApps: [String]
    }

    private static func logStage(_ message: String) {
        let line = "[smoke] \(message)\n"
        line.withCString { ptr in
            _ = fputs(ptr, stderr)
            _ = fflush(stderr)
        }
    }

    static func run(json: Bool) -> Int32 {
        let started = Date()
        let cache = DirectorySizeCache.shared
        cache.beginSession()
        defer { cache.endSession() }

        var stages: [Stage] = []
        func measured<T>(_ name: String, _ work: () -> T) -> T {
            logStage("stage=\(name) status=start elapsed=\(String(format: "%.2f", Date().timeIntervalSince(started)))s")
            let begin = Date()
            let result = work()
            let dt = Date().timeIntervalSince(begin)
            stages.append(Stage(name: name, seconds: dt, cacheEntries: cache.count))
            logStage("stage=\(name) status=done seconds=\(String(format: "%.2f", dt)) cacheEntries=\(cache.count)")
            return result
        }

        final class ProgressLogGate: @unchecked Sendable {
            private let lock = NSLock()
            private var lastLoggedCount = 0
            func shouldLog(count: Int) -> Bool {
                lock.lock()
                defer { lock.unlock() }
                if count >= lastLoggedCount + 20 {
                    lastLoggedCount = count
                    return true
                }
                return false
            }
        }

        let appGate = ProgressLogGate()
        let apps = measured("AppScanner") {
            AppScanner().scanAllApps(onProgress: { p in
                if appGate.shouldLog(count: p.scannedCount) {
                    logStage("stage=AppScanner status=progress count=\(p.scannedCount) pct=\(Int((p.fraction * 100).rounded()))")
                }
            })
        }
        let clutterGate = ProgressLogGate()
        let clutter = measured("DeepDiskScanner") {
            DeepDiskScanner().scanAll(installedApps: apps, onProgress: { p in
                if clutterGate.shouldLog(count: p.scannedCount) {
                    logStage("stage=DeepDiskScanner status=progress count=\(p.scannedCount) pct=\(Int((p.fraction * 100).rounded()))")
                }
            })
        }
        let steam = measured("Steam") { HiddenDataScanner.scanSteam() }
        let localGames = measured("LocalGames") { HiddenDataScanner.scanLocalGames(installedApps: apps) }
        let audits = measured("AppInternalData") { HiddenDataScanner.scanAllAppsInternalData(installedApps: apps) }
        let heavy = measured("HiddenHeavyItems") { HiddenDataScanner.scanHiddenHeavyItems() }
        let elapsed = Date().timeIntervalSince(started)
        let completedAllStages = (stages.count == 6)
        logStage("completedAllStages=\(completedAllStages) cancelled=false totalSeconds=\(String(format: "%.2f", elapsed)) apps=\(apps.count)")
        let summary = ScanSummary(apps: apps, clutter: clutter, audits: audits, localGames: localGames)
        let unsafe = apps.filter {
            MetadataHelper.isSIPProtected(url: $0.url) && ($0.category == .mustDelete || $0.category == .recommended)
        }

        if json {
            printJSON(Report(
                version: AppVersion.current,
                completedAllStages: completedAllStages,
                cancelled: false,
                elapsedSeconds: elapsed,
                cacheEntries: cache.count,
                cacheHits: cache.hitCount,
                peakMemoryBytes: peakMemory(),
                stages: stages,
                apps: apps.count,
                categories: Dictionary(uniqueKeysWithValues: summary.categories.map { ($0.key.rawValue, .init(items: $0.value.count, bytes: $0.value.bytes)) }),
                sections: Dictionary(uniqueKeysWithValues: ClutterSection.allCases.map {
                    ($0.rawValue, .init(items: summary.sectionCounts[$0] ?? 0, bytes: summary.sectionBytes[$0] ?? 0))
                }),
                steamGames: steam.games.count,
                localGames: localGames.count,
                hiddenHeavyItems: heavy.count,
                internalAuditGroups: audits.count,
                unsafeSystemApps: unsafe.map(\.url.path)
            ))
            return (completedAllStages && unsafe.isEmpty) ? 0 : 1
        }

        print("=== AppCleaner Pro \(AppVersion.current) Smoke Scan (read-only) ===")
        print(String(format: "Elapsed: %.2f s | DirectorySizeCache entries: %d, hits: %d | peak memory: %@",
                     elapsed, cache.count, cache.hitCount, RUFormat.bytes(peakMemory())))
        for stage in stages {
            let name = stage.name.padding(toLength: 18, withPad: " ", startingAt: 0)
            print(String(format: "  %@ %6.2f s", name, stage.seconds))
        }
        print("Apps scanned: \(apps.count)")
        for category in SafetyCategory.allCases {
            let appCount = apps.filter { $0.category == category }.count
            let fileCount = clutter.filter { $0.category == category }.count
            print("  [\(category.rawValue)] \(category.title): \(appCount) apps, \(fileCount) files — \(RUFormat.bytes(summary.categories[category]?.bytes ?? 0))")
        }
        print("Clutter breakdown:")
        for section in ClutterSection.allCases {
            print("  - \(section.title): \(summary.sectionCounts[section] ?? 0) items (\(RUFormat.bytes(summary.sectionBytes[section] ?? 0)))")
        }

        print("Safety check — SIP/OS apps flagged for deletion: \(unsafe.count)")
        for bad in unsafe { print("  ERROR: \(bad.name) (\(bad.bundleID)) -> \(bad.category.rawValue)") }
        guard unsafe.isEmpty else { return 1 }

        print("Removable Apple/Adobe spot-check:")
        for target in ["Final Cut Pro", "GarageBand", "Pages", "Keynote", "Numbers", "Adobe Photoshop 2025", "Safari"] {
            guard let app = apps.first(where: { $0.name.lowercased().contains(target.lowercased()) }) else { continue }
            print("  - \(app.name): cat=\(app.category.rawValue) hardProtected=\(app.isHardProtected) protected=\(app.isProtected) files=\(app.relatedFiles.count) size=\(RUFormat.bytes(app.totalBytes))")
        }
        printHidden(steam: steam, localGames: localGames, audits: audits, heavy: heavy)
        printHardware()
        return 0
    }

    private static func printHidden(steam: SteamAuditResult, localGames: [LocalGameItem], audits: [AppInternalAuditGroup], heavy: [HiddenDataItem]) {
        print("Local games: \(localGames.count) | total=\(RUFormat.bytes(localGames.reduce(0) { $0 + $1.sizeBytes }))")
        for g in localGames.prefix(15) {
            print("  - \(g.name) [\(g.source)]: \(RUFormat.bytes(g.sizeBytes))")
        }
        print("Steam audit: accounts=\(steam.accounts.count) games=\(steam.games.count) total=\(RUFormat.bytes(steam.totalGamesBytes)) otherAccount=\(RUFormat.bytes(steam.otherAccountGamesBytes))")
        for game in steam.games {
            print("  - \(game.name) (\(game.appID)): \(RUFormat.bytes(game.sizeBytes)) otherAccount=\(game.isFromOtherAccount) lastPlayedDays=\(game.daysSincePlayed.map(String.init) ?? "?")")
        }
        print("Hidden heavy items: \(heavy.count) | top 5:")
        for item in heavy.prefix(5) {
            print("  - \(item.title): \(RUFormat.bytes(item.sizeBytes)) (\(item.isHiddenDotfile ? "hidden" : "app-data"))")
        }
        let safe = audits.reduce(Int64(0)) { $0 + $1.safeToDeleteBytes }
        let review = audits.reduce(Int64(0)) { $0 + $1.reviewBytes }
        let essential = audits.reduce(Int64(0)) { $0 + $1.essentialBytes }
        print("AppInternalAudits: groups=\(audits.count) safe=\(RUFormat.bytes(safe)) review=\(RUFormat.bytes(review)) essential=\(RUFormat.bytes(essential))")
        for group in audits.prefix(12) {
            print("  * \(group.appName): safe=\(RUFormat.bytes(group.safeToDeleteBytes)) review=\(RUFormat.bytes(group.reviewBytes)) essential=\(RUFormat.bytes(group.essentialBytes)) items=\(group.items.count)")
            for item in group.items {
                print("      [\(item.safety.rawValue)] \(item.title) (\(item.relativePath)) — \(RUFormat.bytes(item.sizeBytes))")
            }
        }
    }

    private static func printHardware() {
        let memory = MemoryMonitor.readSnapshot()
        print("Memory: \(memory.usedPercent)% used | Swap: \(RUFormat.systemBytes(Int64(memory.swapUsedBytes))) / \(RUFormat.systemBytes(Int64(memory.swapTotalBytes))) | pressure=\(memory.pressureLevel)")
        if let battery = BatteryTelemetry.read() {
            print("Battery: \(battery.currentCapacity)% | health=\(battery.healthPercent)% | cycles=\(battery.cycleCount) | \(String(format: "%.1f", battery.temperatureCelsius))°C | \(battery.amperageMilliamps) mA")
        }
        let smc = SMCController.readChargingState()
        print("SMC supported methods: \(smc.supportedMethods.joined(separator: ", ")) | chargingInhibited=\(smc.chargingInhibited)")
    }

    private static func printJSON<T: Encodable>(_ value: T) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(value) { print(String(decoding: data, as: UTF8.self)) }
    }

    private static func peakMemory() -> Int64 {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return 0 }
        return Int64(usage.ru_maxrss)
    }
}
