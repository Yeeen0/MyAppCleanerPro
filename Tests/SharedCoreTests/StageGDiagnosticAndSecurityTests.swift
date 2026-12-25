import Foundation
import Testing
@testable import SharedCore

@Suite("Stage G: Privacy-first allowlist DiagnosticReport & sentinel privacy tests")
struct StageGDiagnosticAndSecurityTests {

    @Test("Sentinel privacy test: username, home path, serial, UUID, hostname, filenames and app names can NEVER appear in DiagnosticReport")
    func sentinelPrivacyInvariants() {
        let sentinels = [
            "SENTINEL_USER_99",
            "/Users/SENTINEL_USER_99/PrivateDocs",
            "C02SENTINELSERIAL99",
            "11111111-2222-3333-4444-SENTINELUUID",
            "sentinel-macbook-pro.local",
            "TaxReturn2026_SENTINEL.pdf",
            "SecretCompanyApp_SENTINEL.app"
        ]

        // Attempt to smuggle sentinel strings through raw error messages, version fields, hardwareModel, and SMC keys.
        let hostileRawErrors = sentinels.map { "Permission denied reading \($0) (EACCES)" }
        let codes = hostileRawErrors.map { DiagnosticErrorCode.classify(rawError: $0) }

        let hostileSMCKeys: [SMCKeySnapshot] = [
            SMCKeySnapshot(key: "CHTE", exists: true, dataType: "ui32", dataSize: 4, attributesHex: "0xd4", valueHex: "DE AD BE EF", isWritable: true, rawBytes: [0xDE, 0xAD, 0xBE, 0xEF], kernReturn: 0, smcResult: 0),
            SMCKeySnapshot(key: "SENTINEL_USER_99", exists: true, dataType: "ch8*", dataSize: 8, attributesHex: "0x80", valueHex: "01 02", isWritable: false, rawBytes: [1, 2], kernReturn: 0, smcResult: 0)
        ]
        let probes = hostileSMCKeys.compactMap { DiagnosticSMCKeySummary.from(keyInfo: $0) }

        let report = DiagnosticReport(
            appVersion: "3.1.2-SENTINEL_USER_99",
            daemonProtocolVersion: "2-C02SENTINELSERIAL99",
            osVersion: "15.6.0-sentinel-macbook-pro.local",
            osBuild: "24G84/Users/SENTINEL_USER_99",
            architecture: "arm64",
            hardwareModel: "/Users/SENTINEL_USER_99/SecretCompanyApp_SENTINEL.app",
            includeHardwareModel: true,
            fullDiskAccess: true,
            finderExtensionStatus: .enabled,
            loginItemStatus: .enabled,
            daemon: DiagnosticDaemonSummary(installed: true, running: true, protocolVersion: "2-SENTINELUUID"),
            scanDurationSeconds: 7.4,
            errorCodes: codes,
            smcKeyProbes: probes
        )

        let json = report.toJSONString()
        let md = report.toMarkdown()

        for sentinel in sentinels {
            #expect(!json.contains(sentinel), "Sentinel leaked into JSON: \(sentinel)")
            #expect(!md.contains(sentinel), "Sentinel leaked into Markdown: \(sentinel)")
        }

        // Raw SMC byte payload must NEVER leak into JSON or Markdown
        #expect(!json.contains("DE AD BE EF"))
        #expect(!md.contains("DE AD BE EF"))
        #expect(!json.contains("222"))

        // Allowlisted fields are preserved cleanly
        #expect(report.hardwareModel == nil) // hostile path rejected by sanitizeHardwareModel
        #expect(report.smcKeyProbes.count == 1)
        #expect(report.smcKeyProbes[0].key == "CHTE")
        #expect(report.smcKeyProbes[0].readable)
        #expect(report.smcKeyProbes[0].typeValid)
        #expect(report.scanDurationBucket == .s5to15)
        #expect(report.errorCodes == [.permissionDenied])
    }

    @Test("DiagnosticReport respects hardwareModel opt-out and generates valid GitHub Issue URLs")
    func optOutAndGitHubURLs() throws {
        let withModel = DiagnosticReport(
            osVersion: "15.6.0",
            osBuild: "24G84",
            hardwareModel: "MacBookPro18,1",
            includeHardwareModel: true,
            fullDiskAccess: false,
            finderExtensionStatus: .disabled,
            loginItemStatus: .notRegistered,
            daemon: DiagnosticDaemonSummary(installed: true, running: true, protocolVersion: "2"),
            scanDurationSeconds: 18.2,
            errorCodes: [],
            smcKeyProbes: []
        )
        #expect(withModel.hardwareModel == "MacBookPro18,1")
        #expect(withModel.scanDurationBucket == .s15to30)

        let withoutModel = DiagnosticReport(
            osVersion: "15.6.0",
            osBuild: "24G84",
            hardwareModel: "MacBookPro18,1",
            includeHardwareModel: false,
            fullDiskAccess: false,
            finderExtensionStatus: .disabled,
            loginItemStatus: .notRegistered,
            daemon: DiagnosticDaemonSummary(installed: true, running: true, protocolVersion: "2"),
            scanDurationSeconds: nil,
            errorCodes: [],
            smcKeyProbes: []
        )
        #expect(withoutModel.hardwareModel == nil)
        #expect(!withoutModel.toJSONString().contains("MacBookPro18,1"))
        #expect(withoutModel.scanDurationBucket == .notRun)

        let bugURL = try #require(DiagnosticReport.gitHubIssueURL(template: .bugReport))
        let smcURL = try #require(DiagnosticReport.gitHubIssueURL(template: .smcHardwareReport))
        #expect(bugURL.absoluteString == "https://github.com/Yeeen0/MyAppCleanerPro/issues/new?template=bug_report.yml")
        #expect(smcURL.absoluteString == "https://github.com/Yeeen0/MyAppCleanerPro/issues/new?template=smc_hardware_report.yml")
    }

    @Test("SunburstLayoutMemo caches segments across hover redraws and ISO-8601 daemon status decodes cleanly")
    func sunburstMemoAndISO8601StatusDecode() throws {
        let nodes = [
            DiskTreeNode(url: URL(fileURLWithPath: "/r/A"), name: "A", allocatedBytes: 700, logicalBytes: 700, isDirectory: true, isHidden: false, isHardProtected: false),
            DiskTreeNode(url: URL(fileURLWithPath: "/r/B"), name: "B", allocatedBytes: 300, logicalBytes: 300, isDirectory: false, isHidden: false, isHardProtected: false)
        ]
        let memo = SunburstLayoutMemo()
        let first = memo.segments(version: 1, filterKey: "", nodes: nodes)
        let second = memo.segments(version: 1, filterKey: "", nodes: nodes)
        #expect(memo.computeCount == 1)
        #expect(first == second)

        // Verify ISO-8601 encoded BatteryDaemonStatus (as written by macguard-smc) decodes cleanly
        let sample = BatteryDaemonStatus(
            daemonRunning: true,
            daemonPID: 1234,
            updatedAt: Date(timeIntervalSince1970: 1_750_000_000),
            activeConfig: .default,
            smcState: SMCChargingState(keys: [], chargingInhibited: false, adapterInhibited: false, supportedMethods: []),
            lastAction: "OK",
            lastError: nil,
            ledError: nil,
            daemonVersion: AppVersion.current,
            daemonProtocolVersion: AppVersion.daemonProtocolVersion,
            heatPauseActive: false
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(sample)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(BatteryDaemonStatus.self, from: data)
        #expect(decoded.daemonRunning)
        #expect(decoded.daemonProtocolVersion == AppVersion.daemonProtocolVersion)
    }
}
