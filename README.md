# AppCleaner Pro 4.0

![macOS 14+](https://img.shields.io/badge/macOS-14%2B-blue?logo=apple&logoColor=white)
![Apple Silicon](https://img.shields.io/badge/Arch-Apple%20Silicon%20(arm64)-black?logo=apple&logoColor=white)
![Swift](https://img.shields.io/badge/Swift-6.1%2B%20Toolchain%20(Swift%205%20mode)-orange?logo=swift&logoColor=white)
![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)
[![Download Latest Release](https://img.shields.io/github/v/release/Yeeen0/MyAppCleanerPro?label=Download&color=brightgreen)](https://github.com/Yeeen0/MyAppCleanerPro/releases/latest)

Нативное open-source macOS-приложение (**SwiftUI + AppKit + Charts + IOKit + AppleSMC + FinderSync**) для глубокой и безопасной очистки диска, наглядного анализа роста папок (**Storage Replay**), симуляции последствий удаления (**App X-Ray**) и честного мониторинга/ограничения зарядки аккумулятора на Apple Silicon.

> **Принцип v4.0 — «Куда ушло место и что я могу вернуть?»**
> Сохранять ориентир между Обзором, Картой диска, планом и историей · Показывать доказательства и последствия до действия · Без фоновых циклов анимации и без телеметрии.

## Что нового в AppCleaner Pro 4.0

- **Новый дизайн-язык «Срез» (Light & Dark sRGB)** — спокойная графика, две независимые колонки **«Связь»** и **«Последствие»** (строка честно показывает *«Доказано · Проект»*), фирменный визуальный **«Срез»** на Карте диска, 3D-иллюстрации и **переключатель иконки в Dock** в Настройках (*Liquid Glass*, *Obsidian Pro*, *Classic Cobalt*).
- **Storage Replay («Показать неделю»)** — опциональные локальные дневные срезы до 30 календарных дней с HMAC-SHA256-хешированием путей (без хранения открытых путей в `Timeline/`), отзывом согласия по `consentEpoch` и защитой от искажений при смене Full Disk Access или тома.
- **App X-Ray («Что останется работать?»)** — read-only обратный индекс подписанных App Groups, контейнеров, `launchd`-демонов, плагинов и общих ресурсов других программ, согласованный с планом удаления.
- **Честные квитанции APFS (`OperationReceipt` + `VolumeSampler`)** — замер реальной дельты свободного места со знаком по подтверждённому UUID каждого затронутого тома, честное пояснение для Корзины и привязанная кнопка возврата `⌘Z`.
- **Батарея v4 с полноценным read-only режимом наблюдения** — горизонтальная схема потоков мощности, история 7/30/90 дн. с разрывами без ложных линий, единый авторизатор записи в AppleSMC (`SMCWriteAuthorizer`) и проверка совместимости протокола демона `v3`.
- **Сравнение источников питания (2 × 60 с, read-only)** — «Почему Mac разряжается от сети?» с медианами/IQR, контролем одинаковой нагрузки (`max(3 Вт, 15% × min)`), порогом устойчивого разряда (≥80% точек ≤ −2 Вт на AC) и отделением Auto-Discharge от слабого адаптера.
- **Устойчивость результата («Сейчас / На неделю»)** — опциональный локальный учёт повторного роста подтверждённых кэшей (окно 6–8 дней, HMAC-ключ, справочный диапазон при 2–4 эпизодах, ранжирование внутри того же уровня безопасности с 5+ наблюдений).
- **Acoustic Identity v4 (`SoundEngine`)** — 8 пререндеренных тактильных `.caf`-сигналов (48 kHz PCM) с трёхуровневой проверкой CoreAudio HAL (`audible / muted / unknown`) и консервативным молчанием на неизвестном маршруте.
- **Усиление безопасности root-границы** — единый SHA-256 staging для helper, прямые системные утилиты Apple, graceful termination (без авто-`SIGKILL`), привязка объекта к `(dev, ino)` для защиты от TOCTOU, защита потомков с учётом case-insensitivity/симмлинков, приватный root-карантин `0700`/`0600` с per-UID проекциями, прозрачная [политика приватности](PRIVACY.md) и последовательная кнопка *«Удалить AppCleaner Pro полностью»*.

## Скачать и установить

Готовые сборки доступны на странице [**Releases (последняя версия)**](https://github.com/Yeeen0/MyAppCleanerPro/releases/latest).

### Первый запуск (ad-hoc сборка и Gatekeeper)

AppCleaner Pro распространяется как открытая сборка с **ad-hoc подписью и Hardened Runtime (`--options runtime`)**, без платной Apple Developer notarization:

1. **Проверьте контрольную сумму** по `SHA256SUMS.txt`:
   ```bash
   shasum -a 256 -c SHA256SUMS.txt
   ```
2. **Штатный способ (рекомендуется):** щёлкните правой кнопкой по `AppCleaner Pro.app` в Finder → **«Открыть»**, либо откройте *Системные настройки → Конфиденциальность и безопасность* и нажмите **«Всё равно открыть»**.
3. **Продвинутый способ (только после проверки `SHA256SUMS.txt`):**
   ```bash
   xattr -dr com.apple.quarantine "/Applications/AppCleaner Pro.app"
   ```

### Быстрая сборка из исходников (Xcode не требуется)

```bash
git clone https://github.com/Yeeen0/MyAppCleanerPro.git && cd MyAppCleanerPro && ./Scripts/bundle_app.sh --install
```

Сборка релизных DMG/ZIP и `SHA256SUMS.txt`:

```bash
./Scripts/package_release.sh
```

## Приватность (0 телеметрии)

Полный перечень всех возможных сетевых запросов (только добровольные и opt-in) и локальных файлов описан в [PRIVACY.md](PRIVACY.md). В *Настройки → Privacy Center* можно сформировать allowlist-отчёт с локальным предпросмотром перед публикацией на GitHub Issues.

## Тестирование и диагностика

```bash
# Модульные тесты (Swift Testing — строго read-only, 0 записей SMC)
swift test --enable-swift-testing --disable-xctest
swift test --sanitize=thread --enable-swift-testing --disable-xctest
swift test --sanitize=address --enable-swift-testing --disable-xctest

# Read-only диагностика без запуска GUI
"/Applications/AppCleaner Pro.app/Contents/MacOS/AppCleanerPro" --smoke-scan
"/Applications/AppCleaner Pro.app/Contents/Helpers/macguard-smc" status
```

## Лицензия

Проект распространяется под лицензией [MIT License](LICENSE). Критические системные файлы macOS (SIP) защищены от удаления.
