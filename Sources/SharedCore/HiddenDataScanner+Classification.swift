import Foundation

extension HiddenDataScanner {
    // MARK: - Universal Internal Data Audit for ALL Apps
    static let wrapperDirNames: Set<String> = [
        "data", "library", "application support", "default", "partitions",
        "ebwebview", "service worker", "indexeddb", "google", "microsoft",
        "msteams", "mozilla", "profiles", "chrome", "brave-browser", "arc",
        "user data", "microsoft edge", "yandex", "yandexbrowser", "vivaldi",
        "opera", "com.operasoftware.opera", "com.operasoftware.operagx", "firefox",
        "containers", "documents", "steamapps", "postbox", "tdata", "user_data",
        "message", "stable", "telegram-data", "storage"
    ]

    public static func parseIndexedDBDomain(folderName: String) -> String {
        var s = folderName
        var isExtension = false
        if s.hasPrefix("chrome-extension_") {
            s = String(s.dropFirst("chrome-extension_".count))
            isExtension = true
        } else if s.hasPrefix("https_") {
            s = String(s.dropFirst("https_".count))
        } else if s.hasPrefix("http_") {
            s = String(s.dropFirst("http_".count))
        }
        if let range = s.range(of: ".indexeddb", options: .caseInsensitive) {
            s = String(s[..<range.lowerBound])
        }
        if s.hasSuffix("_0") {
            s = String(s.dropLast(2))
        }
        if isExtension {
            let short = s.count > 12 ? String(s.prefix(12)) + "…" : s
            return "Расширение (\(short))"
        }
        return s.isEmpty ? folderName : s
    }

    public static func classifyInternalEntry(
        name: String,
        parentName: String,
        appName: String,
        sizeBytes: Int64
    ) -> (safety: AppInternalSafety, title: String, kindLabel: String, explanation: String)? {
        let low = name.lowercased()
        let parentLow = parentName.lowercased()

        // Children of IndexedDB (per-site offline blobs / databases)
        if parentLow == "indexeddb" {
            guard sizeBytes >= 20_000_000 else { return nil }
            let domain = parseIndexedDBDomain(folderName: name)
            return (
                .reviewHeavy,
                "Данные сайта \(domain)",
                "IndexedDB",
                "Локальная база и медиа-файлы сайта \(domain) внутри \(appName). Удаление сбросит только офлайн-данные этого сайта."
            )
        }

        // Messenger media caches (Telegram, WhatsApp)
        let lowApp = appName.lowercased()
        if lowApp.contains("telegram") {
            if (low == "media" && parentLow == "postbox")
                || low == "media_cache"
                || (low == "cache" && parentLow == "user_data") {
                guard sizeBytes >= 20_000_000 else { return nil }
                return (
                    .safeToDelete,
                    "Медиа-кэш Telegram",
                    "Кэш мессенджера",
                    "Кэшированные фото, видео и файлы Telegram — переписки останутся, медиа подгрузятся из облака заново."
                )
            }
        }
        if lowApp.contains("whatsapp") && low == "media" && parentLow == "message" {
            guard sizeBytes >= 50_000_000 else { return nil }
            return (
                .reviewHeavy,
                "Медиафайлы WhatsApp",
                "Медиа мессенджера",
                "Локально сохранённые фото и видео WhatsApp — проверьте перед удалением."
            )
        }

        // Known safe-to-delete caches, shaders, AI models, crash dumps, logs, temp
        switch low {
        case "optguideondevicemodel":
            return (.safeToDelete, "Локальная ИИ-модель Chrome (Gemini Nano)", "ИИ-модель", "Офлайн-модель браузера — Chrome скачает её снова только если понадобится.")
        case "optguideondeviceclassifiermodel":
            return (.safeToDelete, "Классификатор ИИ-моделей (OptGuide)", "ИИ-модель", "Вспомогательная модель браузера — безопасно удалить.")
        case "optimization_guide_model_store":
            return (.safeToDelete, "Хранилище моделей оптимизации", "ИИ-модель", "Скачанные модели оптимизации Chrome — пересоздаются автоматически.")
        case "screen_ai":
            return (.safeToDelete, "Модуль Screen AI (OCR)", "ИИ-компонент", "Локальная модель распознавания текста на экране — перекачивается при необходимости.")
        case "wasmttsengine":
            return (.safeToDelete, "Озвучка текста (WasmTtsEngine)", "Компонент", "Голосовые модели браузера — скачаются заново при использовании.")
        case "ondeviceheadsuggestmodel":
            return (.safeToDelete, "Модель подсказок поиска", "ИИ-модель", "Временная модель автодополнения адресной строки.")
        case "cachestorage":
            return (.safeToDelete, "Кэш Service Worker (CacheStorage)", "Web-кэш", "Кэшированные ресурсы сайтов и веб-приложений — пересоздаются автоматически.")
        case "scriptcache":
            return (.safeToDelete, "Кэш скриптов Service Worker", "Web-кэш", "Скомпилированные JS-скрипты веб-приложений — безопасно очистить.")
        case "cache", "cache_data", "cache2":
            return (.safeToDelete, "Кэш приложения (\(name))", "Кэш", "Временные файлы для ускорения загрузки — пересоздаются при запуске.")
        case "caches":
            if parentLow == "library" {
                return (.safeToDelete, "Кэш контейнера (Library/Caches)", "Кэш контейнера", "Временный кэш приложения внутри песочницы — полностью безопасен к удалению.")
            }
            return (.safeToDelete, "Временный кэш (\(name))", "Кэш", "Временные файлы — пересоздаются автоматически.")
        case "code cache":
            return (.safeToDelete, "Кэш байткода (Code Cache)", "Кэш", "Кэш скомпилированного кода Electron/Chromium — пересоздаётся автоматически.")
        case "gpucache", "grshadercache", "graphitedawncache", "dawngraphitecache", "dawnwebgpucache", "gpupersistentcache", "shadercache", "media cache", "videodecodestats", "persistentcache":
            return (.safeToDelete, "GPU / шейдерный кэш (\(name))", "Шейдеры / GPU", "Временный графический кэш — пересоздаётся при следующем запуске.")
        case "cacheddata", "cachedprofilesdata", "cachedconfigurations":
            return (.safeToDelete, "Кэшированные данные интерфейса (\(name))", "Кэш", "Временные компиляции и снимки профиля — пересоздаются автоматически.")
        case "cachedextensionvsixs":
            return (.safeToDelete, "Архивы установленных расширений (VSIX)", "Архивы расширений", "Уже распакованные установочные пакеты расширений VS Code — сами расширения останутся.")
        case "component_crx_cache", "extensions_crx_cache", "webstore downloads":
            return (.safeToDelete, "Кэш пакетов обновлений (\(name))", "Архивы обновлений", "Скачанные установочные архивы компонентов и расширений.")
        case "crashpad", "crash reports", "crash-reports", "diagnosticreports":
            return (.safeToDelete, "Отчёты о сбоях (\(name))", "Отчёты о сбоях", "Старые дампы и журналы падений — безопасно удалить.")
        case "logs":
            return (.safeToDelete, "Журналы работы (Logs)", "Логи", "Текстовые логи — не влияют на работу приложения.")
        case "temp", "tmp", "temporaryitems":
            return (.safeToDelete, "Временные файлы (\(name))", "Временные файлы", "Рабочие временные файлы — безопасно очистить.")
        case "fontcache":
            return (.safeToDelete, "Кэш шрифтов (FontCache)", "Кэш шрифтов", "Временный кэш отображения шрифтов Office — пересоздаётся автоматически.")
        case "depotcache", "downloading", "appcache":
            return (.safeToDelete, "Кэш и недокачанные файлы (\(name))", "Кэш Steam", "Временные файлы обновлений и витрины — пересоздаются автоматически.")
        case "updates", "shipit":
            return (.safeToDelete, "Старые файлы обновлений (\(name))", "Обновления", "Загруженные установщики автообновления приложения.")
        default:
            break
        }

        // Review-heavy optional data
        let isMinecraft = appName.lowercased().contains("minecraft") || appName.lowercased().contains("tlauncher")
        switch low {
        case "webstorage", "file system":
            guard sizeBytes >= 50_000_000 else { return nil }
            return (.reviewHeavy, "Хранилище веб-данных (\(name))", "WebStorage", "Крупные офлайн-файлы сайтов/веб-клиента. Удаление может сбросить офлайн-кэш.")
        case "assets":
            guard isMinecraft && sizeBytes >= 25_000_000 else { return nil }
            return (.reviewHeavy, "Ресурсы и звуки (assets)", "Игровые файлы", "Ассеты игры (Minecraft) — скачаются снова при запуске выбранной версии.")
        case "libraries":
            guard isMinecraft && sizeBytes >= 25_000_000 else { return nil }
            return (.reviewHeavy, "Библиотеки версий (libraries)", "Игровые файлы", "Java-библиотеки игры — при необходимости докачаются лаунчером.")
        case "runtime":
            guard isMinecraft && sizeBytes >= 25_000_000 else { return nil }
            return (.reviewHeavy, "Встроенная среда запуска (runtime)", "Игровые файлы", "Встроенная Java для старых/новых версий Minecraft.")
        case "versions":
            guard isMinecraft && sizeBytes >= 25_000_000 else { return nil }
            return (.reviewHeavy, "Установленные версии (versions)", "Игровые файлы", "Файлы разных версий Minecraft — старые можно убрать.")
        case "starter", "repo":
            guard isMinecraft && sizeBytes >= 25_000_000 else { return nil }
            return (.reviewHeavy, "Файлы лаунчера (\(name))", "Лаунчер", "Скачанные пакеты и обновления лаунчера TLauncher.")
        case "mods", "resourcepacks", "shaderpacks":
            guard isMinecraft && sizeBytes >= 25_000_000 else { return nil }
            return (.reviewHeavy, "Моды / пакеты ресурсов (\(name))", "Модификации", "Пользовательские моды или текстуры — удаляйте только ненужные.")
        case "engines", "wrapper", "bottles":
            guard sizeBytes >= 50_000_000 else { return nil }
            return (.reviewHeavy, "Среда Windows / Wine (\(name))", "Контейнер Wine", "Движки или оболочки Wineskin/CrossOver — могут быть нужны запущенным Windows-программам.")
        case "ttlibrary":
            guard sizeBytes >= 50_000_000 else { return nil }
            return (.reviewHeavy, "Загруженные выпуски подкастов", "Медиа-файлы", "Локально сохранённые эпизоды Apple Podcasts.")
        default:
            break
        }

        // Essential app data (PROTECTED — never delete!)
        if low == "saves" {
            guard sizeBytes >= 1_000_000 else { return nil }
            return (.essentialKeep, "Сохранения миров (saves)", "Сохранения", "Ваши игровые миры и сохранения — НЕ удалять!")
        }
        if low.hasPrefix("worlds") || low == "servers.dat" {
            guard sizeBytes >= 1_000_000 else { return nil }
            return (.essentialKeep, "Данные серверов / миров (\(name))", "Сохранения", "Ваши настройки серверов и список миров — защищено.")
        }

        switch low {
        case "user":
            guard sizeBytes >= 5_000_000 else { return nil }
            return (.essentialKeep, "Настройки и профиль (User)", "Настройки", "Ваши настройки, сниппеты и расширенные параметры редактора — НЕ удалять.")
        case "extensions":
            guard sizeBytes >= 5_000_000 else { return nil }
            return (.essentialKeep, "Установленные расширения", "Расширения", "Ваши активные расширения и плагины — НЕ удалять.")
        case "local storage", "session storage":
            guard sizeBytes >= 5_000_000 else { return nil }
            return (.essentialKeep, "Сессии и авторизации (\(name))", "Сессии", "Данные активных входов и локальное состояние сайтов — защищено.")
        case "bookmarks", "login data", "cookies", "history", "preferences", "keychains", "databases":
            guard sizeBytes >= 5_000_000 else { return nil }
            return (.essentialKeep, "Важные данные (\(name))", "Ключевые данные", "Закладки, история, входы или базы данных приложения — НЕ удалять.")
        case "outlook":
            guard sizeBytes >= 5_000_000 else { return nil }
            return (.essentialKeep, "Почта и профили Outlook", "Почта", "Локальные письма и профили Microsoft Outlook — НЕ удалять.")
        case "solutionpackages":
            guard sizeBytes >= 5_000_000 else { return nil }
            return (.essentialKeep, "Компоненты Office (SolutionPackages)", "Компоненты", "Служебные пакеты интерфейса Microsoft Office — НЕ удалять.")
        case "microsoftregistrationdb":
            guard sizeBytes >= 5_000_000 else { return nil }
            return (.essentialKeep, "Реестр настроек Office", "База настроек", "Внутренняя база регистрации компонентов Office — НЕ удалять.")
        case "user content.localized":
            guard sizeBytes >= 5_000_000 else { return nil }
            return (.essentialKeep, "Пользовательские шаблоны Office", "Шаблоны", "Ваши шаблоны и пользовательские файлы Office — защищено.")
        default:
            return nil
        }
    }
}
