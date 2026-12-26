# Privacy Policy — AppCleaner Pro

AppCleaner Pro is a **local-first, zero-telemetry** macOS utility. It has no backend servers, no analytics SDKs, no crash uploaders, no advertising identifiers, and no background network polling by default.

## Complete List of Network Requests

AppCleaner Pro performs **zero** network requests on launch or during scanning, disk mapping, App X-Ray, Storage Replay, Power Comparison, or battery monitoring, unless you explicitly trigger or enable one of the three voluntary actions below:

1. **AppCleaner Pro self-update check (opt-in / manual only)**
   - **Endpoint:** `GET https://api.github.com/repos/Yeeen0/MyAppCleanerPro/releases/latest`
   - **When:** Only when you click *«Проверить обновления»* in Settings, or if you explicitly enable the off-by-default setting *«Проверять обновления AppCleaner Pro»*.
   - **Data sent:** Standard HTTP request with `User-Agent: AppCleanerPro/<version>`. No hardware IDs, serial numbers, paths, or user identifiers.
   - **Behavior:** Read-only version check. Never downloads or executes binaries automatically; opening the release page happens in your browser only when you click it.

2. **Installed-app Sparkle update check (manual button only)**
   - **Endpoint:** HTTPS `SUFeedURL` feeds declared inside the `Info.plist` of your installed third-party apps (HTTP feeds are rejected).
   - **When:** Only when you click *«Обновления»* on the Apps screen.

3. **Voluntary GitHub diagnostic report (manual preview & submission)**
   - **Endpoint:** Opens `https://github.com/Yeeen0/MyAppCleanerPro/issues/new` in your default browser.
   - **When:** Only when you open *Settings → Privacy Center*, inspect the exact allowlist-only JSON/text preview locally, and explicitly click to open GitHub Issues.
   - **Strict allowlist:** Contains only AppCleaner Pro version, macOS version, optional hardware model (off-able), AppleSMC capability flags, and aggregate numeric counts. Automated sentinel tests enforce that usernames, home paths, hostnames, serial numbers, UUIDs, filenames, and installed app names can **never** appear in a report.

## Local Data Stored on Your Mac

All state stays strictly on your Mac inside `~/Library/Application Support/AppCleanerPro/` (permissions `0700` / `0600`):

- **Scan cache & cleanup history:** Local summaries and receipts so screens open instantly. Clearable anytime from Settings.
- **Undo journal:** Local Trash restore metadata so `⌘Z` works across restarts.
- **Opt-in Storage Replay & cache regrowth (`Timeline/`):** **Off by default.** When enabled, folder paths are **never** stored in plaintext — only 16-byte HMAC-SHA256 digests derived from a local random 256-bit key (`0600`). Turning Storage Replay off or clicking *«Очистить историю роста»* permanently deletes both snapshots and the local key without affecting Undo.
- **Root quarantine & battery daemon (optional, `/Library/Application Support/AppCleanerPro/`):** Only created if you install the optional battery daemon or use root quarantine in *Принудительное удаление*. Removable completely via *Settings → «Удалить AppCleaner Pro полностью»*.
