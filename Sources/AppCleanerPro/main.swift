import SwiftUI
import AppKit
import SharedCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    var onOpenURLs: (([URL]) -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        onOpenURLs?(urls)
    }
}

struct AppCleanerProApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store = ScannerStore()
    @State private var battery = BatteryService()
    @State private var memory = MemoryService()

    var body: some Scene {
        Window("AppCleaner Pro", id: "main") {
            MainView(store: store, battery: battery, memory: memory)
                .frame(minWidth: 1080, minHeight: 700)
                .onAppear {
                    appDelegate.onOpenURLs = { urls in
                        for url in urls {
                            if url.scheme?.lowercased() == "appcleanerpro" {
                                store.handleCustomURL(url)
                            } else {
                                store.inspectDroppedURLs([url])
                            }
                        }
                    }
                }
        }
        .defaultSize(width: 1240, height: 800)
        .commands {
            CommandGroup(replacing: .undoRedo) {
                Button("Отменить последнее удаление") {
                    store.undoLastDeletion()
                }
                .keyboardShortcut("z", modifiers: .command)
                .disabled(!store.canUndo)
            }
            CommandGroup(after: .newItem) {
                Button("Полное сканирование") {
                    store.startFullScan()
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(store.isScanning)
            }
            CommandGroup(replacing: .appSettings) {
                Button("Настройки и защита…") {
                    store.selectedDestination = .settings
                }
                .keyboardShortcut(",", modifiers: .command)
            }
            CommandMenu("Перейти") {
                Button("Обзор") { store.selectedDestination = .dashboard }
                    .keyboardShortcut("1", modifiers: .command)
                Button("Приложения") { store.selectedDestination = .apps }
                    .keyboardShortcut("2", modifiers: .command)
                Button("Скрытые данные") { store.selectedDestination = .hiddenAndSteam }
                    .keyboardShortcut("3", modifiers: .command)
                Button("Карта диска") { store.selectedDestination = .diskExplorer }
                    .keyboardShortcut("4", modifiers: .command)
                Button("Память (RAM)") { store.selectedDestination = .memory }
                    .keyboardShortcut("5", modifiers: .command)
                Button("Абсолютный удалильщик") { store.selectedDestination = .absoluteDeleter }
                    .keyboardShortcut("6", modifiers: .command)
            }
        }

        MenuBarExtra {
            MenuBarPopoverView(battery: battery, store: store, memory: memory)
        } label: {
            let pct = battery.snapshot?.currentCapacity ?? 0
            HStack(spacing: 3) {
                Image(systemName: battery.config.enabled ? "shield.lefthalf.filled" : "battery.75")
                Text("\(pct)%")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
            }
        }
        .menuBarExtraStyle(.window)
    }
}

// Entry point: support --smoke-scan for zero-GUI automated read-only verification.
if CommandLine.arguments.contains("--smoke-scan") {
    let t0 = Date()
    DirectorySizeCache.shared.beginSession()
    defer { DirectorySizeCache.shared.endSession() }
    let appScanner = AppScanner()
    let apps = appScanner.scanAllApps()
    let diskScanner = DeepDiskScanner()
    let clutter = diskScanner.scanAll(installedApps: apps)
    let steam = HiddenDataScanner.scanSteam()
    let internalAudits = HiddenDataScanner.scanAllAppsInternalData(installedApps: apps)
    let heavy = HiddenDataScanner.scanHiddenHeavyItems()
    let cacheHits = DirectorySizeCache.shared.count
    let elapsed = Date().timeIntervalSince(t0)

    print("=== AppCleaner Pro Smoke Scan (read-only) ===")
    print(String(format: "Elapsed: %.2f s | DirectorySizeCache entries: %d", elapsed, cacheHits))
    print("Apps scanned: \(apps.count)")
    for cat in SafetyCategory.allCases {
        let aCount = apps.filter { $0.category == cat }.count
        let cCount = clutter.filter { $0.category == cat }.count
        let bytes = apps.filter { $0.category == cat }.reduce(Int64(0)) { $0 + $1.totalBytes }
            + clutter.filter { $0.category == cat }.reduce(Int64(0)) { $0 + $1.sizeBytes }
        print("  [\(cat.rawValue)] \(cat.title): \(aCount) apps, \(cCount) files — \(RUFormat.bytes(bytes))")
    }
    print("Clutter breakdown:")
    for sec in ClutterSection.allCases {
        let list = clutter.filter { $0.section == sec }
        let bytes = list.reduce(Int64(0)) { $0 + $1.sizeBytes }
        print("  - \(sec.title): \(list.count) items (\(RUFormat.bytes(bytes)))")
    }
    let unsafeSIPApps = apps.filter {
        MetadataHelper.isSIPProtected(url: $0.url)
        && ($0.category == .mustDelete || $0.category == .recommended)
    }
    print("Safety check — SIP/OS apps flagged for deletion: \(unsafeSIPApps.count)")
    if !unsafeSIPApps.isEmpty {
        for bad in unsafeSIPApps {
            print("  ERROR: \(bad.name) (\(bad.bundleID)) -> \(bad.category.rawValue)")
        }
        exit(1)
    }
    print("Removable Apple/Adobe spot-check:")
    for target in ["Final Cut Pro", "GarageBand", "Pages", "Keynote", "Numbers", "Adobe Photoshop 2025", "Safari"] {
        if let app = apps.first(where: { $0.name.lowercased().contains(target.lowercased()) }) {
            print("  - \(app.name): cat=\(app.category.rawValue) hardProtected=\(app.isHardProtected) protected=\(app.isProtected) files=\(app.relatedFiles.count) size=\(RUFormat.bytes(app.totalBytes))")
        }
    }
    print("Steam audit: accounts=\(steam.accounts.count) games=\(steam.games.count) total=\(RUFormat.bytes(steam.totalGamesBytes)) otherAccount=\(RUFormat.bytes(steam.otherAccountGamesBytes))")
    for g in steam.games {
        print("  - \(g.name) (\(g.appID)): \(RUFormat.bytes(g.sizeBytes)) owner=\(g.ownerAccountName ?? g.lastOwnerID ?? "?") otherAccount=\(g.isFromOtherAccount) lastPlayedDays=\(g.daysSincePlayed.map(String.init) ?? "?")")
    }
    print("Hidden heavy items: \(heavy.count) | top 5:")
    for h in heavy.prefix(5) {
        print("  - \(h.title): \(RUFormat.bytes(h.sizeBytes)) (\(h.isHiddenDotfile ? "hidden" : "app-data"))")
    }
    let intSafe = internalAudits.reduce(Int64(0)) { $0 + $1.safeToDeleteBytes }
    let intReview = internalAudits.reduce(Int64(0)) { $0 + $1.reviewBytes }
    let intEssential = internalAudits.reduce(Int64(0)) { $0 + $1.essentialBytes }
    print("AppInternalAudits: groups=\(internalAudits.count) safe=\(RUFormat.bytes(intSafe)) review=\(RUFormat.bytes(intReview)) essential=\(RUFormat.bytes(intEssential))")
    for g in internalAudits.prefix(12) {
        print("  * \(g.appName): safe=\(RUFormat.bytes(g.safeToDeleteBytes)) review=\(RUFormat.bytes(g.reviewBytes)) essential=\(RUFormat.bytes(g.essentialBytes)) items=\(g.items.count)")
        for it in g.items {
            print("      [\(it.safety.rawValue)] \(it.title) (\(it.relativePath)) — \(RUFormat.bytes(it.sizeBytes))")
        }
    }
    let mem = MemoryMonitor.readSnapshot()
    print("Memory: \(mem.usedPercent)% used | Swap: \(RUFormat.systemBytes(Int64(mem.swapUsedBytes))) / \(RUFormat.systemBytes(Int64(mem.swapTotalBytes))) | pressure=\(mem.pressureLevel)")
    if let bat = BatteryTelemetry.read() {
        print("Battery: \(bat.currentCapacity)% | health=\(bat.healthPercent)% | cycles=\(bat.cycleCount) | \(String(format: "%.1f", bat.temperatureCelsius))°C | \(bat.amperageMilliamps) mA")
    }
    let smc = SMCController.readChargingState()
    print("SMC supported methods: \(smc.supportedMethods.joined(separator: ", ")) | chargingInhibited=\(smc.chargingInhibited)")
    exit(0)
} else {
    AppCleanerProApp.main()
}
