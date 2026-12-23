# AppCleaner Pro v2.4.0

Нативное macOS-приложение (SwiftUI + AppKit + Charts + IOKit + AppleSMC + FinderSync) для глубокой очистки диска, безопасного аудита скрытых внутренних данных всех приложений и аппаратного ограничения зарядки аккумулятора на MacBook (Apple Silicon).

## Основные возможности

### 1. Умный удалитель приложений и SmartDelete
- Поиск связанных файлов по 30+ путям (`Application Support`, `Caches`, `Containers`, `Group Containers`, `Preferences`, `Saved Application State`, `Logs`, `LaunchAgents`, `LaunchDaemons`, `PrivilegedHelperTools`, `receipts`, плагины и виджеты).
- **SmartDelete Watcher** (`FSEventStream` на `~/.Trash`) — автоматически предлагает удалить хвосты приложения, перенесённого в Корзину.
- **Отмена удаления (`⌘Z`)** — восстановление последних батчей из Корзины.
- **Абсолютный удалильщик** — принудительное удаление с авто-эскалацией прав (`macguard-smc force-delete`) и живым прогрессом, строгой защитой SIP/OS-компонентов и TCC-совместимым локальным удалением контейнеров (`shredLocally`).
- Независимые категории безопасности: *Обязательно удалить*, *Рекомендую*, *Проверить*, *Активные*, *Нельзя удалять*.

### 2. Скрытые данные всех приложений и Steam
- Рекурсивный аудит внутренних папок всех программ в `~/Library/Application Support`, `~/Library/Containers` и `~/Library/Group Containers`.
- Строгое разделение на 3 уровня:
  - **Безопасно удалить** — кэши приложений, `Service Worker/CacheStorage`, GPU/шейдерные кэши, архивы расширений (`CachedExtensionVSIXs`), кэши контейнеров (`Data/Library/Caches`), логи, отчёты о сбоях и локальные ИИ-модели браузера (`OptGuideOnDeviceModel`).
  - **Проверить** — крупные данные отдельных сайтов (`IndexedDB` с расшифровкой домена), `WebStorage`, файлы Minecraft/TLauncher и Wineskin с поддержкой раскрытия подпапок (`▾`).
  - **Нужно приложению** (защищено, без кнопки удаления) — `Extensions`, `History`, `Local Storage`, `User` (VS Code), `Outlook`, `SolutionPackages`, `saves`.
- Отдельный парсер **Steam** (VDF/ACF) — определяет игры, установленные с других аккаунтов, и позволяет удалять отдельные игры без удаления самого клиента Steam.

### 3. Глубокая очистка, карта диска и память
- Разделы: **Установщики** (`.dmg` / `.pkg` / `.zip`), **Остатки**, **Кэши и Dev**, **Гиганты диска (> 100 МБ)**, **Дубликаты (3-этапный SHA-256)**, **Автозапуск**, **Плагины и виджеты**.
- Интерактивная **Карта диска**, сохранение результатов сканирования (`last-scan.json`, `scan-history.json`).
- **Монитор RAM и Swap** (Mach `host_statistics64`, `sysctl vm.swapusage`, топ-процессы, `purge`).

### 4. Аппаратный лимит зарядки AppleSMC и MagSafe LED (`v2.4.0`)
- Регулируемый порог **50–100%** (быстрые пресеты `80–100%`), гистерезис, разовая дозарядка до `100%` и **Auto-Discharge** до лимита (защитный порог ≤ 25%).
- Фоновый демон `com.appcleanerpro.batteryd` (`macguard-smc daemon`) работает без постоянного ввода пароля.
- **Перехват сна и пробуждения** (`IORegisterForSystemPower`: `kIOMessageSystemWillSleep` / `kIOMessageSystemHasPoweredOn`) — останавливает зарядку перед сном и мгновенно проверяет лимит после пробуждения (включая Power Nap).
- **Удержание при выключении Mac** (`SIGTERM`/`SIGINT`) — не сбрасывает блокировку SMC при выключении, если лимит активен. *(Примечание: на Apple Silicon без запущенной macOS контроллер не отслеживает процент с нуля при выключенном питании — удержание работает для уже остановленной зарядки; для зарядки до 80% и остановки используйте сон или опцию «Не давать Mac уснуть до лимита».)*
- **Зелёный индикатор MagSafe** — управление ключом AppleSMC `ACLC` (`0x03` — зелёный на паузе, `0x00` — авто при зарядке).

### 5. Расширение Finder
- Встроенное `AppCleanerFinderSync.appex` для быстрого переключения видимости скрытых файлов прямо с панели инструментов Finder.

## Структура проекта

```text
Package.swift                  # Swift Package manifest (macOS 14+)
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
```

## Требования

- macOS **14.0+** (тестировано на macOS 15.6 Sequoia, Apple Silicon `M1 Pro`)
- Swift **5.10+** / Command Line Tools (Xcode не обязателен)

## Сборка, тесты и установка

```bash
# Запуск модульных тестов (Swift Testing)
swift test --enable-swift-testing --disable-xctest

# Сборка и упаковка .app в ./build/AppCleaner Pro.app
./Scripts/bundle_app.sh

# Сборка, установка в /Applications/AppCleaner Pro.app и регистрация FinderSync
./Scripts/bundle_app.sh --install
```

Для read-only проверки без запуска GUI:

```bash
"/Applications/AppCleaner Pro.app/Contents/MacOS/AppCleanerPro" --smoke-scan
"/Applications/AppCleaner Pro.app/Contents/Helpers/macguard-smc" status
```

## Лицензия

Этот проект создан для личного использования и обучения. Все операции с AppleSMC и удалением файлов выполняйте с пониманием их последствий; критические системные файлы macOS (SIP) защищены от удаления.
