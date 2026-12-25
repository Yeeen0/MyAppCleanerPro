# Contributing to AppCleaner Pro

Contributions, bug fixes, AppleSMC hardware reports, and code reviews are welcome!

## Development Stack (No Xcode Required)

AppCleaner Pro builds natively using **Swift Command Line Tools** on Apple Silicon macOS 14+:

- **Swift + SwiftUI + targeted AppKit** (`Sources/AppCleanerPro`, `Sources/SharedCore`, `Sources/FinderSyncExt`)
- **C** (`Sources/CSMC` — AppleSMC IOKit bridge)
- **Swift Testing** (`import Testing` — never `XCTest`)

## Local Build & Test Commands

```bash
# Run the full unit test suite (strictly read-only, 0 warnings required)
swift test --enable-swift-testing --disable-xctest

# Release build (0 warnings required)
swift build -c release

# Build ad-hoc signed .app bundle with Hardened Runtime (--options runtime)
./Scripts/bundle_app.sh

# Verify inside-out code signature and FinderSync entitlements
codesign --verify --deep --strict "build/AppCleaner Pro.app"
codesign -d --entitlements :- "build/AppCleaner Pro.app/Contents/PlugIns/AppCleanerFinderSync.appex"

# Read-only smoke scan (no SMC writes, no sudo, no filesystem mutations)
.build/release/AppCleanerPro --smoke-scan
```

## Core Engineering Invariants

Please keep these invariants intact in every pull request:

1. **Zero compiler warnings** in both `swift test` and `swift build -c release` under Swift 6 strict concurrency.
2. **User data safety first**: Never auto-select heuristic/name-only matches or personal creative libraries; never permanently delete user files in Trash mode; honor `DeletionPlan` immutability.
3. **Root helper safety**: Never trust caller-supplied `uid`/`gid`/`trashDir` or arbitrary root IPC write paths; never set `0666` permissions on config files read by a root daemon.
4. **Read-only tests**: `swift test` and `--smoke-scan` must never write to AppleSMC, invoke `sudo`/`osascript`, or mutate files outside `temporaryDirectory`.
5. **Zero telemetry**: Do not add analytics SDKs, automatic crash uploaders, or background network calls.
6. **JSON backwards compatibility**: Always use `decodeIfPresent(...) ?? default` when adding fields to persisted `Codable` models.
