# AppCleaner Pro

![macOS 14+](https://img.shields.io/badge/macOS-14%2B-blue?logo=apple&logoColor=white)
![Apple Silicon](https://img.shields.io/badge/Arch-Apple%20Silicon%20(arm64)-black?logo=apple&logoColor=white)
![Swift](https://img.shields.io/badge/Swift-5.10%2B-orange?logo=swift&logoColor=white)
![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)
[![Download Latest Release](https://img.shields.io/github/v/release/Yeeen0/MyAppCleanerPro?label=Download&color=brightgreen)](https://github.com/Yeeen0/MyAppCleanerPro/releases/latest)

Нативное open-source macOS-приложение (SwiftUI + AppKit + Charts + IOKit + AppleSMC + FinderSync) для глубокой очистки диска, безопасного аудита скрытых внутренних данных всех приложений и аппаратного ограничения зарядки аккумулятора на MacBook (Apple Silicon).

## Скачать и установить

Готовые сборки доступны на странице [**Releases (последняя версия)**](https://github.com/Yeeen0/MyAppCleanerPro/releases/latest):

- **Рекомендуется:** [`AppCleaner-Pro-v3.1.0-arm64.dmg`](https://github.com/Yeeen0/MyAppCleanerPro/releases/download/v3.1.0/AppCleaner-Pro-v3.1.0-arm64.dmg) — откройте образ и перетащите **AppCleaner Pro** в папку **Applications**.
- **Альтернатива:** [`AppCleaner-Pro-v3.1.0-arm64.zip`](https://github.com/Yeeen0/MyAppCleanerPro/releases/download/v3.1.0/AppCleaner-Pro-v3.1.0-arm64.zip) — распакуйте и переместите в `/Applications`.
- Контрольные суммы: [`SHA256SUMS.txt`](https://github.com/Yeeen0/MyAppCleanerPro/releases/download/v3.1.0/SHA256SUMS.txt).

### Первый запуск (Gatekeeper)

Поскольку это открытая сборка с ad-hoc подписью (без платной Apple Developer notarization), macOS может показать предупреждение при первом открытии. Снимите карантин одной командой:

```bash
xattr -dr com.apple.quarantine "/Applications/AppCleaner Pro.app"
```

Или откройте *Системные настройки → Конфиденциальность и безопасность* и нажмите **«Всё равно открыть»**.

### Быстрая сборка из исходников

```bash
git clone https://github.com/Yeeen0/MyAppCleanerPro.git && cd MyAppCleanerPro && ./Scripts/bundle_app.sh --install
```

Для создания DMG/ZIP-артефактов релиза и `SHA256SUMS.txt`:

```bash
./Scripts/package_release.sh
```

## Основные возможности

### 1. Умный удалитель приложений и SmartDelete
- Поиск связанных файлов по 30+ путям (`Application Support`, `Caches`, `Containers`, `Group Containers`, `Preferences`, `Saved Application State`, `Logs`, `LaunchAgents`, `LaunchDaemons`, `PrivilegedHelperTools`, `receipts`, плагины и виджеты).
- **SmartDelete Watcher** (`FSEventStream` на `~/.Trash`) — автоматически предлагает удалить хвосты приложения, перенесённого в Корзину.
- **Событийное наблюдение (`FSEvents`) и Login Item** — лёгкое отслеживание новых программ, игр и установщиков без постоянного сканирования 24/7, автозапуск через `SMAppService` и тихое обновление устаревшего кэша (не в режиме энергосбережения).
- **Отмена удаления (`⌘Z`)** — восстановление последних батчей из Корзины; элементы возвращаются и в списки приложения.
- **Обновления программ** — проверка каналов Sparkle по кнопке, метка Homebrew Cask, объём лишнего кода для Intel.
- **Абсолютный удалильщик** — принудительное удаление с авто-эскалацией прав (`macguard-smc force-delete`) и живым прогрессом, строгой защитой SIP/OS-компонентов и TCC-совместимым локальным удалением контейнеров (`shredLocally`).
- Независимые категории безопасности: *Обязательно удалить*, *Рекомендую*, *Проверить*, *Активные*, *Нельзя удалять*.

### 2. Скрытые данные всех приложений и Steam
- Рекурсивный аудит внутренних папок всех программ в `~/Library/Application Support`, `~/Library/Containers` и `~/Library/Group Containers`.
- Строгое разделение на 3 уровня:
  - **Безопасно удалить** — кэши приложений, `Service Worker/CacheStorage`, GPU/шейдерные кэши, архивы расширений (`CachedExtensionVSIXs`), кэши контейнеров (`Data/Library/Caches`), логи, отчёты о сбоях и локальные ИИ-модели браузера (`OptGuideOnDeviceModel`).
  - **Проверить** — крупные данные отдельных сайтов (`IndexedDB` с расшифровкой домена), `WebStorage`, файлы Minecraft/TLauncher и Wineskin с поддержкой раскрытия подпапок (`▾`).
  - **Нужно приложению** (защищено, без кнопки удаления) — `Extensions`, `History`, `Local Storage`, `User` (VS Code), `Outlook`, `SolutionPackages`, `saves`.
- Отдельный парсер **Steam** (VDF/ACF) — определяет игры, установленные с других аккаунтов и осиротевшие папки без манифеста, и позволяет удалять отдельные игры без удаления самого клиента Steam.
- **Универсальный поиск игр** (`~/Games`, `~/Documents/Games`, нестандартные папки в `~/`, CrossOver / Whisky / Wineskin / Minecraft / PrismLauncher / Epic Games / Battle.net и отдельные игровые `.app`).
- **Кэши мессенджеров** — безопасная очистка медиа-кэша Telegram (`postbox/media`, `media_cache`), аудит медиа WhatsApp и кэшей Discord.

### 3. Глубокая очистка, карта диска и память
- Разделы: **Установщики** (`.dmg` / `.pkg` / `.zip`), **Остатки**, **Кэши и Dev** (включая `Render Files` / `Transcoded Media` внутри `.fcpbundle`), **Гиганты диска (> 100 МБ, включая библиотеки `.fcpbundle` / `.photoslibrary` / VM)**, **Дубликаты (3-этапный SHA-256)**, **Автозапуск**, **Плагины и виджеты**. Файлы, которые есть только в iCloud, не читаются и не скачиваются; последняя копия дубликата защищена.
- **Разбор Корзины (`~/.Trash`)** — просмотр самых тяжёлых объектов внутри Корзины и точечное удаление.
- **Карта диска** (treemap) с кэшированной мгновенной навигацией, фильтром, кнопкой «Отмена», защитой от бесконечного цикла на `/` и **корзиной сбора**: ⌘-клик собирает файлы с разных уровней и удаляет их одним действием.
- Реально занятое место отдельно от видимого размера для разреженных файлов (`Docker.raw`, образы виртуальных машин); клоны APFS и жёсткие ссылки не завышают итог.
- **Dev и ИИ-модели** — Xcode, Docker, пакетные менеджеры и каждая модель Ollama, LM Studio, Hugging Face, Whisper, ComfyUI отдельной строкой.
- **Снимки и iCloud** — локальные снимки Time Machine и выгрузка скачанных файлов iCloud без удаления из облака.
- **Кто запускается сам** — агенты, демоны и помощники с проверкой подписи и обратимым отключением.
- **Что выросло с прошлого скана** — папки, прибавившие больше 100 МБ. Сохранение результатов сканирования (`last-scan.json`, `scan-history.json`).
- **Монитор RAM и Swap** (Mach `host_statistics64`, `sysctl vm.swapusage`, топ-процессы, `purge`).

### 4. Аппаратный лимит зарядки AppleSMC и MagSafe LED
- Регулируемый порог **50–100%** (быстрые пресеты `80–100%`), гистерезис, разовая дозарядка до `100%` и **Auto-Discharge** до лимита (защитный порог ≤ 25%).
- Фоновый демон `com.appcleanerpro.batteryd` (`macguard-smc daemon`) работает без постоянного ввода пароля.
- **Перехват сна и пробуждения** (`IORegisterForSystemPower`: `kIOMessageSystemWillSleep` / `kIOMessageSystemHasPoweredOn`) — останавливает зарядку перед сном и мгновенно проверяет лимит после пробуждения (включая Power Nap).
- **Питание от адаптера возвращается всегда**: перед сном, выключением, остановкой сервиса и при сбое чтения батареи. При заряде ≤ 25% отключить адаптер нельзя ни из приложения, ни из командной строки.
- **Защита от перегрева** — пауза зарядки выше выбранного порога (35–42 °C) до остывания на 3 °C.
- **История за 90 дней** (здоровье, температура, заряд) и схема потоков энергии в ваттах.
- **Удержание при выключении Mac** (`SIGTERM`/`SIGINT`) — сохраняет паузу, если лимит уже достигнут. Если заряд ниже, выключенный Mac заряжается как обычно. *(Примечание: на Apple Silicon без запущенной macOS контроллер не отслеживает процент с нуля при выключенном питании — удержание работает для уже остановленной зарядки; для зарядки до 80% и остановки используйте сон или опцию «Не давать Mac уснуть до лимита».)*
- **Зелёный индикатор MagSafe** — управление ключом AppleSMC `ACLC` (`0x03` — зелёный на паузе, `0x00` — авто при зарядке).

### 5. Расширение Finder
- Встроенное `AppCleanerFinderSync.appex` для быстрого переключения видимости скрытых файлов прямо с панели инструментов Finder.

### 6. Быстрый поиск и автоматизация
- **⌘K** — разделы, приложения, скрытые данные и действия в одном поле.
- Ссылки для Быстрых команд: `appcleanerpro://battery?limit=80&topup=0`, `appcleanerpro://battery?topup=1`. Лимит принимается только в пределах 50–100%.
- JSON для скриптов: `macguard-smc status`, `macguard-smc history`, `AppCleanerPro --smoke-scan --json`.

## Структура проекта

```text
Package.swift                  # Swift Package manifest (macOS 14+)
LICENSE                        # MIT License
Sources/
  CSMC/                        # C-мост для чтения/записи ключей AppleSMC
  SharedCore/                  # Модели, сканеры, движок вердиктов, SMC, кэш сканов
  macguard-smc/                # Привилегированный helper & демон питания (launchd)
  FinderSyncExt/               # Расширение FinderSync (свои sandbox entitlements)
  AppCleanerPro/               # SwiftUI GUI-приложение (Views, Services, MenuBarExtra)
Tests/
  SharedCoreTests/             # Модульные тесты (Swift Testing)
Scripts/
  bundle_app.sh                # Сборка .app, генерация иконок, подпись изнутри наружу, установка
  package_release.sh           # Упаковка DMG, ZIP и SHA256SUMS.txt для GitHub Releases
```

## Требования

- macOS **14.0+** (тестировано на macOS 15.6 Sequoia, Apple Silicon `M1 Pro`)
- Swift **5.10+** / Command Line Tools (Xcode не обязателен)

## Тестирование и диагностика

```bash
# Запуск модульных тестов (Swift Testing)
swift test --enable-swift-testing --disable-xctest

# Read-only диагностика без запуска GUI
"/Applications/AppCleaner Pro.app/Contents/MacOS/AppCleanerPro" --smoke-scan
"/Applications/AppCleaner Pro.app/Contents/MacOS/AppCleanerPro" --smoke-scan --json
"/Applications/AppCleaner Pro.app/Contents/Helpers/macguard-smc" status
```

## Лицензия

Проект распространяется под лицензией [MIT License](LICENSE). Вы можете свободно использовать, изучать, изменять и распространять исходный код. Все операции с AppleSMC и удалением файлов выполняйте с пониманием их последствий; критические системные файлы macOS (SIP) защищены от удаления.
