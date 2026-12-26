import Foundation
import Testing
@testable import SharedCore

@Suite("Astra Audit Batch 6: Audio HAL (#30,#31), URL Queue (#32), SelfUpdate (#33) & Diagnostics (#34,#45)")
struct AstraAuditBatch6Tests {

    @Test("#30 AudioOutputHALSnapshot distinguishes audible, muted, per-channel stereo, fixed-volume DAC (unknown -> silent), and HAL error")
    func audioOutputTriStatePolicy() {
        // Main audible
        let mainOK = AudioOutputHALSnapshot(hasDefaultDevice: true, mainMute: false, mainVolume: 0.5)
        #expect(mainOK.evaluateMuteState() == .audible)
        #expect(mainOK.evaluateMuteState().shouldSuppressPlayback == false)

        // Main muted
        let mainMuted = AudioOutputHALSnapshot(hasDefaultDevice: true, mainMute: true, mainVolume: 0.5)
        #expect(mainMuted.evaluateMuteState() == .muted)
        #expect(mainMuted.evaluateMuteState().shouldSuppressPlayback == true)

        // Channel-only stereo: ONE muted channel is NOT global mute; ALL muted channels IS muted!
        let oneChMuted = AudioOutputHALSnapshot(hasDefaultDevice: true, channelMutes: [true, false], channelVolumes: [0.0, 0.4])
        #expect(oneChMuted.evaluateMuteState() == .audible)

        let allChMuted = AudioOutputHALSnapshot(hasDefaultDevice: true, channelMutes: [true, true])
        #expect(allChMuted.evaluateMuteState() == .muted)

        let allChZeroVol = AudioOutputHALSnapshot(hasDefaultDevice: true, channelVolumes: [0.0, 0.0005])
        #expect(allChZeroVol.evaluateMuteState() == .muted)

        // Fixed-volume USB DAC / HDMI (device present, no mute or volume properties) -> .unknown -> SILENT by default!
        let fixedDAC = AudioOutputHALSnapshot(hasDefaultDevice: true)
        #expect(fixedDAC.evaluateMuteState() == .unknown)
        #expect(fixedDAC.evaluateMuteState().shouldSuppressPlayback == true)

        // HAL read error -> .unknown -> SILENT!
        let halErr = AudioOutputHALSnapshot(hasDefaultDevice: true, mainMute: false, mainVolume: 0.5, hadReadError: true)
        #expect(halErr.evaluateMuteState() == .unknown)
        #expect(halErr.evaluateMuteState().shouldSuppressPlayback == true)
    }

    @Test("#31 CuePolicy links commit->delete strictly by operationID and uses exact CAF durations")
    func cuePolicyExactDurationsAndLinkedCommit() {
        #expect(SoundCueKind.scan.durationSeconds == 0.216)
        #expect(SoundCueKind.collect.durationSeconds == 0.068)
        #expect(SoundCueKind.commit.durationSeconds == 0.112)
        #expect(SoundCueKind.trash.durationSeconds == 0.254)
        #expect(SoundCueKind.delete.durationSeconds == 0.154)
        #expect(SoundCueKind.undo.durationSeconds == 0.268)
        #expect(SoundCueKind.limit.durationSeconds == 0.052)
        #expect(SoundCueKind.lock.durationSeconds == 0.076)

        var policy = CuePolicy()
        let commit1 = SoundCueEvent(kind: .commit, operationID: "plan-A", uptime: 10.000)
        #expect(policy.evaluate(commit1, playSounds: true, soundDetail: .all, outputState: .audible) == .play(.commit, delaySeconds: 0))

        // Unrelated operationID .delete does NOT inherit delay from plan-A's commit
        let unrelatedDelete = SoundCueEvent(kind: .delete, operationID: "plan-B", uptime: 10.040)
        #expect(policy.evaluate(unrelatedDelete, playSounds: true, soundDetail: .all, outputState: .audible) == .play(.delete, delaySeconds: 0))

        // Unknown audio output route drops playback cleanly
        let mutedEv = SoundCueEvent(kind: .trash, operationID: "plan-C", uptime: 12.000)
        #expect(policy.evaluate(mutedEv, playSounds: true, soundDetail: .all, outputState: .unknown) == .drop(reason: "system output muted"))
    }

    @Test("#32 PendingURLRequest freezes command with unique ID and requires confirmation for toggleHiddenFiles")
    func urlConfirmationAndFrozenRequest() {
        let cmd1 = AppURLCommand.parse(URL(string: "appcleanerpro://toggle-hidden")!)
        #expect(cmd1 == .toggleHiddenFiles)
        #expect(cmd1?.requiresConfirmation(allowUnconfirmedBatteryURLs: false) == true)

        let req1 = PendingURLRequest(command: .toggleHiddenFiles)
        let req2 = PendingURLRequest(command: .queueForDeletion(paths: ["/tmp/a"]))
        #expect(req1.id != req2.id)
    }

    @Test("#33 SelfUpdateChecker rejects malformed tags (v5.bad.1) and prefix-spoofed URLs (/releases-extra)")
    func selfUpdateStrictTagAndCanonicalURL() {
        #expect(SemanticVersion("v5.bad.1") == nil)
        #expect(SemanticVersion("5..1") == nil)
        #expect(SemanticVersion("5.1.2.3") == nil)
        #expect(SemanticVersion("5") == nil)
        #expect(SemanticVersion("v4.1.0") != nil)
        #expect(SemanticVersion("4.1") != nil)

        // Malformed tag must fail
        let badTagJSON = #"{"tag_name":"v5.bad.1","html_url":"https://github.com/Yeeen0/MyAppCleanerPro/releases/tag/v5.bad.1"}"#.data(using: .utf8)!
        if case .failed = SelfUpdateChecker.parseGitHubRelease(data: badTagJSON, currentVersion: "4.0.0") {
            // Expected
        } else {
            Issue.record("v5.bad.1 MUST be rejected")
        }

        // Prefix-spoofed URL (/releases-extra) must fail
        let spoofedPrefixJSON = #"{"tag_name":"v4.2.0","html_url":"https://github.com/Yeeen0/MyAppCleanerPro/releases-extra/v4.2.0"}"#.data(using: .utf8)!
        if case .failed = SelfUpdateChecker.parseGitHubRelease(data: spoofedPrefixJSON, currentVersion: "4.0.0") {
            // Expected
        } else {
            Issue.record("/releases-extra MUST be rejected")
        }

        // Query smuggling on release URL must fail
        let querySmuggleJSON = #"{"tag_name":"v4.2.0","html_url":"https://github.com/Yeeen0/MyAppCleanerPro/releases/tag/v4.2.0?evil=1"}"#.data(using: .utf8)!
        if case .failed = SelfUpdateChecker.parseGitHubRelease(data: querySmuggleJSON, currentVersion: "4.0.0") {
            // Expected
        } else {
            Issue.record("Query-smuggled release URL MUST be rejected")
        }

        // Exact canonical tag URL succeeds
        let validJSON = #"{"tag_name":"v4.2.0","html_url":"https://github.com/Yeeen0/MyAppCleanerPro/releases/tag/v4.2.0"}"#.data(using: .utf8)!
        if case .updateAvailable(let info) = SelfUpdateChecker.parseGitHubRelease(data: validJSON, currentVersion: "4.0.0") {
            #expect(info.htmlURL.absoluteString == "https://github.com/Yeeen0/MyAppCleanerPro/releases/tag/v4.2.0")
        } else {
            Issue.record("Valid canonical release should pass")
        }
    }

    @Test("#34 & #45 DiagnosticReport enforces strict hw.model grammar, supports withoutHardwareModel(), and exposes detection_report template")
    func diagnosticReportTightValidationAndDetectionTemplate() {
        #expect(DiagnosticReport.sanitizeHardwareModel("MacBookPro18,1") == "MacBookPro18,1")
        #expect(DiagnosticReport.sanitizeHardwareModel("Mac15,6") == "Mac15,6")
        #expect(DiagnosticReport.sanitizeHardwareModel("iMac21,1") == "iMac21,1")
        #expect(DiagnosticReport.sanitizeHardwareModel("MacBookPro") == nil)
        #expect(DiagnosticReport.sanitizeHardwareModel("Mac1,2,3") == nil)
        #expect(DiagnosticReport.sanitizeHardwareModel("Mac/etc/passwd") == nil)
        #expect(DiagnosticReport.sanitizeHardwareModel("MacEvilToken") == nil)

        let report = DiagnosticReport(
            osVersion: "15.6",
            osBuild: "24G100",
            hardwareModel: "Mac15,6",
            includeHardwareModel: true,
            fullDiskAccess: true,
            finderExtensionStatus: .enabled,
            loginItemStatus: .enabled,
            daemon: DiagnosticDaemonSummary(installed: false, running: false, protocolVersion: nil),
            scanDurationSeconds: 12.0,
            errorCodes: [],
            smcKeyProbes: []
        )
        #expect(report.hardwareModel == "Mac15,6")
        let stripped = report.withoutHardwareModel()
        #expect(stripped.hardwareModel == nil)
        #expect(!stripped.toJSONString().contains("Mac15,6"))
        #expect(!stripped.toMarkdown().contains("Mac15,6"))

        let detURL = DiagnosticReport.gitHubIssueURL(template: .detectionReport)
        #expect(detURL?.absoluteString.contains("template=detection_report.yml") == true)
    }
}
