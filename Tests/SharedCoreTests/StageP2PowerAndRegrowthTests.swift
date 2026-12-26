import Foundation
import Testing
@testable import SharedCore

@Suite("v4.0 P2 & Ecosystem: Power Comparison, Cache Regrowth Sustainability & SelfUpdateChecker")
struct StageP2PowerAndRegrowthTests {

    private func makePassSamples(
        count: Int,
        durationSeconds: TimeInterval,
        adapterW: Double,
        systemW: Double,
        batteryW: Double,
        externalConnected: Bool = true,
        adapterInhibited: Bool = false,
        isMeasured: Bool = true
    ) -> [PowerSample] {
        let start = Date(timeIntervalSince1970: 1_750_000_000)
        let step = count > 1 ? durationSeconds / Double(count - 1) : 0
        return (0..<count).map { idx in
            let jitter = Double((idx % 3) - 1) * 0.2
            return PowerSample(
                timestamp: start.addingTimeInterval(Double(idx) * step),
                adapterWatts: adapterW + jitter,
                systemWatts: systemW + jitter,
                batteryWatts: batteryW,
                negotiatedAdapterWatts: Int(adapterW.rounded()),
                externalConnected: externalConnected,
                adapterInhibited: adapterInhibited,
                chargingInhibited: false,
                isMeasured: isMeasured
            )
        }
    }

    @Test("PowerComparison rejects passes shorter than 45s or fewer than 20 samples")
    func powerComparisonGuardsInsufficientData() {
        let shortA = PowerComparisonAnalyzer.summarize(
            label: "Источник A",
            samples: makePassSamples(count: 15, durationSeconds: 20, adapterW: 60, systemW: 30, batteryW: 30)
        )
        let validB = PowerComparisonAnalyzer.summarize(
            label: "Источник B",
            samples: makePassSamples(count: 60, durationSeconds: 60, adapterW: 96, systemW: 30, batteryW: 66)
        )
        #expect(!shortA.isValid)
        #expect(validB.isValid)
        let report = PowerComparisonAnalyzer.compare(passA: shortA, passB: validB)
        #expect(report.kind == .insufficientData)
    }

    @Test("PowerComparison flags workload mismatch (> max(3 W, 15%)) honestly instead of blaming adapter")
    func powerComparisonDetectsLoadMismatch() {
        let passA = PowerComparisonAnalyzer.summarize(
            label: "MagSafe",
            samples: makePassSamples(count: 60, durationSeconds: 60, adapterW: 40, systemW: 15, batteryW: 25)
        )
        let passB = PowerComparisonAnalyzer.summarize(
            label: "USB-C",
            samples: makePassSamples(count: 60, durationSeconds: 60, adapterW: 60, systemW: 45, batteryW: 15)
        )
        let report = PowerComparisonAnalyzer.compare(passA: passA, passB: passB)
        #expect(report.kind == .loadMismatch)
        #expect(report.loadDeltaWatts > 25)
    }

    @Test("PowerComparison distinguishes Auto-Discharge (CHIE/CH0I) from an underpowered adapter")
    func powerComparisonDistinguishesAutoDischarge() {
        let passA = PowerComparisonAnalyzer.summarize(
            label: "MagSafe",
            samples: makePassSamples(count: 60, durationSeconds: 60, adapterW: 0, systemW: 25, batteryW: -25, adapterInhibited: true)
        )
        let passB = PowerComparisonAnalyzer.summarize(
            label: "USB-C",
            samples: makePassSamples(count: 60, durationSeconds: 60, adapterW: 45, systemW: 25, batteryW: 20, adapterInhibited: false)
        )
        let report = PowerComparisonAnalyzer.compare(passA: passA, passB: passB)
        #expect(report.kind == .autoDischargeActive)
    }

    @Test("PowerComparison identifies underpowered adapter when battery drains on AC at matched load")
    func powerComparisonDetectsUnderpoweredAdapter() {
        let weak = PowerComparisonAnalyzer.summarize(
            label: "Монитор 30W",
            samples: makePassSamples(count: 60, durationSeconds: 60, adapterW: 28, systemW: 42, batteryW: -14)
        )
        let strong = PowerComparisonAnalyzer.summarize(
            label: "MagSafe 96W",
            samples: makePassSamples(count: 60, durationSeconds: 60, adapterW: 72, systemW: 43, batteryW: 29)
        )
        let report = PowerComparisonAnalyzer.compare(passA: weak, passB: strong)
        #expect(report.kind == .underpoweredAdapter)
        #expect(report.headline.contains("Монитор 30W"))
    }

    @Test("RegrowthTracker hides 0-1 episodes, shows observed range for 2-4, and weights within tier for >=5 without promoting personal data")
    func regrowthBandsAndIntraTierOrdering() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("regrowth-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        let keyData = Data(repeating: 0x42, count: 32)
        let volatileCache = "/Users/alice/Library/Caches/VolatileBuildCache"
        let steadyCache = "/Users/alice/Library/Caches/SteadyOldCache"
        let personalFile = "/Users/alice/Documents/ImportantMovie.mov"

        var archive = RegrowthArchive()
        let baseDate = Date(timeIntervalSince1970: 1_750_000_000)

        // 1 episode -> must remain hidden (.insufficient)
        RegrowthTracker.recordCleanup(pathsAndBytes: [(volatileCache, 10_000_000_000)], at: baseDate, into: &archive, keyData: keyData)
        RegrowthTracker.observeScan(currentSizesByPath: [volatileCache: 9_000_000_000], at: baseDate.addingTimeInterval(6 * 86_400), into: &archive, keyData: keyData)
        #expect(RegrowthTracker.band(forPath: volatileCache, in: archive, keyData: keyData) == .insufficient)

        // 2..4 episodes -> observedRange
        for i in 1...3 {
            let cleanT = baseDate.addingTimeInterval(Double(i * 15) * 86_400)
            RegrowthTracker.recordCleanup(pathsAndBytes: [(volatileCache, 10_000_000_000)], at: cleanT, into: &archive, keyData: keyData)
            let regrown = Int64(7_000_000_000 + i * 500_000_000)
            RegrowthTracker.observeScan(currentSizesByPath: [volatileCache: regrown], at: cleanT.addingTimeInterval(6 * 86_400), into: &archive, keyData: keyData)
        }
        let rangeBand = RegrowthTracker.band(forPath: volatileCache, in: archive, keyData: keyData)
        if case .observedRange(let lo, let hi, let episodes) = rangeBand {
            #expect(episodes == 4)
            #expect(lo >= 0.70 && hi <= 0.91)
        } else {
            Issue.record("Expected .observedRange for 4 episodes, got \(rangeBand)")
        }

        // 5th episode -> medianEstimate
        let clean5 = baseDate.addingTimeInterval(75 * 86_400)
        RegrowthTracker.recordCleanup(pathsAndBytes: [(volatileCache, 10_000_000_000)], at: clean5, into: &archive, keyData: keyData)
        RegrowthTracker.observeScan(currentSizesByPath: [volatileCache: 9_000_000_000], at: clean5.addingTimeInterval(7 * 86_400), into: &archive, keyData: keyData)
        let medianBand = RegrowthTracker.band(forPath: volatileCache, in: archive, keyData: keyData)
        if case .medianEstimate(let med, let episodes) = medianBand {
            #expect(episodes == 5)
            #expect(med >= 0.80)
        } else {
            Issue.record("Expected .medianEstimate for 5 episodes, got \(medianBand)")
        }

        // Verify persisted JSON contains ZERO raw personal paths
        let storeURL = tmp.appendingPathComponent("regrowth.json")
        RegrowthStore.save(archive, to: storeURL)
        let rawJSON = try String(contentsOf: storeURL, encoding: .utf8)
        #expect(!rawJSON.contains("alice"))
        #expect(!rawJSON.contains("VolatileBuildCache"))

        // Verify intra-tier ordering: volatile 10 GB cache (retains ~15%) drops below steady 4 GB cache (retains 100%)
        // while Tier 2 personal file stays strictly last!
        let cVolatile = CleanupPlanCandidate(
            url: URL(fileURLWithPath: volatileCache), title: "Volatile", subtitle: "",
            sizeBytes: 10_000_000_000, tier: .regeneratesAutomatically,
            provenance: .proven("cache"), riskCategory: .cacheOrLog, isAutoSelected: true, reason: ""
        )
        let cSteady = CleanupPlanCandidate(
            url: URL(fileURLWithPath: steadyCache), title: "Steady", subtitle: "",
            sizeBytes: 4_000_000_000, tier: .regeneratesAutomatically,
            provenance: .proven("cache"), riskCategory: .cacheOrLog, isAutoSelected: true, reason: ""
        )
        let cPersonal = CleanupPlanCandidate(
            url: URL(fileURLWithPath: personalFile), title: "Personal", subtitle: "",
            sizeBytes: 50_000_000_000, tier: .manualPersonalData,
            provenance: .proven("file"), riskCategory: .userFile, isAutoSelected: false, reason: ""
        )

        let weekOrdered = RegrowthTracker.orderedWithinTiers([cVolatile, cSteady, cPersonal], mode: .keepForWeek, archive: archive, keyData: keyData)
        #expect(weekOrdered[0].title == "Steady")
        #expect(weekOrdered[1].title == "Volatile")
        #expect(weekOrdered[2].title == "Personal")
        #expect(weekOrdered[2].isAutoSelected == false)
    }

    @Test("SelfUpdateChecker compares semantic versions and rejects non-official or HTTP release URLs")
    func selfUpdateCheckerParsingAndSecurity() {
        #expect(SemanticVersion("v4.1.0")! > SemanticVersion("4.0.0")!)
        #expect(SemanticVersion("4.0.0")! == SemanticVersion("v4.0.0-beta.1")!)

        let newerJSON = """
        {"tag_name":"v4.1.0","html_url":"https://github.com/Yeeen0/MyAppCleanerPro/releases/tag/v4.1.0","published_at":"2026-12-28T10:00:00Z","body":"Release notes"}
        """.data(using: .utf8)!
        let resNew = SelfUpdateChecker.parseGitHubRelease(data: newerJSON, currentVersion: "4.0.0")
        if case .updateAvailable(let info) = resNew {
            #expect(info.version.string == "4.1.0")
            #expect(info.htmlURL.host == "github.com")
        } else {
            Issue.record("Expected updateAvailable, got \(resNew)")
        }

        let sameJSON = """
        {"tag_name":"v4.0.0","html_url":"https://github.com/Yeeen0/MyAppCleanerPro/releases/tag/v4.0.0"}
        """.data(using: .utf8)!
        #expect(SelfUpdateChecker.parseGitHubRelease(data: sameJSON, currentVersion: "4.0.0") == .upToDate(current: "4.0.0"))

        let spoofedJSON = """
        {"tag_name":"v9.9.9","html_url":"https://evil.example.com/MyAppCleanerPro/releases/tag/v9.9.9"}
        """.data(using: .utf8)!
        if case .failed = SelfUpdateChecker.parseGitHubRelease(data: spoofedJSON, currentVersion: "4.0.0") {
            // Expected rejection
        } else {
            Issue.record("Spoofed release host MUST be rejected")
        }
    }
}
