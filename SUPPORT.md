# Support & FAQ

## How to Get Help

- **Bugs:** Open a [Bug Report](https://github.com/Yeeen0/MyAppCleanerPro/issues/new?template=bug_report.yml).
- **AppleSMC hardware compatibility:** Submit an [AppleSMC Hardware Compatibility Report](https://github.com/Yeeen0/MyAppCleanerPro/issues/new?template=smc_hardware_report.yml).
- **Feature requests:** Open a [Feature Request](https://github.com/Yeeen0/MyAppCleanerPro/issues/new?template=feature_request.yml).
- **Security issues:** See [SECURITY.md](SECURITY.md) (private reporting via GitHub Security Advisories).

## Privacy-Safe Diagnostics

AppCleaner Pro has **no hidden telemetry** and never uploads logs automatically.
To attach safe technical details to a GitHub Issue:

1. Open **AppCleaner Pro → Настройки и защита → Privacy Center → Предпросмотр отчёта…**
2. Review the exact allowlist-only Markdown/JSON report (it contains no usernames, file paths, serial numbers, hardware UUIDs, or app lists).
3. Toggle **«Включить модель Mac»** on or off as you prefer, then copy and paste it into the GitHub Issue form.

## Common Questions

### Why does macOS warn on first launch?
Open-source builds are ad-hoc signed with Hardened Runtime (`--options runtime`) rather than a paid Apple Developer ID notarization certificate.
1. First verify the download checksum against `SHA256SUMS.txt` (`shasum -a 256 -c SHA256SUMS.txt`).
2. Right-click **AppCleaner Pro.app** in Finder → **Open** (or open *System Settings → Privacy & Security* → **Open Anyway**).

### Why are some folders shown as «Нет доступа» on the Disk Map?
Grant **Full Disk Access** in *System Settings → Privacy & Security → Full Disk Access* for AppCleaner Pro, then restart the app.

### How do I enable the Finder toolbar «Eye» button?
Open **Настройки и защита → «Включить кнопку в Finder»**, or enable *AppCleaner Pro Finder* in *System Settings → General → Login Items & Extensions → File Providers / Finder Extensions*.
