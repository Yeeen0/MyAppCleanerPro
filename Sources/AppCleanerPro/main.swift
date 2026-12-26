import SwiftUI
import AppKit
import SharedCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Links that arrived before the window existed. "Delete with AppCleaner Pro" in Finder starts the app
    /// with such a link, and it used to be lost.
    private var pendingURLs: [URL] = []

    var onOpenURLs: (([URL]) -> Void)? {
        didSet {
            guard let onOpenURLs, !pendingURLs.isEmpty else { return }
            let waiting = pendingURLs
            pendingURLs.removeAll()
            onOpenURLs(waiting)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if let onOpenURLs { onOpenURLs(urls) } else { pendingURLs.append(contentsOf: urls) }
    }
}

struct AppCleanerProApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store = ScannerStore()
    @State private var battery = BatteryService()
    @State private var memory = MemoryService()
    @State private var services = OnDemandServices()

    var body: some Scene {
        Window("AppCleaner Pro", id: "main") {
            MainView(store: store, battery: battery, memory: memory, services: services)
                .frame(minWidth: 1080, minHeight: 700)
                .onAppear {
                    ArtworkLoader.shared.applyAppIcon(choice: store.settings.appIconChoice)
                    store.onBatteryCommand = { change in
                        guard battery.canControlBattery else {
                            store.showToast(battery.daemonCompatibility.requiresUserAction
                                ? "Управление батареей заблокировано: обновите фоновый сервис во вкладке «Батарея»"
                                : battery.assessment.modeSubtitle)
                            return
                        }
                        battery.updateConfig(change.apply)
                    }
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
                    if let textView = NSApp.keyWindow?.firstResponder as? NSTextView,
                       let um = textView.undoManager, um.canUndo {
                        um.undo()
                    } else {
                        store.undoLastDeletion()
                    }
                }
                .keyboardShortcut("z", modifiers: .command)
                .disabled(!store.canUndo && !((NSApp.keyWindow?.firstResponder as? NSTextView)?.undoManager?.canUndo ?? false))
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
                Button("Быстрый поиск…") { store.isPaletteOpen.toggle() }
                    .keyboardShortcut("k", modifiers: .command)
                Divider()
                Button("Обзор") { store.selectedDestination = .dashboard }
                    .keyboardShortcut("1", modifiers: .command)
                Button("Приложения") { store.selectedDestination = .apps }
                    .keyboardShortcut("2", modifiers: .command)
                Button("Файлы и мусор") { store.selectedDestination = .deepFiles(.installers) }
                    .keyboardShortcut("3", modifiers: .command)
                Button("Игры и скрытое") { store.selectedDestination = .hiddenAndSteam }
                    .keyboardShortcut("4", modifiers: .command)
                Button("Карта диска") { store.selectedDestination = .diskExplorer }
                    .keyboardShortcut("5", modifiers: .command)
                Button("Абсолютный удалильщик") { store.selectedDestination = .absoluteDeleter }
                    .keyboardShortcut("6", modifiers: .command)
                Button("Dev и ИИ-модели") { store.selectedDestination = .devStorage }
                    .keyboardShortcut("7", modifiers: .command)
                Button("Снимки и iCloud") { store.selectedDestination = .freeSpace }
                    .keyboardShortcut("8", modifiers: .command)
                Button("Память и обслуживание") { store.selectedDestination = .memory }
                    .keyboardShortcut("9", modifiers: .command)
                Button("Автозапуск") { store.selectedDestination = .startupAudit }
                Button("Батарея и лимит") { store.selectedDestination = .battery }
                    .keyboardShortcut("0", modifiers: .command)
            }
        }

        MenuBarExtra {
            MenuBarPopoverView(battery: battery, store: store, memory: memory)
        } label: {
            MenuBarLabel(battery: battery)
        }
        .menuBarExtraStyle(.window)
    }
}

// `--smoke-scan` runs the whole scan without a window; see SmokeScan.swift.
if CommandLine.arguments.contains("--smoke-scan") {
    exit(SmokeScan.run(json: CommandLine.arguments.contains("--json")))
} else {
    AppCleanerProApp.main()
}
