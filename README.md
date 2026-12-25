# AppCleaner Pro

![macOS 14+](https://img.shields.io/badge/macOS-14%2B-blue?logo=apple&logoColor=white)
![Apple Silicon](https://img.shields.io/badge/Arch-Apple%20Silicon%20(arm64)-black?logo=apple&logoColor=white)
![Swift](https://img.shields.io/badge/Swift-5.10%2B-orange?logo=swift&logoColor=white)
![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)
[![Download Latest Release](https://img.shields.io/github/v/release/Yeeen0/MyAppCleanerPro?label=Download&color=brightgreen)](https://github.com/Yeeen0/MyAppCleanerPro/releases/latest)

Нативное open-source macOS-приложение (SwiftUI + AppKit + Charts + IOKit + AppleSMC + FinderSync) для глубокой очистки диска, безопасного аудита скрытых внутренних данных всех приложений и аппаратного ограничения зарядки аккумулятора на MacBook (Apple Silicon).

## Скачать и установить

Готовые сборки доступны на странице [**Releases (последняя версия)**](https://github.com/Yeeen0/MyAppCleanerPro/releases/latest):

- **Рекомендуется:** [`AppCleaner-Pro-v3.1.2-arm64.dmg`](https://github.com/Yeeen0/MyAppCleanerPro/releases/download/v3.1.2/AppCleaner-Pro-v3.1.2-arm64.dmg) — откройте образ и перетащите **AppCleaner Pro** в папку **Applications**.
- **Альтернатива:** [`AppCleaner-Pro-v3.1.2-arm64.zip`](https://github.com/Yeeen0/MyAppCleanerPro/releases/download/v3.1.2/AppCleaner-Pro-v3.1.2-arm64.zip) — распакуйте и переместите в `/Applications`.
- Контрольные суммы: [`SHA256SUMS.txt`](https://github.com/Yeeen0/MyAppCleanerPro/releases/download/v3.1.2/SHA256SUMS.txt).

### Первый запуск (ad-hoc сборка и Gatekeeper)

AppCleaner Pro распространяется как открытая сборка с **ad-hoc подписью и Hardened Runtime (`--options runtime`)**, без платной Apple Developer notarization. Поэтому при первом открытии macOS покажет стандартное предупреждение Gatekeeper:

1. **Проверьте контрольную сумму** скачанного DMG/ZIP по [`SHA256SUMS.txt`](https://github.com/Yeeen0/MyAppCleanerPro/releases/latest):
   ```bash
   shasum -a 256 -c SHA256SUMS.txt
   ```
2. **Штатный способ (рекомендуется):** щёлкните правой кнопкой по `AppCleaner Pro.app` в Finder → **«Открыть»**, либо откройте *Системные настройки → Конфиденциальность и безопасность* и нажмите **«Всё равно открыть»**.
3. **Продвинутый способ (advanced workaround, только после проверки `SHA256SUMS.txt`):**
   ```bash
   xattr -dr com.apple.quarantine "/Applications/AppCleaner Pro.app"
   ```
   *(Не выполняйте эту команду для непроверенных файлов из недоверенных источников.)*

### Быстрая сборка из исходников

```bash
git clone https://github.com/Yeeen0/MyAppCleanerPro.git && cd MyAppCleanerPro && ./Scripts/bundle_app.sh --install
```

Для создания DMG/ZIP-артефактов релиза и `SHA256SUMS.txt`:

```bash
./Scripts/package_release.sh
```

## Основные возможности

### 1. Умный удалитель приложений, SmartDelete и безопасность данных
- Поиск связанных файлов по 30+ путям (`Application Support`, `Caches`, `Containers`, `Group Containers`, `Preferences`, `Saved Application State`, `Logs`, `LaunchAgents`, `LaunchDaemons`, `PrivilegedHelperTools`, `receipts`, плагины и виджеты) с разделением доказанных связей (Bundle ID / подписанные App Groups / `MCMMetadataIdentifier`) и догадок по имени (никогда не отмечаются автоматически).
- **Неизменяемый `DeletionPlan` и Trust Preview («Почему это безопасно?»)** — перед удалением фиксируется точный список объектов, доказательство связи, обратимость и оценка объёма; в режиме Корзины пользовательские файлы никогда не удаляются безвозвратно.
- **SmartDelete Watcher** (`FSEventStream` на `~/.Trash`) — автоматически предлагает удалить хвосты приложения, перенесённого в Корзину (и игнорирует дубликат `.app`, если на Mac осталась другая рабочая копия с тем же `bundleID`).
- **Событийное наблюдение (`FSEvents`) и Login Item** — точечная перепроверка только изменённых `.app`, cooldown для `~/Games`, пауза в Low Power Mode и автозапуск через `SMAppService`.
- **Отмена удаления (`⌘Z`) и root-карантин** — восстановление последних батчей из Корзины и из приватного root-карантина (`/Library/Application Support/AppCleanerPro/Quarantine/`) даже после перезапуска приложения.
- **Read-only аудит Intel / Rosetta 2** — проверка приложений, вложенных хелперов, системных плагинов и демонов без порчи подписи Universal-бинарников.
- **Абсолютный удалильщик** — принудительное удаление через `macguard-smc` с проверкой SHA-256 манифеста (одно открытие `O_NOFOLLOW`), дескрипторной защитой от TOCTOU (`openat`/`fstatat`/`unlinkat`), проверкой владельца сеанса и строгой защитой SIP/OS-путей.
- **Защита URL-схемы `appcleanerpro://`** — любые входящие ссылки считаются недоверенным вводом; все действия с изменением состояния требуют подтверждения в UI.

### 2. Скрытые данные всех приложений и Steam
- Рекурсивный аудит внутренних папок всех программ в `~/Library/Application Support`, `~/Library/Containers` и `~/Library/Group Containers`.
- Строгое разделение на 3 уровня:
  - **Безопасно удалить** — кэши приложений, `Service Worker/CacheStorage`, GPU/шейдерные кэши, архивы расширений (`CachedExtensionVSIXs`), кэши контейнеров (`Data/Library/Caches`), логи, отчёты о сбоях и локальные ИИ-модели браузера (`OptGuideOnDeviceModel`).
  - **Проверить** — крупные данные отдельных сайтов (`IndexedDB` с расшифровкой домена), `WebStorage`, файлы Minecraft/TLauncher и Wineskin с поддержкой раскрытия подпапок (`▾`).
  - **Нужно приложению** (защищено, без кнопки удаления) — `Extensions`, `History`, `Local Storage`, `User` (VS Code), `Outlook`, `SolutionPackages`, `saves`.
- Отдельный парсер **Steam** (VDF/ACF) — определяет игры, установленные с других аккаунтов и осиротевшие папки без манифеста, и позволяет удалять отдельные игры без удаления самого клиента Steam.
- **Универсальный поиск игр** (`~/Games`, `~/Documents/Games`, нестандартные папки в `~/`, CrossOver / Whisky / Wineskin / Minecraft / PrismLauncher / Epic Games / Battle.net и отдельные игровые `.app`).
- **Кэши мессенджеров** — безопасная очистка медиа-кэша Telegram (`postbox/media`, `media_cache`), аудит медиа WhatsApp и кэшей Discord.

### 3. Глубокая очистка, карта диска и план «Мне нужно N ГБ»
- Разделы: **Установщики** (`.dmg` / `.pkg` / `.zip` / `.ipsw` / `Install macOS *.app`), **Остатки** (включая `Motion Templates.localized` и ресурсы Final Cut Pro), **Кэши и Dev** (включая `Render Files` / `Transcoded Media` внутри `.fcpbundle`), **Гиганты диска (> 100 МБ)**, **Дубликаты (3-этапный SHA-256)**, **Плагины и расширения 8 браузеров (Chrome, Arc, Brave, Edge, Yandex, Opera, Vivaldi, Firefox)**.
- **«Мне нужно N ГБ»** — пошаговый план очистки по «цене возврата» (*Восстановится само* → *Пересоберётся/перекачается* → *Личные данные и приложения только вручную*, без автовыбора личных файлов).
- **Карта диска (Treemap «Плитки» + Sunburst «Кольца»)** на единой версионированной `DiskTreeModel` с изолированным LRU-кэшем, агрегацией «Прочее (N объектов)», двусторонней подсветкой, честной отметкой «Нет доступа» (не `0 Б`), **корзиной сбора** (`⌘`-клик) и раздельным подтверждением обычных файлов и `~/.Trash`.
- **Честные размеры APFS (3 величины + без двойного подсчёта)** — `logicalBytes`, `allocatedBytes` (с дедупликацией hard links) и `estimatedReclaimableBytes` через `getattrlist` + `ATTR_CMNEXT_PRIVATESIZE` (без `F_LOG2PHYS`), плюс дедупликация пересекающихся путей в `ScanSummary`.
- **Dev и ИИ-модели**, **Снимки Time Machine и iCloud**, **Автозапуск** с проверкой подписи, **Что выросло с прошлого скана** (с переходом на Карту диска) и **Монитор RAM и Swap** (топ-процессы опрашиваются только при открытой вкладке памяти).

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

### 6. Приватность, быстрый поиск и автоматизация
- **0 скрытой телеметрии и Privacy Center** — никаких серверов и автоотправки логов; в *Настройки → Privacy Center* можно сформировать и просмотреть локальный allowlist-отчёт (без путей, имён файлов, серийных номеров и списка программ) для добровольной публикации в GitHub Issues или в [таблицу совместимости AppleSMC](https://github.com/Yeeen0/MyAppCleanerPro/issues/new?template=smc_hardware_report.yml).
- **⌘K** — разделы, приложения, скрытые данные и действия в одном поле.
- Ссылки для Быстрых команд (`appcleanerpro://battery?limit=80&topup=0`, `appcleanerpro://battery?topup=1`) — выполняются только после подтверждения в UI.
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
