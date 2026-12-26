# Privacy Policy — AppCleaner Pro

AppCleaner Pro is a **local-first, zero-telemetry** macOS utility. It has no backend servers, no analytics SDKs, no crash uploaders, no advertising identifiers, and **zero automatic background network requests**.

## Complete List of Voluntary Network Requests

AppCleaner Pro performs **zero** network requests on launch or during scanning, disk mapping, App X-Ray, Storage Replay, Power Comparison, or battery monitoring, unless you explicitly click one of the three manual actions below:

1. **AppCleaner Pro manual update check (manual button only)**
   - **Endpoint:** `GET https://api.github.com/repos/Yeeen0/MyAppCleanerPro/releases/latest` (ephemeral `URLSession`, redirects off `api.github.com`/`github.com` rejected).
   - **When:** Only when you click *«Проверить обновления сейчас»* in Settings.
   - **Data sent:** Standard HTTP request with `User-Agent: AppCleanerPro/<version>`. No hardware IDs, serial numbers, paths, or user identifiers.
   - **Behavior:** Read-only version check. Release links are strictly verified against `https://github.com/Yeeen0/MyAppCleanerPro/releases/tag/<tag>`. Never downloads or executes binaries automatically.

2. **Installed-app Sparkle update check (manual button only)**
   - **Endpoint:** HTTPS `SUFeedURL` feeds declared inside the `Info.plist` of your installed third-party apps (HTTP feeds are rejected).
   - **When:** Only when you click *«Обновления»* on the Apps screen.

3. **Voluntary GitHub diagnostic report (manual preview & submission)**
   - **Endpoint:** Opens `https://github.com/Yeeen0/MyAppCleanerPro/issues/new` in your default browser.
   - **When:** Only when you open *Settings → Privacy Center*, inspect the exact allowlist-only JSON/Markdown preview locally, and explicitly click to copy or open GitHub Issues.
   - **Strict allowlist:** Contains only AppCleaner Pro version, macOS version/build, architecture, optional `hw.model` (off-able with immediate strip before copy), AppleSMC key presence/type flags (no raw values), permission booleans, scan duration bucket, and fixed error codes. Automated sentinel tests enforce that usernames, home paths, hostnames, serial numbers, UUIDs, filenames, and installed app names never appear.

## Exact Inventory of Local Files Stored on Your Mac

All user state lives strictly on your Mac inside `~/Library/Application Support/AppCleanerPro/` (`0700` directory, `0600` files):

| File / Path | Contents | Permissions | Retention | How to Clear |
|---|---|---|---|---|
| `settings.json` | User preferences & protection rules | `0600` | Until uninstall | *Settings → Удалить AppCleaner Pro полностью* |
| `last-scan.json` | Cached last scan snapshot (app & file paths/sizes) | `0600` | Overwritten each scan | *Settings → Очистить кэш скана* |
| `scan-history.json` | Aggregate scan timestamps, counts, free space (no file paths) | `0600` | Rolling history | *Settings → Удалить AppCleaner Pro полностью* |
| `scan-sizes.json` | Last scan folder paths & sizes (`>=20 MB`) + FDA/volume scope for *«Что выросло»* | `0600` | Overwritten each scan | *Settings → Удалить AppCleaner Pro полностью* |
| `cleanup-history.json` | Cleanup summaries, counts, modes, and signed APFS deltas | `0600` | Rolling history | *Settings → Удалить AppCleaner Pro полностью* |
| `operation-receipts.json` | Operation receipts (volume names/mount paths, counts, item basenames, error samples, Undo link) | `0600` | Last 40 receipts | *Settings → Удалить AppCleaner Pro полностью* |
| `undo-journal.json` | Composite `⌘Z` restore index (`Trash` + root quarantine IDs) | `0600` | Last 20 entries | Preserved by Replay clear; removed on uninstall |
| `Timeline/storage-timeline.json` | **Opt-in (OFF by default).** 30-day Storage Replay snapshots using 16-byte HMAC-SHA256 digests (no plaintext paths) | `0600` | Max 30 calendar days | *Privacy Center → Очистить историю* or toggle Replay OFF |
| `Timeline/regrowth-history.json` | **Opt-in (OFF by default).** HMAC-keyed cache regrowth episodes | `0600` | Max 256 keys | *Privacy Center → Очистить историю* or toggle Replay OFF |
| `Timeline/timeline.key` | **Opt-in (OFF by default).** Local random 256-bit HMAC key | `0600` | Deleted on Replay OFF/Clear | *Privacy Center → Очистить историю* or toggle Replay OFF |

### Optional Root-Owned Files (`/Library/Application Support/AppCleanerPro/`)

Created **only** if you install the optional battery daemon or run privileged root quarantine:

- `macguard-smc`, `battery-config.json` (`0644` root-owned), `battery-status.json` (`0644` root-owned), `/Library/LaunchDaemons/com.appcleanerpro.batterydaemon.plist`: removed when you click *Убрать сервис* or *Удалить AppCleaner Pro полностью*.
- `Quarantine/` (`0700 root:wheel`, authoritative `journal.json` `0600 root:wheel`): private root quarantine storage. Non-root GUI reads only its own UID projection in `QuarantineViews/uid-<uid>.json` (`0600 <uid>:wheel` inside `0711`).
- `run/progress-<uuid>.json` (`0600 <uid>:wheel` inside `0711`): ephemeral per-operation progress file.
- **Multi-user safety:** *«Удалить AppCleaner Pro полностью»* removes the battery daemon, Login Item, FinderSync extension, and the current user's `~/Library/Application Support/AppCleanerPro/`, and intentionally **never** wipes another local user's root quarantine batches.
