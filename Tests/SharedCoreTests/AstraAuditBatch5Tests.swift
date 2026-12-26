import Foundation
import Testing
@testable import SharedCore

@Suite("Astra Audit Batch 5: Consent Revocation (#19), 30-day Replay (#26), Regrowth (#27) & PowerComparison (#28)")
struct AstraAuditBatch5Tests {

    @Test("#19 Consent revocation mid-scan rejects stale writer, removes key + archives, and preserves Undo byte-for-byte")
    func consentRevocationRaceRejectsStaleWriter() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("acpro-b5-consent-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let archiveURL = dir.appendingPathComponent("storage-timeline.json")
        let regrowthURL = dir.appendingPathComponent("regrowth-history.json")
        let keyURL = dir.appendingPathComponent("timeline.key")
        let undoURL = dir.appendingPathComponent("undo-journal.json")

        let undoSentinel = Data("{\"undo\":\"must-stay-intact\"}".utf8)
        try undoSentinel.write(to: undoURL)

        let coord = PrivacyHistoryCoordinator(
            consentEnabled: true,
            archiveURL: archiveURL,
            regrowthURL: regrowthURL,
            keyURL: keyURL
        )

        // Capture epoch while Replay is ON
        let startEpoch = coord.currentState().epoch
        let sizeIndex = ScanSizeIndex(date: Date(), sizes: ["/Users/alice/Library/Caches/TestCache": 100_000_000])

        // Simulate user toggling Replay OFF right before the in-flight scan commits!
        // Note: onBeforeCommit runs inside serialQueue; bump consent via a separate thread calling setConsentEnabled(false)
        // or test directly with pre-commit revocation. To avoid deadlock on serialQueue, revoke consent BEFORE commit finishes
        // AND test clearHistory while keeping consent ON.
        let enteredCommit = DispatchSemaphore(value: 0)
        let allowResume = DispatchSemaphore(value: 0)

        let bgDone = DispatchSemaphore(value: 0)
        final class ResultBox: @unchecked Sendable { var committed: Bool = false }
        let box = ResultBox()

        DispatchQueue.global().async {
            let res = coord.commitScan(
                epoch: startEpoch,
                sizeIndex: sizeIndex,
                scopeFDA: true,
                freeBytes: 50_000_000_000,
                observedCacheSizes: ["/Users/alice/Library/Caches/TestCache": 100_000_000]
            ) {
                enteredCommit.signal()
                _ = allowResume.wait(timeout: .now() + 5)
            }
            box.committed = (res != nil)
            bgDone.signal()
        }

        // Wait until writer is paused inside commitScan before key creation / write
        #expect(enteredCommit.wait(timeout: .now() + 5) == .success)

        // User turns Replay OFF concurrently! State lock bumps epoch immediately, then waits for serialQueue drain.
        let offDone = DispatchSemaphore(value: 0)
        final class BoolBox: @unchecked Sendable { var ok = false }
        let offBox = BoolBox()
        DispatchQueue.global().async {
            offBox.ok = coord.setConsentEnabled(false).cleared
            offDone.signal()
        }

        // Brief yield so setConsentEnabled bumps epoch & blocks on serialQueue drain, then let writer resume
        Thread.sleep(forTimeInterval: 0.05)
        allowResume.signal()

        #expect(bgDone.wait(timeout: .now() + 5) == .success)
        #expect(offDone.wait(timeout: .now() + 5) == .success)

        #expect(box.committed == false)
        #expect(offBox.ok == true)
        #expect(!FileManager.default.fileExists(atPath: keyURL.path))
        #expect(!FileManager.default.fileExists(atPath: archiveURL.path))
        #expect(!FileManager.default.fileExists(atPath: regrowthURL.path))
        // Undo journal untouched byte-for-byte!
        #expect(try Data(contentsOf: undoURL) == undoSentinel)
    }

    @Test("#26 StorageTimeline prunes snapshots older than 30 calendar days and enforces volumeAlias + ScanGrowth FDA scope")
    func timeline30DayCalendarPruningAndVolumeScope() {
        let key = Data(repeating: 0x11, count: 32)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let oldDate = now.addingTimeInterval(-45 * 86_400) // 45 days old!
        let recentDate = now.addingTimeInterval(-10 * 86_400)

        let path = "/Users/test/Library/Caches/Heavy"
        let snapOld = StorageTimeline.buildSnapshot(
            from: ScanSizeIndex(date: oldDate, sizes: [path: 1_000_000_000]),
            scopeFDA: true, freeBytes: 100_000_000_000, keyData: key, volumeAlias: "volA"
        )
        let snapRecent = StorageTimeline.buildSnapshot(
            from: ScanSizeIndex(date: recentDate, sizes: [path: 1_500_000_000]),
            scopeFDA: true, freeBytes: 99_000_000_000, keyData: key, volumeAlias: "volA"
        )
        let snapToday = StorageTimeline.buildSnapshot(
            from: ScanSizeIndex(date: now, sizes: [path: 2_000_000_000]),
            scopeFDA: true, freeBytes: 98_000_000_000, keyData: key, volumeAlias: "volA"
        )

        var archive = StorageTimelineArchive(snapshots: [snapOld, snapRecent])
        archive = StorageTimeline.appending(snapToday, to: archive, referenceDate: now)
        // Even with only 3 snapshots total, the 45-day-old snapshot MUST be pruned!
        #expect(archive.snapshots.count == 2)
        #expect(!archive.snapshots.contains { $0.dayKey == snapOld.dayKey })

        // Different volumeAlias blocks comparison honestly
        let cmpDiffVol = StorageTimeline.compare(
            baseline: snapRecent,
            currentSizesByPath: [path: 3_000_000_000],
            currentFDA: true,
            keyData: key,
            currentVolumeAlias: "volB"
        )
        #expect(cmpDiffVol.comparisons.isEmpty)
        #expect(cmpDiffVol.scopeMismatchNote != nil)

        // ScanGrowth.compareWithScope blocks FDA change for "Прошлый скан"
        let prevIdx = ScanSizeIndex(date: recentDate, sizes: [path: 100_000_000], scopeFDA: false, volumeAlias: "volA")
        let currIdx = ScanSizeIndex(date: now, sizes: [path: 900_000_000], scopeFDA: true, volumeAlias: "volA")
        let growthScope = ScanGrowth.compareWithScope(previous: prevIdx, current: currIdx)
        #expect(growthScope.items.isEmpty)
        #expect(growthScope.scopeMismatchNote != nil)
    }

    @Test("#27 RegrowthTracker ignores empty/missing scans (never fabricates 0%), enforces 6-8d window, remainder, Undo invalidation & informational 2-4 tier")
    func regrowthHonestyGuards() {
        let key = Data(repeating: 0x33, count: 32)
        let cachePath = "/Users/test/Library/Caches/com.dev.build"
        let base = Date(timeIntervalSince1970: 1_750_000_000)

        var archive = RegrowthArchive()
        // Record 2 cleanups with remainder = 2 GB, cleaned = 8 GB
        RegrowthTracker.recordCleanup(
            entries: [(cachePath, 8_000_000_000, 2_000_000_000)],
            at: base, scopeFDA: true, volumeAlias: "v1", into: &archive, keyData: key
        )
        RegrowthTracker.recordCleanup(
            entries: [(cachePath, 8_000_000_000, 2_000_000_000)],
            at: base.addingTimeInterval(1 * 86_400), scopeFDA: true, volumeAlias: "v1", into: &archive, keyData: key
        )

        // 1) Empty scan on day 7 MUST NOT record 0% regrowth!
        RegrowthTracker.observeScan(
            currentSizesByPath: [:],
            at: base.addingTimeInterval(7 * 86_400),
            scopeFDA: true, volumeAlias: "v1", into: &archive, keyData: key
        )
        #expect(RegrowthTracker.band(forPath: cachePath, in: archive, keyData: key) == .insufficient)

        // 2) Scan with unrelated path (cachePath missing) MUST NOT record 0% regrowth!
        RegrowthTracker.observeScan(
            currentSizesByPath: ["/Users/test/Library/Caches/Other": 50_000_000],
            at: base.addingTimeInterval(7 * 86_400),
            scopeFDA: true, volumeAlias: "v1", into: &archive, keyData: key
        )
        #expect(RegrowthTracker.band(forPath: cachePath, in: archive, keyData: key) == .insufficient)

        // 3) Day 5 (too early) and Day 9 (too late) do NOT observe the 6-8 day window!
        RegrowthTracker.observeScan(
            currentSizesByPath: [cachePath: 6_000_000_000],
            at: base.addingTimeInterval(5 * 86_400),
            scopeFDA: true, volumeAlias: "v1", into: &archive, keyData: key
        )
        RegrowthTracker.observeScan(
            currentSizesByPath: [cachePath: 6_000_000_000],
            at: base.addingTimeInterval(10 * 86_400),
            scopeFDA: true, volumeAlias: "v1", into: &archive, keyData: key
        )
        #expect(RegrowthTracker.band(forPath: cachePath, in: archive, keyData: key) == .insufficient)

        // 4) Day 7 with explicit observation of 6 GB (remainder 2 GB -> net regrowth 4 GB / 8 GB = 50%!)
        // Resolves ONLY ONE open episode per independent scan!
        RegrowthTracker.observeScan(
            currentSizesByPath: [cachePath: 6_000_000_000],
            at: base.addingTimeInterval(7 * 86_400),
            scopeFDA: true, volumeAlias: "v1", into: &archive, keyData: key
        )
        #expect(RegrowthTracker.band(forPath: cachePath, in: archive, keyData: key) == .insufficient) // only 1 observed so far

        // Second independent scan on day 8 resolves the remaining open episode -> 2 observations (.observedRange, weight == 1.0!)
        RegrowthTracker.observeScan(
            currentSizesByPath: [cachePath: 6_000_000_000],
            at: base.addingTimeInterval(7.5 * 86_400),
            scopeFDA: true, volumeAlias: "v1", into: &archive, keyData: key
        )
        let band2 = RegrowthTracker.band(forPath: cachePath, in: archive, keyData: key)
        if case .observedRange(let lo, let hi, let eps) = band2 {
            #expect(eps == 2)
            #expect(abs(lo - 0.5) < 0.01 && abs(hi - 0.5) < 0.01) // net growth above remainder!
            #expect(band2.sustainabilityWeight == 1.0) // 2-4 episodes informational only!
        } else {
            Issue.record("Expected observedRange(0.5, 0.5, 2), got \(band2)")
        }

        // 5) Undo invalidation removes the episode cleanly
        RegrowthTracker.invalidateForUndo(restoredPaths: [cachePath], at: base.addingTimeInterval(8 * 86_400), into: &archive, keyData: key)
        #expect(RegrowthTracker.band(forPath: cachePath, in: archive, keyData: key) == .insufficient)
    }

    private func makeSamples(
        count: Int = 60,
        duration: TimeInterval = 60,
        adapterW: Double,
        systemW: Double,
        batteryW: Double,
        external: Bool = true,
        adapterInhibited: Bool = false,
        autoDischargeConfigured: Bool? = nil
    ) -> [PowerSample] {
        let start = Date(timeIntervalSince1970: 1_750_000_000)
        let step = duration / Double(max(1, count - 1))
        return (0..<count).map { i in
            PowerSample(
                timestamp: start.addingTimeInterval(Double(i) * step),
                adapterWatts: adapterW,
                systemWatts: systemW,
                batteryWatts: batteryW,
                negotiatedAdapterWatts: external ? 65 : nil,
                externalConnected: external,
                adapterInhibited: adapterInhibited,
                autoDischargeConfigured: autoDischargeConfigured,
                chargingInhibited: false,
                isMeasured: true
            )
        }
    }

    @Test("#28 PowerComparison exact probe matrix: 20 vs 23.4W mismatch, off-AC insufficient, 79% vs 80% <= -2W threshold, -1.1W non-drain, unknown hold")
    func powerComparisonExactAuditMatrix() {
        // Median & IQR sanity [1, 2, 3, 4] -> median 2.5, IQR 1.5
        let stats = PowerMetricSummary.compute([1, 2, 3, 4])
        #expect(stats.median == 2.5)
        #expect(stats.iqr == 1.5)

        // 1) 20 W vs 23.4 W -> minLoad = 20 -> threshold = max(3.0, 3.0) = 3.0 -> delta 3.4 > 3.0 -> loadMismatch!
        let p20 = PowerComparisonAnalyzer.summarize(label: "A", samples: makeSamples(adapterW: 40, systemW: 20.0, batteryW: 20.0))
        let p234 = PowerComparisonAnalyzer.summarize(label: "B", samples: makeSamples(adapterW: 40, systemW: 23.4, batteryW: 16.6))
        #expect(PowerComparisonAnalyzer.compare(passA: p20, passB: p234).kind == .loadMismatch)

        // 2) Two passes OFF AC -> insufficientData (NEVER comparable!)
        let batA = PowerComparisonAnalyzer.summarize(label: "A", samples: makeSamples(adapterW: 0, systemW: 20, batteryW: -20, external: false))
        let batB = PowerComparisonAnalyzer.summarize(label: "B", samples: makeSamples(adapterW: 0, systemW: 20, batteryW: -20, external: false))
        #expect(PowerComparisonAnalyzer.compare(passA: batA, passB: batB).kind == .insufficientData)

        // 3) 79% draining at -4 W vs 80% draining at -2.0 W
        let start = Date(timeIntervalSince1970: 1_750_000_000)
        let samples79: [PowerSample] = (0..<100).map { i in
            PowerSample(
                timestamp: start.addingTimeInterval(Double(i) * 0.6),
                adapterWatts: 30, systemWatts: 34, batteryWatts: i < 79 ? -4.0 : 0.0,
                externalConnected: true, isMeasured: true
            )
        }
        let samples80: [PowerSample] = (0..<100).map { i in
            PowerSample(
                timestamp: start.addingTimeInterval(Double(i) * 0.6),
                adapterWatts: 30, systemWatts: 34, batteryWatts: i < 80 ? -2.0 : 0.0,
                externalConnected: true, isMeasured: true
            )
        }
        let holding = PowerComparisonAnalyzer.summarize(label: "Good", samples: makeSamples(adapterW: 65, systemW: 34, batteryW: 31))
        let pass79 = PowerComparisonAnalyzer.summarize(label: "79%", samples: samples79)
        let pass80 = PowerComparisonAnalyzer.summarize(label: "80%", samples: samples80)
        #expect(pass79.isDrainingOnAC == false)
        #expect(PowerComparisonAnalyzer.compare(passA: pass79, passB: holding).kind == .comparable)
        #expect(pass80.isDrainingOnAC == true)
        #expect(PowerComparisonAnalyzer.compare(passA: pass80, passB: holding).kind == .underpoweredAdapter)

        // 4) Constant -1.1 W on AC -> above -2.0 W threshold -> NOT underpoweredAdapter
        let mildDrain = PowerComparisonAnalyzer.summarize(label: "Mild", samples: makeSamples(adapterW: 30, systemW: 31.1, batteryW: -1.1))
        let strongSame = PowerComparisonAnalyzer.summarize(label: "Strong", samples: makeSamples(adapterW: 65, systemW: 31.1, batteryW: 33.9))
        #expect(mildDrain.isDrainingOnAC == false)
        #expect(PowerComparisonAnalyzer.compare(passA: mildDrain, passB: strongSame).kind == .comparable)

        // 5) adapterInhibited == true with autoDischargeConfigured == false -> insufficientData (NOT autoDischargeActive!)
        let unknownHold = PowerComparisonAnalyzer.summarize(
            label: "Hold",
            samples: makeSamples(adapterW: 0, systemW: 25, batteryW: -25, adapterInhibited: true, autoDischargeConfigured: false)
        )
        let normal = PowerComparisonAnalyzer.summarize(label: "Normal", samples: makeSamples(adapterW: 65, systemW: 25, batteryW: 40))
        #expect(PowerComparisonAnalyzer.compare(passA: unknownHold, passB: normal).kind == .insufficientData)
    }
}
