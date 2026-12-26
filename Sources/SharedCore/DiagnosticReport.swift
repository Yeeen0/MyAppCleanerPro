import Foundation

public enum DiagnosticFeatureStatus: String, Codable, Equatable, Sendable {
    case enabled
    case disabled
    case unknown
}

public enum DiagnosticLoginItemStatus: String, Codable, Equatable, Sendable {
    case enabled
    case requiresApproval
    case notRegistered
    case unknown
}

public enum DiagnosticDurationBucket: String, Codable, Equatable, Sendable {
    case notRun = "not_run"
    case under5s = "<5s"
    case s5to15 = "5-15s"
    case s15to30 = "15-30s"
    case over30s = ">30s"

    public static func from(seconds: Double?) -> DiagnosticDurationBucket {
        guard let seconds, seconds >= 0, seconds.isFinite else { return .notRun }
        if seconds < 5 { return .under5s }
        if seconds < 15 { return .s5to15 }
        if seconds < 30 { return .s15to30 }
        return .over30s
    }
}

/// Strictly fixed allowlist of non-identifying error codes (never embeds file paths, usernames, or raw logs).
public enum DiagnosticErrorCode: String, Codable, Equatable, Hashable, Sendable {
    case permissionDenied = "E_PERMISSION_DENIED"
    case fullDiskAccessMissing = "E_FDA_MISSING"
    case smcOpenFailed = "E_SMC_OPEN_FAILED"
    case smcWriteFailed = "E_SMC_WRITE_FAILED"
    case smcReadbackMismatch = "E_SMC_READBACK_MISMATCH"
    case daemonUnavailable = "E_DAEMON_UNAVAILABLE"
    case helperAuthCancelled = "E_AUTH_CANCELLED"
    case quarantineCorrupted = "E_QUARANTINE_CORRUPTED"
    case unknownError = "E_UNKNOWN"

    /// Maps an arbitrary raw error string into a strictly allowlisted error code, dropping all paths & PII.
    public static func classify(rawError: String) -> DiagnosticErrorCode {
        let low = rawError.lowercased()
        if low.contains("read-back") || low.contains("не подтверд") { return .smcReadbackMismatch }
        if low.contains("smc") && (low.contains("open") || low.contains("открыт")) { return .smcOpenFailed }
        if low.contains("smc") { return .smcWriteFailed }
        if low.contains("full disk access") || low.contains("доступ к диску") { return .fullDiskAccessMissing }
        if low.contains("-128") || low.contains("отмен") { return .helperAuthCancelled }
        if low.contains("eperm") || low.contains("eacces") || low.contains("нет прав") || low.contains("permission") { return .permissionDenied }
        if low.contains("quarantine") || low.contains("карантин") { return .quarantineCorrupted }
        if low.contains("daemon") || low.contains("демон") { return .daemonUnavailable }
        return .unknownError
    }
}

/// Read-only AppleSMC key presence/readability/type-validity summary — NEVER includes raw byte values.
public struct DiagnosticSMCKeySummary: Codable, Equatable, Sendable {
    public let key: String
    public let present: Bool
    public let readable: Bool
    public let typeValid: Bool

    /// Allowlisted SMC keys permitted in a public hardware compatibility report.
    public static let allowedKeys: Set<String> = ["CHTE", "CH0B", "CH0C", "CHIE", "CH0I", "ACLC"]
    private static let expectedTypes: [String: Set<String>] = [
        "CHTE": ["ui32", "hex_"],
        "CH0B": ["hex_", "ui8 "],
        "CH0C": ["hex_", "ui8 "],
        "CHIE": ["hex_", "ui8 "],
        "CH0I": ["ui8 ", "hex_"],
        "ACLC": ["ui8 ", "hex_"]
    ]

    public init?(key: String, present: Bool, readable: Bool, typeValid: Bool) {
        guard Self.allowedKeys.contains(key) else { return nil }
        self.key = key
        self.present = present
        self.readable = readable
        self.typeValid = typeValid
    }

    public static func from(keyInfo: SMCKeySnapshot) -> DiagnosticSMCKeySummary? {
        guard allowedKeys.contains(keyInfo.key) else { return nil }
        let readable = keyInfo.exists && keyInfo.kernReturn == 0 && keyInfo.smcResult == 0
        let validTypes = expectedTypes[keyInfo.key] ?? []
        let typeValid = readable && validTypes.contains(keyInfo.dataType) && keyInfo.dataSize > 0
        return DiagnosticSMCKeySummary(
            key: keyInfo.key,
            present: keyInfo.exists,
            readable: readable,
            typeValid: typeValid
        )
    }
}

public struct DiagnosticDaemonSummary: Codable, Equatable, Sendable {
    public let installed: Bool
    public let running: Bool
    public let protocolVersion: String?

    public init(installed: Bool, running: Bool, protocolVersion: String?) {
        self.installed = installed
        self.running = running
        // Only allow short numeric protocol tags (e.g. "2"); strip anything unexpected.
        if let v = protocolVersion, v.count <= 8, v.allSatisfy({ $0.isNumber || $0 == "." }) {
            self.protocolVersion = v
        } else {
            self.protocolVersion = nil
        }
    }
}

public enum GitHubIssueTemplateKind: String, Sendable {
    case bugReport = "bug_report.yml"
    case smcHardwareReport = "smc_hardware_report.yml"
    case detectionReport = "detection_report.yml"
    case featureRequest = "feature_request.yml"
}

/// Strictly allowlist-only diagnostic report for voluntary GitHub Issues.
/// Physically incapable of carrying username, home path, serial number, hardware UUID,
/// hostname, file paths, filenames, installed app lists, or raw logs.
public struct DiagnosticReport: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let appVersion: String
    public let daemonProtocolVersion: String
    public let osVersion: String
    public let osBuild: String
    public let architecture: String
    /// Optional opt-in Mac model identifier (e.g. `MacBookPro18,1`), nil when user opts out.
    public let hardwareModel: String?
    public let fullDiskAccess: Bool
    public let finderExtensionStatus: DiagnosticFeatureStatus
    public let loginItemStatus: DiagnosticLoginItemStatus
    public let daemon: DiagnosticDaemonSummary
    public let scanDurationBucket: DiagnosticDurationBucket
    public let errorCodes: [DiagnosticErrorCode]
    public let smcKeyProbes: [DiagnosticSMCKeySummary]

    public static let repositoryNewIssueBase = "https://github.com/Yeeen0/MyAppCleanerPro/issues/new"

    public init(
        appVersion: String = AppVersion.current,
        daemonProtocolVersion: String = AppVersion.daemonProtocolVersion,
        osVersion: String,
        osBuild: String,
        architecture: String = Self.currentArchitecture,
        hardwareModel: String?,
        includeHardwareModel: Bool = true,
        fullDiskAccess: Bool,
        finderExtensionStatus: DiagnosticFeatureStatus,
        loginItemStatus: DiagnosticLoginItemStatus,
        daemon: DiagnosticDaemonSummary,
        scanDurationSeconds: Double?,
        errorCodes: [DiagnosticErrorCode],
        smcKeyProbes: [DiagnosticSMCKeySummary]
    ) {
        self.schemaVersion = 1
        self.appVersion = Self.sanitizeVersionToken(appVersion)
        self.daemonProtocolVersion = Self.sanitizeVersionToken(daemonProtocolVersion)
        self.osVersion = Self.sanitizeVersionToken(osVersion)
        self.osBuild = Self.sanitizeBuildToken(osBuild)
        self.architecture = (architecture == "arm64" || architecture == "x86_64") ? architecture : "unknown"
        self.hardwareModel = includeHardwareModel ? Self.sanitizeHardwareModel(hardwareModel) : nil
        self.fullDiskAccess = fullDiskAccess
        self.finderExtensionStatus = finderExtensionStatus
        self.loginItemStatus = loginItemStatus
        self.daemon = daemon
        self.scanDurationBucket = DiagnosticDurationBucket.from(seconds: scanDurationSeconds)
        // Deduplicate and preserve deterministic order.
        var uniqueErrors: [DiagnosticErrorCode] = []
        for code in errorCodes where !uniqueErrors.contains(code) {
            uniqueErrors.append(code)
        }
        self.errorCodes = uniqueErrors
        self.smcKeyProbes = smcKeyProbes.filter { DiagnosticSMCKeySummary.allowedKeys.contains($0.key) }
    }

    public static var currentArchitecture: String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "unknown"
        #endif
    }

    /// Returns a copy with `hardwareModel` synchronously cleared (`#34`).
    public func withoutHardwareModel() -> DiagnosticReport {
        DiagnosticReport(
            appVersion: appVersion,
            daemonProtocolVersion: daemonProtocolVersion,
            osVersion: osVersion,
            osBuild: osBuild,
            architecture: architecture,
            hardwareModel: nil,
            includeHardwareModel: false,
            fullDiskAccess: fullDiskAccess,
            finderExtensionStatus: finderExtensionStatus,
            loginItemStatus: loginItemStatus,
            daemon: daemon,
            scanDurationSeconds: nil,
            errorCodes: errorCodes,
            smcKeyProbes: smcKeyProbes
        )
    }

    /// Strict whole-token validator for Apple Mac `hw.model` tokens (e.g., `MacBookPro18,1`, `Mac15,6`, `iMac21,1`, `#45`).
    public static func sanitizeHardwareModel(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 6, trimmed.count <= 28 else { return nil }
        // Must match ^(Mac|iMac)[A-Za-z]{0,14}[0-9]{1,2},[0-9]{1,2}$
        let prefixOK = trimmed.hasPrefix("Mac") || trimmed.hasPrefix("iMac")
        guard prefixOK else { return nil }
        let parts = trimmed.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let left = parts[0]
        let right = parts[1]
        guard !right.isEmpty, right.count <= 2, right.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        guard let firstDigitIdx = left.firstIndex(where: { $0.isASCII && $0.isNumber }) else { return nil }
        let family = left[..<firstDigitIdx]
        let majorDigits = left[firstDigitIdx...]
        guard family.count >= 3, family.count <= 18, family.allSatisfy({ $0.isASCII && $0.isLetter }) else { return nil }
        guard !majorDigits.isEmpty, majorDigits.count <= 2, majorDigits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return trimmed
    }

    private static func sanitizeVersionToken(_ raw: String) -> String {
        let filtered = String(raw.prefix(20).filter { $0.isASCII && ($0.isNumber || $0 == ".") })
        return filtered.isEmpty ? "unknown" : filtered
    }

    private static func sanitizeBuildToken(_ raw: String) -> String {
        let filtered = String(raw.prefix(16).filter { $0.isASCII && ($0.isLetter || $0.isNumber) })
        return filtered.isEmpty ? "unknown" : filtered
    }

    /// Collects a strictly allowlisted local diagnostic report (read-only, zero network calls).
    public static func collectLocal(
        includeHardwareModel: Bool,
        fullDiskAccess: Bool,
        finderExtensionStatus: DiagnosticFeatureStatus,
        loginItemStatus: DiagnosticLoginItemStatus,
        daemonInstalled: Bool,
        daemonRunning: Bool,
        daemonProtocolVersion: String?,
        scanDurationSeconds: Double?,
        rawErrors: [String] = []
    ) -> DiagnosticReport {
        let profile = SMCController.probeCapabilityProfile()
        let smcState = SMCController.readChargingState()
        let probes = smcState.keys.compactMap { DiagnosticSMCKeySummary.from(keyInfo: $0) }
        let codes = rawErrors.filter { !$0.isEmpty }.map { DiagnosticErrorCode.classify(rawError: $0) }
        return DiagnosticReport(
            osVersion: profile.osVersion,
            osBuild: profile.osBuild,
            hardwareModel: profile.hardwareModel,
            includeHardwareModel: includeHardwareModel,
            fullDiskAccess: fullDiskAccess,
            finderExtensionStatus: finderExtensionStatus,
            loginItemStatus: loginItemStatus,
            daemon: DiagnosticDaemonSummary(
                installed: daemonInstalled,
                running: daemonRunning,
                protocolVersion: daemonProtocolVersion
            ),
            scanDurationSeconds: scanDurationSeconds,
            errorCodes: codes,
            smcKeyProbes: probes
        )
    }

    public func toJSONString() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(self) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    public func toMarkdown() -> String {
        var lines: [String] = [
            "### AppCleaner Pro Diagnostic Report (Allowlist-Only, No PII)",
            "- **App version:** `\(appVersion)` (daemon protocol `v\(daemonProtocolVersion)`)",
            "- **macOS:** `\(osVersion)` (build `\(osBuild)`), arch `\(architecture)`"
        ]
        if let model = hardwareModel {
            lines.append("- **Hardware model:** `\(model)`")
        } else {
            lines.append("- **Hardware model:** *(omitted by user)*")
        }
        lines.append("- **Permissions & integrations:** FDA=`\(fullDiskAccess)`, FinderSync=`\(finderExtensionStatus.rawValue)`, LoginItem=`\(loginItemStatus.rawValue)`")
        lines.append("- **Battery daemon:** installed=`\(daemon.installed)`, running=`\(daemon.running)`, protocol=`\(daemon.protocolVersion ?? "none")`")
        lines.append("- **Last scan duration bucket:** `\(scanDurationBucket.rawValue)`")
        if !errorCodes.isEmpty {
            lines.append("- **Error codes:** \(errorCodes.map { "`\($0.rawValue)`" }.joined(separator: ", "))")
        }
        if !smcKeyProbes.isEmpty {
            lines.append("")
            lines.append("#### AppleSMC Read-Only Key Matrix (no raw values)")
            lines.append("| Key | Present | Readable | Type Valid |")
            lines.append("|---|---|---|---|")
            for p in smcKeyProbes {
                lines.append("| `\(p.key)` | \(p.present ? "yes" : "no") | \(p.readable ? "yes" : "no") | \(p.typeValid ? "yes" : "no") |")
            }
        }
        return lines.joined(separator: "\n")
    }

    public static func gitHubIssueURL(template: GitHubIssueTemplateKind) -> URL? {
        var components = URLComponents(string: repositoryNewIssueBase)
        components?.queryItems = [URLQueryItem(name: "template", value: template.rawValue)]
        return components?.url
    }
}
