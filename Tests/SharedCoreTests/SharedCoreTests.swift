import Foundation
import Testing
@testable import SharedCore

/// Hardware checks run only where the hardware exists; CI machines have no battery and no MagSafe.
enum Hardware {
    static let hasBattery = BatteryTelemetry.read() != nil
    static let hasChargingControl = !SMCController.readChargingState().supportedMethods.isEmpty
    static let hasMagSafeLED = SMCController.readChargingState().supportsMagSafeLED
}

@Suite("SharedCore Unit & Hardware Tests")
struct SharedCoreTests {
    @Test("Russian pluralization")
    func russianPluralization() {
        #expect(RUFormat.days(1) == "1 день")
        #expect(RUFormat.days(2) == "2 дня")
        #expect(RUFormat.days(4) == "4 дня")
        #expect(RUFormat.days(5) == "5 дней")
        #expect(RUFormat.days(11) == "11 дней")
        #expect(RUFormat.days(14) == "14 дней")
        #expect(RUFormat.days(21) == "21 день")
        #expect(RUFormat.days(24) == "24 дня")
        #expect(RUFormat.days(100) == "100 дней")
        #expect(RUFormat.days(102) == "102 дня")

        #expect(RUFormat.launches(1) == "1 запуск")
        #expect(RUFormat.launches(3) == "3 запуска")
        #expect(RUFormat.launches(12) == "12 запусков")
    }

    @Test("Battery telemetry reads sane signed values", .enabled(if: Hardware.hasBattery))
    func batteryTelemetryReadsSaneSignedValues() {
        let snap = BatteryTelemetry.read()
        #expect(snap != nil)
        guard let snap else { return }
        #expect((0...100).contains(snap.currentCapacity))
        #expect((1...100).contains(snap.healthPercent))
        #expect(snap.cycleCount > 0)
        #expect((5.0...70.0).contains(snap.temperatureCelsius))
        #expect((-20_000...20_000).contains(snap.amperageMilliamps))
    }

    @Test("SMC read keys works without root", .enabled(if: Hardware.hasChargingControl))
    func smcReadKeysWorksWithoutRoot() {
        let state = SMCController.readChargingState()
        #expect(state.openError == nil)
        #expect(!state.keys.isEmpty)
        #expect(!state.supportedMethods.isEmpty)
    }

    private func makeSnapshot(capacity: Int, external: Bool = true, fullyCharged: Bool = false) -> BatterySnapshot {
        BatterySnapshot(
            currentCapacity: capacity,
            rawStateOfCharge: capacity,
            nominalChargeCapacity: 8160,
            designCapacity: 8694,
            healthPercent: 94,
            cycleCount: 106,
            temperatureCelsius: 30.0,
            voltageVolts: 12.0,
            amperageMilliamps: -200,
            watts: 2.4,
            externalConnected: external,
            isCharging: false,
            fullyCharged: fullyCharged,
            timeRemainingMinutes: 300,
            adapterWatts: 96,
            dailyMinSoc: 50,
            dailyMaxSoc: 90,
            deviceName: "bq40z651"
        )
    }

    private func makeSMC(inhibited: Bool) -> SMCChargingState {
        SMCChargingState(keys: [], chargingInhibited: inhibited, adapterInhibited: false, supportedMethods: ["CHTE"])
    }

    @Test("Limiter engine hysteresis, top-up, and discharge floor")
    func limiterEngineHysteresisAndTopUp() {
        let cfg = BatteryLimitConfig(enabled: true, limitPercent: 80, hysteresisPercent: 3, topUpOnce: false, allowDischargeToLimit: false)

        let a80 = BatteryLimiterEngine.evaluate(config: cfg, snapshot: makeSnapshot(capacity: 80), smcState: makeSMC(inhibited: false))
        #expect(a80.shouldInhibitCharging)
        #expect(!a80.shouldInhibitAdapter)

        let a78 = BatteryLimiterEngine.evaluate(config: cfg, snapshot: makeSnapshot(capacity: 78), smcState: makeSMC(inhibited: true))
        #expect(a78.shouldInhibitCharging)

        let a77 = BatteryLimiterEngine.evaluate(config: cfg, snapshot: makeSnapshot(capacity: 77), smcState: makeSMC(inhibited: true))
        #expect(!a77.shouldInhibitCharging)

        let cfg100 = BatteryLimitConfig(enabled: true, limitPercent: 100)
        let a100 = BatteryLimiterEngine.evaluate(config: cfg100, snapshot: makeSnapshot(capacity: 100), smcState: makeSMC(inhibited: true))
        #expect(!a100.shouldInhibitCharging)

        let cfgTop = BatteryLimitConfig(enabled: true, limitPercent: 80, topUpOnce: true)
        let aTop = BatteryLimiterEngine.evaluate(config: cfgTop, snapshot: makeSnapshot(capacity: 85, external: true), smcState: makeSMC(inhibited: true))
        #expect(!aTop.shouldInhibitCharging)
        #expect(!aTop.shouldClearTopUp)

        let aTopDone = BatteryLimiterEngine.evaluate(config: cfgTop, snapshot: makeSnapshot(capacity: 100, external: true, fullyCharged: true), smcState: makeSMC(inhibited: false))
        #expect(aTopDone.shouldClearTopUp)
        #expect(aTopDone.shouldInhibitCharging)

        let cfgLow = BatteryLimitConfig(enabled: true, limitPercent: 50, allowDischargeToLimit: true)
        let aLow = BatteryLimiterEngine.evaluate(config: cfgLow, snapshot: makeSnapshot(capacity: 25), smcState: makeSMC(inhibited: true))
        #expect(!aLow.shouldInhibitAdapter)
    }

    @Test("VerdictEngine protection and categories")
    func verdictEngineProtectionAndCategories() {
        let safari = VerdictEngine.evaluateApp(
            name: "Safari", bundleID: "com.apple.Safari",
            url: URL(fileURLWithPath: "/System/Applications/Safari.app"),
            architecture: .universal, isSystemApp: true, isRunning: false, isInDownloads: false,
            appBundleBytes: 20_000_000, supportDataBytes: 0, cacheBytes: 0, totalBytes: 20_000_000,
            unusedDays: 300, ageDays: 400, useCount: 0, hasLaunchItems: false
        )
        #expect(safari.category == .protected)
        #expect(safari.isProtected)

        let nca = VerdictEngine.evaluateApp(
            name: "NCALayer", bundleID: "kz.pki.NCALayer",
            url: URL(fileURLWithPath: "/Applications/NCALayer.app"),
            architecture: .appleSilicon, isSystemApp: false, isRunning: false, isInDownloads: false,
            appBundleBytes: 100_000_000, supportDataBytes: 0, cacheBytes: 0, totalBytes: 100_000_000,
            unusedDays: 200, ageDays: 300, useCount: 0, hasLaunchItems: false
        )
        #expect(nca.category == .protected)
        #expect(nca.isProtected)

        let oldApp = VerdictEngine.evaluateApp(
            name: "OldGame", bundleID: "com.example.oldgame",
            url: URL(fileURLWithPath: "/Applications/OldGame.app"),
            architecture: .intelRosetta, isSystemApp: false, isRunning: false, isInDownloads: false,
            appBundleBytes: 500_000_000, supportDataBytes: 0, cacheBytes: 0, totalBytes: 500_000_000,
            unusedDays: 120, ageDays: 200, useCount: 3, hasLaunchItems: false
        )
        #expect(oldApp.category == .recommended)

        let activeApp = VerdictEngine.evaluateApp(
            name: "VSCode", bundleID: "com.microsoft.VSCode",
            url: URL(fileURLWithPath: "/Applications/Visual Studio Code.app"),
            architecture: .appleSilicon, isSystemApp: false, isRunning: true, isInDownloads: false,
            appBundleBytes: 400_000_000, supportDataBytes: 100_000_000, cacheBytes: 10_000_000, totalBytes: 510_000_000,
            unusedDays: 0, ageDays: 100, useCount: 55, hasLaunchItems: false
        )
        #expect(activeApp.category == .keep)

        let (dmgCat, _, _) = VerdictEngine.evaluateInstaller(
            name: "GoogleChrome.dmg", sizeBytes: 260_000_000, ageDays: 160, matchesInstalledApp: "Google Chrome"
        )
        #expect(dmgCat == .mustDelete)
    }

    @Test("CleanupService refuses protected files and trashes temp file")
    func cleanupServiceRefusesProtectedFilesAndTrashesTempFile() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("acpro_test_\(UUID().uuidString).txt")
        try Data("hello".utf8).write(to: tmp)

        let blocked = CleanupService.moveToTrash(
            items: [(url: tmp, sizeBytes: 5, isProtected: true)],
            summaryTitle: "test blocked",
            recordHistory: false
        )
        #expect(blocked.movedURLs.isEmpty)
        #expect(blocked.failed.count == 1)
        #expect(FileManager.default.fileExists(atPath: tmp.path))

        let allowed = CleanupService.moveToTrash(
            items: [(url: tmp, sizeBytes: 5, isProtected: false)],
            summaryTitle: "test temp",
            recordHistory: false
        )
        #expect(allowed.movedURLs.count == 1)
        #expect(!FileManager.default.fileExists(atPath: tmp.path))
        // Restore and clean up in temp so running tests never pollutes user's real ~/.Trash.
        if let batch = allowed.batch {
            _ = CleanupService.undoBatch(batch, playSound: false)
        }
        try? FileManager.default.removeItem(at: tmp)
    }

    @Test("AppSettings save and load round-trip")
    func appSettingsRoundTrip() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("acpro_settings_\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let original = AppSettings(
            smartDeleteEnabled: false,
            protectRunningApps: true,
            protectAppleApps: true,
            showProtectedApps: false,
            playSounds: false,
            userProtectedPaths: ["/Applications/Example.app"]
        )
        AppSettingsStore.save(original, to: tmp)
        let loaded = AppSettingsStore.load(from: tmp)
        #expect(loaded == original)
        #expect(loaded.isUserProtected(path: "/Applications/Example.app"))
        #expect(!loaded.isUserProtected(path: "/Applications/Other.app"))
    }

    @Test("VerdictEngine respects userLocked protection")
    func verdictEngineUserLockedProtection() {
        let locked = VerdictEngine.evaluateApp(
            name: "SomeApp", bundleID: "com.example.someapp",
            url: URL(fileURLWithPath: "/Applications/SomeApp.app"),
            architecture: .appleSilicon, isSystemApp: false, isRunning: false, isInDownloads: false,
            appBundleBytes: 200_000_000, supportDataBytes: 0, cacheBytes: 0, totalBytes: 200_000_000,
            unusedDays: 250, ageDays: 300, useCount: 0, hasLaunchItems: false,
            userLocked: true, protectRunningApps: true
        )
        #expect(locked.category == .protected)
        #expect(locked.isProtected)
    }

    @Test("CleanupService undoBatch restores trashed file intact")
    func cleanupServiceUndoRoundTrip() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("acpro_undo_\(UUID().uuidString).txt")
        let payload = Data("restore-me-intact".utf8)
        try payload.write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let trashRes = CleanupService.moveToTrash(
            items: [(url: tmp, sizeBytes: Int64(payload.count), isProtected: false)],
            summaryTitle: "undo test",
            recordHistory: false
        )
        #expect(trashRes.movedURLs.count == 1)
        #expect(!FileManager.default.fileExists(atPath: tmp.path))
        guard let batch = trashRes.batch else {
            Issue.record("Expected non-nil TrashBatch for undo")
            return
        }

        let undoRes = CleanupService.undoBatch(batch, playSound: false)
        #expect(undoRes.restoredCount == 1)
        #expect(FileManager.default.fileExists(atPath: tmp.path))
        let readBack = try Data(contentsOf: tmp)
        #expect(readBack == payload)
    }

    @Test("True SIP detection allows Final Cut Pro & GarageBand while locking Safari & Calculator")
    func sipDetectionMatchesRealMacOS() {
        #expect(MetadataHelper.isSIPProtected(url: URL(fileURLWithPath: "/System/Applications/Calculator.app")))
        #expect(MetadataHelper.isSIPProtected(url: URL(fileURLWithPath: "/Applications/Safari.app")))
        #expect(VerdictEngine.isHardCriticalPath("/"))
        #expect(VerdictEngine.isHardCriticalPath("/System"))
        #expect(VerdictEngine.isHardCriticalPath("/Applications"))
        #expect(VerdictEngine.isHardCriticalPath("/private/var/db/receipts"))
        #expect(VerdictEngine.isHardCriticalPath("/Applications/Safari.app"))

        #expect(!VerdictEngine.isHardCriticalPath("/private/var/db/receipts/com.Adobe.pkg.AdobePhotoshop26.bom"))
        #expect(!VerdictEngine.isHardCriticalPath("/tmp/some-test-file.txt"))

        let fcpURL = URL(fileURLWithPath: "/Applications/Final Cut Pro.app")
        if FileManager.default.fileExists(atPath: fcpURL.path) {
            #expect(!MetadataHelper.isSIPProtected(url: fcpURL))
            #expect(!VerdictEngine.isHardCriticalPath(fcpURL.path))
        }
        let gbURL = URL(fileURLWithPath: "/Applications/GarageBand.app")
        if FileManager.default.fileExists(atPath: gbURL.path) {
            #expect(!MetadataHelper.isSIPProtected(url: gbURL))
            #expect(!VerdictEngine.isHardCriticalPath(gbURL.path))
        }

        let fcpVerdict = VerdictEngine.evaluateApp(
            name: "Final Cut Pro", bundleID: "com.apple.FinalCut",
            url: fcpURL, architecture: .universal,
            isSystemApp: false, isRunning: false, isInDownloads: false,
            appBundleBytes: 6_000_000_000, supportDataBytes: 0, cacheBytes: 0, totalBytes: 6_000_000_000,
            unusedDays: 100, ageDays: 200, useCount: 1, hasLaunchItems: false
        )
        #expect(!fcpVerdict.isHardProtected)
        #expect(!fcpVerdict.isProtected)
        #expect(fcpVerdict.category == .recommended)
    }

    @Test("CleanupService deduplicates parent and nested child paths")
    func deduplicateParentChildPathsTest() {
        let items: [(url: URL, sizeBytes: Int64, isProtected: Bool)] = [
            (URL(fileURLWithPath: "/Applications/Adobe Photoshop 2025/Adobe Photoshop 2025.app"), 500, false),
            (URL(fileURLWithPath: "/Applications/Adobe Photoshop 2025"), 700, false),
            (URL(fileURLWithPath: "/private/var/db/receipts/com.Adobe.pkg.AdobePhotoshop26.bom"), 10, false)
        ]
        let dedup = CleanupService.deduplicateParentChildPaths(items)
        #expect(dedup.count == 2)
        #expect(dedup.contains { $0.url.path == "/Applications/Adobe Photoshop 2025" })
        #expect(dedup.contains { $0.url.path == "/private/var/db/receipts/com.Adobe.pkg.AdobePhotoshop26.bom" })
    }

    @Test("Steam VDF/ACF parser detects other-account game accurately")
    func steamVDFParserDetectsOtherAccountGame() {
        let loginVDF = """
        "users"
        {
            "76561199788901580"
            {
                "AccountName" "yea_nu"
                "PersonaName" "Yea_nu"
                "MostRecent" "1"
                "Timestamp" "1797184050"
            }
            "76561199086361526"
            {
                "AccountName" "zzeinl"
                "PersonaName" "KAPACЬ"
                "MostRecent" "0"
                "Timestamp" "1768497825"
            }
        }
        """
        let accounts = HiddenDataScanner.parseSteamAccounts(fromLoginUsersVDF: loginVDF)
        #expect(accounts.count == 2)
        #expect(accounts.first?.accountName == "yea_nu")
        #expect(accounts.first?.isMostRecent == true)

        let manifestACF = """
        "AppState"
        {
            "appid" "1682970"
            "name" "Uncrashed : FPV Drone Simulator"
            "installdir" "Uncrashed FPV Drone Sim"
            "LastPlayed" "1769223781"
            "SizeOnDisk" "21040730214"
            "LastOwner" "76561199086361526"
        }
        """
        let parsed = HiddenDataScanner.parseSteamGameManifest(
            manifestACF,
            manifestURL: URL(fileURLWithPath: "/tmp/appmanifest_1682970.acf"),
            steamAppsDir: URL(fileURLWithPath: "/tmp/steamapps"),
            accounts: accounts
        )
        #expect(parsed != nil)
        #expect(parsed?.name == "Uncrashed : FPV Drone Simulator")
        #expect(parsed?.isFromOtherAccount == true)
        #expect(parsed?.ownerAccountName == "zzeinl")
        #expect((parsed?.daysSincePlayed ?? 0) > 100)
    }

    @Test("MemoryMonitor reads sane Apple Silicon RAM & Swap metrics")
    func memoryMonitorReadsSaneMetrics() {
        let snap = MemoryMonitor.readSnapshot()
        #expect(snap.totalBytes >= 4 * 1_073_741_824)
        #expect((1...100).contains(snap.usedPercent))
        #expect((snap.activeBytes + snap.wiredBytes + snap.compressedBytes + snap.inactiveCacheBytes + snap.freeBytes) > 0)
    }

    @Test("HiddenDataScanner sorts directory children largest-first and flags dotfiles")
    func hiddenDataChildrenSorting() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("acpro_dir_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        try Data(repeating: 1, count: 10_000).write(to: dir.appendingPathComponent("small.bin"))
        try Data(repeating: 2, count: 200_000).write(to: dir.appendingPathComponent(".hidden_big"))
        try Data(repeating: 3, count: 60_000).write(to: dir.appendingPathComponent("mid.bin"))

        let items = HiddenDataScanner.scanDirectoryChildren(at: dir, includeHidden: true)
        #expect(items.count == 3)
        #expect(items[0].name == ".hidden_big")
        #expect(items[0].isHidden == true)
        #expect(items[0].sizeBytes >= items[1].sizeBytes)
        #expect(items[1].sizeBytes >= items[2].sizeBytes)
        let pctSum = items.reduce(0.0) { $0 + $1.percentOfParent }
        #expect(pctSum > 99.0 && pctSum < 101.0)
    }

    @Test("AppSettings v2 fields round-trip")
    func appSettingsV2FieldsRoundTrip() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("acpro_s2_\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let s = AppSettings(unusedAppDaysThreshold: 60, duplicateKeepRule: .shortestPath)
        AppSettingsStore.save(s, to: tmp)
        let loaded = AppSettingsStore.load(from: tmp)
        #expect(loaded.unusedAppDaysThreshold == 60)
        #expect(loaded.duplicateKeepRule == .shortestPath)
    }

    @Test("PrivilegedDeleteProgress Codable round-trip & FinderHiddenFilesHelper check")
    func privilegedDeleteProgressAndFinderHelper() throws {
        let p = PrivilegedDeleteProgress(
            currentIndex: 2,
            totalCount: 5,
            currentItemName: "Example.app",
            phase: "Уничтожение 2/5...",
            completedBytes: 1_234_567,
            totalBytes: 5_000_000,
            fraction: 0.4
        )
        let encoded = try JSONEncoder().encode(p)
        let decoded = try JSONDecoder().decode(PrivilegedDeleteProgress.self, from: encoded)
        #expect(decoded == p)

        // Ensure helper completes immediately without hanging.
        _ = FinderHiddenFilesHelper.isShowingHiddenFiles()
    }

    @Test("RUFormat ageTag avoids awkward 0 days wording")
    func ageTagPolish() {
        #expect(RUFormat.ageTag(0) == "Сегодня")
        #expect(RUFormat.ageTag(1) == "Вчера")
        #expect(RUFormat.ageTag(5) == "На диске 5 дней")
        #expect(RUFormat.ageTag(21) == "На диске 21 день")
    }

    @Test("DirectorySizeCache caches and invalidates cleanly")
    func directorySizeCacheTest() {
        // Its own instance: other tests measure folders through the shared one in parallel.
        let cache = DirectorySizeCache()
        cache.beginSession()
        defer { cache.endSession() }

        let key = "/tmp/acpro_cache_probe"
        #expect(cache.get(key) == nil)
        cache.set(key, value: 42_000)
        #expect(cache.get(key) == 42_000)
        cache.invalidate(path: key)
        #expect(cache.get(key) == nil)
    }

    @Test("ScanCacheStore saves and loads snapshot and history")
    func scanCacheStoreRoundTrip() {
        let tmpSnap = FileManager.default.temporaryDirectory.appendingPathComponent("acpro_snap_\(UUID().uuidString).json")
        let tmpHist = FileManager.default.temporaryDirectory.appendingPathComponent("acpro_hist_\(UUID().uuidString).json")
        defer {
            try? FileManager.default.removeItem(at: tmpSnap)
            try? FileManager.default.removeItem(at: tmpHist)
        }

        let snap = SavedScanSnapshot(
            durationSeconds: 3.4,
            apps: [],
            clutter: [
                ClutterItem(
                    title: "test-cache",
                    subtitle: "~/Library/Caches",
                    url: URL(fileURLWithPath: "/tmp/test-cache"),
                    section: .cachesAndDev,
                    sizeBytes: 123_456,
                    ageDays: 10,
                    unusedDays: nil,
                    category: .recommended,
                    verdictReason: "test",
                    tags: [],
                    isProtected: false,
                    isSelected: false
                )
            ],
            steamAudit: SteamAuditResult(steamRootURL: nil, accounts: [], games: [], internalCleanableFolders: []),
            hiddenHeavyItems: [],
            trashBytes: 999
        )
        ScanCacheStore.save(snap, to: tmpSnap)
        let loaded = ScanCacheStore.load(from: tmpSnap)
        #expect(loaded != nil)
        #expect(loaded?.clutter.count == 1)
        #expect(loaded?.trashBytes == 999)
        #expect(loaded?.durationSeconds == 3.4)

        ScanCacheStore.appendScanHistory(
            ScanHistoryRecord(durationSeconds: 3.4, appsCount: 50, clutterCount: 1, reclaimableBytes: 123_456, freeDiskBytes: 250_000_000_000),
            to: tmpHist
        )
        let hist = ScanCacheStore.loadScanHistory(from: tmpHist)
        #expect(hist.count == 1)
        #expect(hist[0].appsCount == 50)
    }

    @Test("CleanupService detects managed sandbox containers and shreds temp files locally")
    func managedSandboxContainerAndLocalShred() throws {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let fakeContainer = home.appendingPathComponent("Library/Containers/com.example.fake.test")
        let fakeGroup = home.appendingPathComponent("Library/Group Containers/TEAMID.group.com.example.fake")
        #expect(CleanupService.isManagedSandboxContainer(fakeContainer))
        #expect(CleanupService.isManagedSandboxContainer(fakeGroup))

        let nestedInContainer = fakeContainer.appendingPathComponent("Data/Library/Caches")
        #expect(!CleanupService.isManagedSandboxContainer(nestedInContainer))

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("acpro_meta_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        #expect(!CleanupService.isManagedSandboxContainer(tmpDir))

        let metaFile = tmpDir.appendingPathComponent(".com.apple.containermanagerd.metadata.plist")
        try Data("plist".utf8).write(to: metaFile)
        #expect(CleanupService.isManagedSandboxContainer(tmpDir))

        let tmpFile = FileManager.default.temporaryDirectory.appendingPathComponent("acpro_shred_\(UUID().uuidString).txt")
        try Data("shred-me".utf8).write(to: tmpFile)
        defer { try? FileManager.default.removeItem(at: tmpFile) }

        let blocked = CleanupService.shredLocally(
            items: [(url: tmpFile, sizeBytes: 8, isProtected: true)],
            quitRunning: false
        )
        #expect(blocked.movedURLs.isEmpty)
        #expect(blocked.failed.count == 1)
        #expect(FileManager.default.fileExists(atPath: tmpFile.path))

        let ok = CleanupService.shredLocally(
            items: [(url: tmpFile, sizeBytes: 8, isProtected: false)],
            quitRunning: false
        )
        #expect(ok.movedURLs.count == 1)
        #expect(ok.needsElevation.isEmpty)
        #expect(ok.failed.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: tmpFile.path))
    }

    @Test("HiddenDataScanner parses IndexedDB domains and classifies internal app data safely")
    func internalAppDataAuditAndClassification() throws {
        #expect(HiddenDataScanner.parseIndexedDBDomain(folderName: "https_flow.google.com_0.indexeddb.blob") == "flow.google.com")
        #expect(HiddenDataScanner.parseIndexedDBDomain(folderName: "https_web.whatsapp.com_0.indexeddb.leveldb") == "web.whatsapp.com")
        #expect(HiddenDataScanner.parseIndexedDBDomain(folderName: "chrome-extension_gjjabgpgjpampikjhjpfhneeoapjbjaf_0.indexeddb.blob") == "Расширение (gjjabgpgjpam…)")

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("acpro_audit_\(UUID().uuidString)")
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }

        func makeFile(_ rel: String, megabytes: Int) throws {
            let url = root.appendingPathComponent(rel)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let chunk = Data(repeating: 7, count: 1_048_576)
            #expect(fm.createFile(atPath: url.path, contents: nil))
            let fh = try FileHandle(forWritingTo: url)
            defer { try? fh.close() }
            for _ in 0..<megabytes {
                try fh.write(contentsOf: chunk)
            }
        }

        try makeFile("OptGuideOnDeviceModel/model.bin", megabytes: 6)
        try makeFile("Default/Service Worker/CacheStorage/data.bin", megabytes: 6)
        try makeFile("Default/Service Worker/Database/db.bin", megabytes: 6)
        try makeFile("Default/IndexedDB/https_flow.google.com_0.indexeddb.blob/blob.bin", megabytes: 22)
        try makeFile("Default/History", megabytes: 6)
        try makeFile("saves/world1.dat", megabytes: 2)

        let items = HiddenDataScanner.auditAppDirectory(rootURL: root, appName: "TestChrome", appBundlePath: nil)
        let byRel = Dictionary(uniqueKeysWithValues: items.map { ($0.relativePath, $0) })

        #expect(byRel["OptGuideOnDeviceModel"]?.safety == .safeToDelete)
        #expect(byRel["Default/Service Worker/CacheStorage"]?.safety == .safeToDelete)
        #expect(byRel["Default/Service Worker/Database"]?.safety != .safeToDelete)
        #expect(byRel["Default/IndexedDB/https_flow.google.com_0.indexeddb.blob"]?.safety == .reviewHeavy)
        #expect(byRel["Default/IndexedDB/https_flow.google.com_0.indexeddb.blob"]?.title.contains("flow.google.com") == true)
        #expect(byRel["Default/History"]?.safety == .essentialKeep)
        #expect(byRel["saves"]?.safety == .essentialKeep)
    }

    @Test("SavedScanSnapshot decodes legacy JSON without appInternalAudits")
    func savedScanSnapshotBackwardsCompatibleDecode() throws {
        let legacyJSON = """
        {
            "savedAt": "2026-12-22T20:00:00Z",
            "durationSeconds": 4.2,
            "apps": [],
            "clutter": [],
            "steamAudit": {
                "accounts": [],
                "games": [],
                "internalCleanableFolders": []
            },
            "hiddenHeavyItems": [],
            "trashBytes": 1234
        }
        """
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let snap = try dec.decode(SavedScanSnapshot.self, from: Data(legacyJSON.utf8))
        #expect(snap.appInternalAudits.isEmpty)
        #expect(snap.localGames.isEmpty)
        #expect(snap.trashBytes == 1234)
        #expect(snap.durationSeconds == 4.2)
    }

    @Test("HiddenDataScanner.scanLocalGames finds ~/Games and app-matched home folders")
    func localGamesScannerFindsGamesAndSkipsStandardFolders() throws {
        let fm = FileManager.default
        let fakeHome = fm.temporaryDirectory.appendingPathComponent("acp-games-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: fakeHome) }

        func writeMB(_ url: URL, mb: Int) throws {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let chunk = Data(repeating: 0x5A, count: 1_048_576)
            fm.createFile(atPath: url.path, contents: nil)
            let fh = try FileHandle(forWritingTo: url)
            defer { try? fh.close() }
            for _ in 0..<mb { try fh.write(contentsOf: chunk) }
        }

        let myGame = fakeHome.appendingPathComponent("Games/MyGame/data.bin")
        let generalsData = fakeHome.appendingPathComponent("GeneralsX/data.big")
        let ignoredDoc = fakeHome.appendingPathComponent("Documents/IgnoreMe/notes.bin")
        try writeMB(myGame, mb: 21)
        try writeMB(generalsData, mb: 51)
        try writeMB(ignoredDoc, mb: 51)

        let fakeApp = InstalledAppItem(
            name: "GeneralsX",
            bundleID: "com.generalsx.generalsx",
            version: "1.0",
            url: fakeHome.appendingPathComponent("Applications/GeneralsX.app"),
            architecture: .appleSilicon,
            isSystemApp: false,
            isRunning: false,
            isProtected: false,
            isInDownloads: false,
            appBundleBytes: 10_000_000,
            supportDataBytes: 0,
            cacheBytes: 0,
            totalBytes: 10_000_000,
            lastUsedDate: nil,
            dateAdded: nil,
            useCount: nil,
            unusedDays: nil,
            ageDays: nil,
            category: .keep,
            verdictReason: "",
            tags: [],
            relatedFiles: []
        )

        let found = HiddenDataScanner.scanLocalGames(installedApps: [fakeApp], homeDirectory: fakeHome.path)
        let names = Set(found.map(\.name))
        #expect(names.contains("MyGame"))
        #expect(names.contains("GeneralsX"))
        #expect(!names.contains("IgnoreMe"))
        #expect(!names.contains("Documents"))
    }

    @Test("HiddenDataScanner.scanSteam detects orphan game folders without .acf manifest")
    func steamScannerDetectsOrphanCommonFolder() throws {
        let fm = FileManager.default
        let fakeSteam = fm.temporaryDirectory.appendingPathComponent("acp-steam-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: fakeSteam) }

        let orphanDir = fakeSteam.appendingPathComponent("steamapps/common/OrphanGame")
        try fm.createDirectory(at: orphanDir, withIntermediateDirectories: true)
        let chunk = Data(repeating: 0x33, count: 1_048_576)
        let dataFile = orphanDir.appendingPathComponent("pak.bin")
        fm.createFile(atPath: dataFile.path, contents: nil)
        let fh = try FileHandle(forWritingTo: dataFile)
        for _ in 0..<51 { try fh.write(contentsOf: chunk) }
        try fh.close()

        let audit = HiddenDataScanner.scanSteam(customRoot: fakeSteam)
        #expect(audit.games.count == 1)
        let game = try #require(audit.games.first)
        #expect(game.name == "OrphanGame")
        #expect(game.appID == "orphan-OrphanGame")
        #expect(game.removalURLs.count == 1)
    }

    @Test("HiddenDataScanner classifies Telegram and WhatsApp messenger media folders")
    func messengerCacheClassification() {
        let tg = HiddenDataScanner.classifyInternalEntry(
            name: "media",
            parentName: "postbox",
            appName: "Telegram",
            sizeBytes: 120_000_000
        )
        #expect(tg?.safety == .safeToDelete)
        #expect(tg?.title == "Медиа-кэш Telegram")

        let tgDesktop = HiddenDataScanner.classifyInternalEntry(
            name: "media_cache",
            parentName: "user_data",
            appName: "Telegram Desktop",
            sizeBytes: 80_000_000
        )
        #expect(tgDesktop?.safety == .safeToDelete)

        let wa = HiddenDataScanner.classifyInternalEntry(
            name: "Media",
            parentName: "Message",
            appName: "WhatsApp",
            sizeBytes: 250_000_000
        )
        #expect(wa?.safety == .reviewHeavy)
        #expect(wa?.title == "Медиафайлы WhatsApp")
    }

    @Test("AppSettings v3.1 fields round-trip and decode legacy JSON cleanly")
    func appSettingsV31BackwardsCompatibility() throws {
        let legacyJSON = Data("""
        {
            "smartDeleteEnabled": false,
            "protectRunningApps": true,
            "showProtectedApps": true,
            "playSounds": false,
            "unusedAppDaysThreshold": 60
        }
        """.utf8)
        let decodedLegacy = try JSONDecoder().decode(AppSettings.self, from: legacyJSON)
        #expect(!decodedLegacy.smartDeleteEnabled)
        #expect(decodedLegacy.smartWatchEnabled)
        #expect(decodedLegacy.autoRescanWhenStale)

        let custom = AppSettings(smartWatchEnabled: false, autoRescanWhenStale: false)
        let redecoded = try JSONDecoder().decode(AppSettings.self, from: try JSONEncoder().encode(custom))
        #expect(!redecoded.smartWatchEnabled)
        #expect(!redecoded.autoRescanWhenStale)
    }

    @Test("MagSafe LED key ACLC is readable", .enabled(if: Hardware.hasMagSafeLED))
    func magsafeLEDKeyIsReadable() {
        let state = SMCController.readChargingState()
        #expect(state.openError == nil)
        #expect(state.keys.contains { $0.key == "ACLC" && $0.exists })
    }

    @Test("MagSafe LED byte round-trip and limiter engine LED/sleep decisions")
    func magsafeLEDAndSleepDecisions() {
        #expect(MagSafeLEDMode(smcByte: 0x00) == .auto)
        #expect(MagSafeLEDMode(smcByte: 0x01) == .off)
        #expect(MagSafeLEDMode(smcByte: 0x03) == .green)
        #expect(MagSafeLEDMode(smcByte: 0x04) == .amber)
        #expect(MagSafeLEDMode.green.smcByte == 0x03)
        #expect(MagSafeLEDMode.auto.smcByte == 0x00)

        let cfg = BatteryLimitConfig(
            enabled: true,
            limitPercent: 80,
            hysteresisPercent: 3,
            topUpOnce: false,
            allowDischargeToLimit: false,
            keepLimitDuringSleep: true,
            magsafeGreenLedWhenPaused: true,
            keepLimitOnShutdown: true,
            preventSleepUntilLimit: true
        )

        let at80 = BatteryLimiterEngine.evaluate(config: cfg, snapshot: makeSnapshot(capacity: 80, external: true), smcState: makeSMC(inhibited: false))
        #expect(at80.shouldInhibitCharging)
        #expect(at80.desiredMagSafeLED == .green)
        #expect(!at80.shouldPreventIdleSleep)

        let at60 = BatteryLimiterEngine.evaluate(config: cfg, snapshot: makeSnapshot(capacity: 60, external: true), smcState: makeSMC(inhibited: false))
        #expect(!at60.shouldInhibitCharging)
        #expect(at60.desiredMagSafeLED == .auto)
        #expect(at60.shouldPreventIdleSleep)

        let cfgDischarge = BatteryLimitConfig(
            enabled: true,
            limitPercent: 80,
            allowDischargeToLimit: true,
            magsafeGreenLedWhenPaused: true
        )
        let at85 = BatteryLimiterEngine.evaluate(config: cfgDischarge, snapshot: makeSnapshot(capacity: 85, external: true), smcState: makeSMC(inhibited: true))
        #expect(at85.shouldInhibitAdapter)
        #expect(at85.desiredMagSafeLED == .auto)

        let cfgTop = BatteryLimitConfig(enabled: true, limitPercent: 80, topUpOnce: true, magsafeGreenLedWhenPaused: true)
        let top = BatteryLimiterEngine.evaluate(config: cfgTop, snapshot: makeSnapshot(capacity: 82, external: true), smcState: makeSMC(inhibited: true))
        #expect(top.desiredMagSafeLED == .auto)
    }

    @Test("Legacy BatteryLimitConfig and BatteryDaemonStatus JSON decode cleanly")
    func legacyBatteryModelsDecode() throws {
        let legacyConfigJSON = """
        {
            "enabled": true,
            "limitPercent": 80,
            "hysteresisPercent": 3,
            "topUpOnce": false,
            "allowDischargeToLimit": true,
            "keepLimitDuringSleep": true
        }
        """
        let cfg = try JSONDecoder().decode(BatteryLimitConfig.self, from: Data(legacyConfigJSON.utf8))
        #expect(cfg.magsafeGreenLedWhenPaused == true)
        #expect(cfg.keepLimitOnShutdown == true)
        #expect(cfg.preventSleepUntilLimit == false)

        let legacyStatusJSON = """
        {
            "daemonRunning": true,
            "daemonPID": 522,
            "updatedAt": "2026-12-22T23:21:46Z",
            "activeConfig": \(legacyConfigJSON),
            "smcState": {
                "keys": [],
                "chargingInhibited": true,
                "adapterInhibited": false,
                "supportedMethods": ["CHTE"]
            },
            "lastAction": "OK"
        }
        """
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let status = try dec.decode(BatteryDaemonStatus.self, from: Data(legacyStatusJSON.utf8))
        #expect(status.daemonVersion == nil)
        #expect(status.smcState.magsafeLEDMode == .unknown)
        #expect(status.smcState.supportsMagSafeLED == false)
    }
}
