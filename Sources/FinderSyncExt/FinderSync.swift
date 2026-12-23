import Cocoa
import FinderSync

@objc(FinderSync)
class FinderSync: FIFinderSync {
    private var isShowingHidden: Bool = false

    override init() {
        super.init()
        FIFinderSyncController.default().directoryURLs = [URL(fileURLWithPath: "/")]
        isShowingHidden = Self.readFinderShowHidden()

        DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.appcleanerpro.hiddenFilesChanged"),
            object: nil,
            queue: .main
        ) { [weak self] note in
            if let flag = note.object as? String {
                self?.isShowingHidden = (flag == "1")
            } else {
                self?.isShowingHidden = Self.readFinderShowHidden()
            }
        }
    }

    private static func readFinderShowHidden() -> Bool {
        CFPreferencesAppSynchronize("com.apple.finder" as CFString)
        guard let val = CFPreferencesCopyAppValue("AppleShowAllFiles" as CFString, "com.apple.finder" as CFString) else {
            return false
        }
        if let b = val as? Bool { return b }
        if let n = val as? NSNumber { return n.boolValue }
        if let s = val as? String {
            let low = s.lowercased()
            return low == "1" || low == "true" || low == "yes"
        }
        return false
    }

    private func loadBundledIcon(_ name: String, fallbackSymbol: String) -> NSImage {
        let bundle = Bundle(for: type(of: self))
        if let url = bundle.url(forResource: name, withExtension: "png"),
           let img = NSImage(contentsOf: url) {
            return img
        }
        let img = NSImage(systemSymbolName: fallbackSymbol, accessibilityDescription: "AppCleaner Pro") ?? NSImage()
        img.isTemplate = false
        return img
    }

    override var toolbarItemName: String {
        return "AppCleaner Pro"
    }

    override var toolbarItemToolTip: String {
        return "Показать или спрятать скрытые файлы (AppCleaner Pro)"
    }

    override var toolbarItemImage: NSImage {
        let img = loadBundledIcon("ToolbarEye", fallbackSymbol: "eye.circle.fill")
        img.size = NSSize(width: 22, height: 22)
        return img
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu {
        let menu = NSMenu(title: "AppCleaner Pro")
        let menuIcon = loadBundledIcon("MenuEye", fallbackSymbol: "eye.fill")
        menuIcon.size = NSSize(width: 18, height: 18)

        let selected = FIFinderSyncController.default().selectedItemURLs() ?? []

        switch menuKind {
        case .toolbarItemMenu:
            isShowingHidden = Self.readFinderShowHidden()
            let toggleTitle = isShowingHidden ? "Спрятать скрытые файлы" : "Показать скрытые файлы"
            let toggleItem = NSMenuItem(title: toggleTitle, action: #selector(toggleHiddenAction(_:)), keyEquivalent: "")
            toggleItem.target = self
            toggleItem.image = menuIcon
            menu.addItem(toggleItem)

            if !selected.isEmpty {
                menu.addItem(NSMenuItem.separator())
                let hideItem = NSMenuItem(title: "Скрыть выбранные файлы", action: #selector(hideSelectedAction(_:)), keyEquivalent: "")
                hideItem.target = self
                menu.addItem(hideItem)

                let unhideItem = NSMenuItem(title: "Сделать выбранные видимыми", action: #selector(unhideSelectedAction(_:)), keyEquivalent: "")
                unhideItem.target = self
                menu.addItem(unhideItem)

                let delItem = NSMenuItem(title: "Удалить через Абсолютный удалильщик...", action: #selector(absoluteDeleteAction(_:)), keyEquivalent: "")
                delItem.target = self
                menu.addItem(delItem)
            }

            menu.addItem(NSMenuItem.separator())
            let openItem = NSMenuItem(title: "Открыть AppCleaner Pro", action: #selector(openAppAction(_:)), keyEquivalent: "")
            openItem.target = self
            menu.addItem(openItem)

        case .contextualMenuForItems:
            let delItem = NSMenuItem(title: "Удалить полностью (AppCleaner Pro)", action: #selector(absoluteDeleteAction(_:)), keyEquivalent: "")
            delItem.target = self
            delItem.image = menuIcon
            menu.addItem(delItem)

            let hideItem = NSMenuItem(title: "Скрыть файл / папку", action: #selector(hideSelectedAction(_:)), keyEquivalent: "")
            hideItem.target = self
            menu.addItem(hideItem)

            let unhideItem = NSMenuItem(title: "Сделать видимым", action: #selector(unhideSelectedAction(_:)), keyEquivalent: "")
            unhideItem.target = self
            menu.addItem(unhideItem)

        default:
            break
        }
        return menu
    }

    private func openCustomURL(host: String, paths: [String] = []) {
        var comps = URLComponents()
        comps.scheme = "appcleanerpro"
        comps.host = host
        if !paths.isEmpty {
            comps.queryItems = paths.map { URLQueryItem(name: "path", value: $0) }
        }
        guard let url = comps.url else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func toggleHiddenAction(_ sender: Any?) {
        isShowingHidden.toggle()
        openCustomURL(host: "toggle-hidden")
    }

    @objc private func hideSelectedAction(_ sender: Any?) {
        let paths = (FIFinderSyncController.default().selectedItemURLs() ?? []).map(\.path)
        openCustomURL(host: "hide-item", paths: paths)
    }

    @objc private func unhideSelectedAction(_ sender: Any?) {
        let paths = (FIFinderSyncController.default().selectedItemURLs() ?? []).map(\.path)
        openCustomURL(host: "unhide-item", paths: paths)
    }

    @objc private func absoluteDeleteAction(_ sender: Any?) {
        let paths = (FIFinderSyncController.default().selectedItemURLs() ?? []).map(\.path)
        openCustomURL(host: "absolute-delete", paths: paths)
    }

    @objc private func openAppAction(_ sender: Any?) {
        openCustomURL(host: "open")
    }
}
