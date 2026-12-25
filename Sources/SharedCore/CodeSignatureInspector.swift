import Foundation
import Security

public enum SigningTrust: Equatable, Sendable {
    case apple
    case developerID(team: String)
    case adHoc
    case unsigned
    /// The signature does not match the file: it was changed after signing.
    case damaged
    case missingFile

    public var title: String {
        switch self {
        case .apple: return "Apple"
        case .developerID(let team): return team.isEmpty ? "Developer ID" : team
        case .adHoc: return "Ad-hoc подпись"
        case .unsigned: return "Без подписи"
        case .damaged: return "Подпись повреждена"
        case .missingFile: return "Файл не найден"
        }
    }

    public var explanation: String {
        switch self {
        case .apple: return "Компонент macOS, подписанный Apple."
        case .developerID: return "Разработчик подтверждён сертификатом Apple."
        case .adHoc: return "Подпись есть, но она не называет разработчика. Так бывает у собранных локально и open-source программ."
        case .unsigned: return "Кто выпустил программу, установить нельзя."
        case .damaged: return "Файл изменён после подписания. Если вы этого не делали, это повод насторожиться."
        case .missingFile: return "Программа удалена, а запись автозапуска осталась."
        }
    }

    public var tone: TagTone {
        switch self {
        case .apple: return .protected
        case .developerID: return .success
        case .adHoc: return .warning
        case .unsigned, .damaged, .missingFile: return .danger
        }
    }

    /// Suspicious entries first.
    public var sortRank: Int {
        switch self {
        case .damaged: return 0
        case .unsigned: return 1
        case .missingFile: return 2
        case .adHoc: return 3
        case .developerID: return 4
        case .apple: return 5
        }
    }
}

/// Reads code signatures through Security.framework, without starting `codesign` for every file.
public enum CodeSignatureInspector {
    private static let adHocFlag: UInt32 = 0x2 // kSecCodeSignatureAdhoc

    public static func trust(ofFileAt path: String) -> SigningTrust {
        guard FileManager.default.fileExists(atPath: path) else { return .missingFile }

        var staticCode: SecStaticCode?
        let url = URL(fileURLWithPath: path) as CFURL
        guard SecStaticCodeCreateWithPath(url, [], &staticCode) == errSecSuccess, let code = staticCode else {
            return .unsigned
        }

        // The executable itself is verified. Bundle resources are not: that would read gigabytes.
        let quick = SecCSFlags(rawValue: kSecCSDoNotValidateResources)
        let status = SecStaticCodeCheckValidity(code, quick, nil)
        if status == errSecCSUnsigned { return .unsigned }
        guard status == errSecSuccess else { return .damaged }

        if satisfies(code, "anchor apple", flags: quick) { return .apple }

        var rawInfo: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &rawInfo) == errSecSuccess,
              let info = rawInfo as? [String: Any] else { return .adHoc }
        let flags = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        guard flags & adHocFlag == 0, satisfies(code, "anchor apple generic", flags: quick) else { return .adHoc }
        return .developerID(team: teamName(from: info))
    }

    /// Reads App Group identifiers from the app's code signature entitlements without spawning a subprocess.
    public static func appGroups(ofAppAt path: String) -> Set<String> {
        guard FileManager.default.fileExists(atPath: path) else { return [] }
        var staticCode: SecStaticCode?
        let url = URL(fileURLWithPath: path) as CFURL
        guard SecStaticCodeCreateWithPath(url, [], &staticCode) == errSecSuccess, let code = staticCode else {
            return []
        }
        var rawInfo: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &rawInfo) == errSecSuccess,
              let info = rawInfo as? [String: Any],
              let entitlements = info[kSecCodeInfoEntitlementsDict as String] as? [String: Any],
              let groups = entitlements["com.apple.security.application-groups"] as? [String] else {
            return []
        }
        return Set(groups.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
    }

    private static func satisfies(_ code: SecStaticCode, _ requirement: String, flags: SecCSFlags) -> Bool {
        var compiled: SecRequirement?
        guard SecRequirementCreateWithString(requirement as CFString, [], &compiled) == errSecSuccess, let compiled else { return false }
        return SecStaticCodeCheckValidity(code, flags, compiled) == errSecSuccess
    }

    private static func teamName(from info: [String: Any]) -> String {
        let team = info[kSecCodeInfoTeamIdentifier as String] as? String
        if let certificates = info[kSecCodeInfoCertificates as String] as? [SecCertificate],
           let leaf = certificates.first,
           let summary = SecCertificateCopySubjectSummary(leaf) as String? {
            return displayName(certificateSummary: summary, team: team)
        }
        return team ?? ""
    }

    /// "Developer ID Application: Google LLC (EQHXZ8M8AV)" → "Google LLC (EQHXZ8M8AV)"
    static func displayName(certificateSummary: String, team: String?) -> String {
        if let colon = certificateSummary.range(of: ": ") {
            return String(certificateSummary[colon.upperBound...])
        }
        return team.map { "\(certificateSummary) (\($0))" } ?? certificateSummary
    }
}
