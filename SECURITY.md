# Security Policy

## Scope & Threat Model

AppCleaner Pro is a local-only, open-source macOS utility with **zero hidden telemetry** and **zero backend servers**.
Its security boundary focuses on three critical areas:

1. **User Data Safety**: Hard SIP/OS path protection, immutable `DeletionPlan` snapshots between UI confirmation and execution, Trash-mode isolation (never silently falling back to permanent `removeItem` on user data), and strict validation of untrusted `appcleanerpro://` URLs (all mutating actions require UI confirmation).
2. **Privileged Helper (`macguard-smc`)**: Runs as `root` via `launchd` or explicit macOS admin authorization (`osascript`). Enforces a typed operation allowlist (`quarantine`, `permanentDelete`, `restoreQuarantine`, `purgeQuarantine`), single-open `O_NOFOLLOW` + `fstat` + SHA-256 manifest verification, helper-derived session UID/GID (`getpwuid`), descriptor-based TOCTOU-resistant file ops (`openat`/`fstatat`/`O_NOFOLLOW`/`unlinkat`/`renameat`), private root quarantine with crash-consistent journaling, and `0600` user-owned config validation (rejecting `0666`/symlinks/hard links).
3. **AppleSMC Battery Safety**: Fail-safe state machine with explicit sleep/shutdown restoration, read-back confirmation across all required keys with rollback on partial failure, strict prohibition of adapter inhibit (`CHIE`/`CH0I`) at `<= 25%` charge or unreadable telemetry, and read-only capability probing.

## Reporting a Vulnerability

Please **do not** open a public GitHub Issue for security vulnerabilities (especially privilege escalation, TOCTOU, symlink attacks, or unsafe AppleSMC writes).

Instead, report privately via **GitHub Security Advisories** ("Report a vulnerability" in the Security tab of `https://github.com/Yeeen0/MyAppCleanerPro/security/advisories/new`).

Include:
- Affected component (`SharedCore`, `macguard-smc`, `AppCleanerPro`, `FinderSyncExt`, or `Scripts/`);
- Minimal reproduction steps or proof-of-concept (tested in an isolated temporary directory);
- macOS version and architecture (`arm64`).

We aim to acknowledge security reports promptly and publish a fix with regression tests once resolved.
