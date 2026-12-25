import Foundation
import IOKit
import Darwin
import CSMC

public struct SMCKeySnapshot: Codable, Equatable, Identifiable, Sendable {
    public var id: String { key }
    public let key: String
    public let exists: Bool
    public let dataType: String
    public let dataSize: Int
    public let attributesHex: String
    public let valueHex: String
    public let isWritable: Bool
    public let rawBytes: [UInt8]
    public let kernReturn: Int32
    public let smcResult: UInt8

    public init(
        key: String,
        exists: Bool,
        dataType: String,
        dataSize: Int,
        attributesHex: String,
        valueHex: String,
        isWritable: Bool,
        rawBytes: [UInt8],
        kernReturn: Int32,
        smcResult: UInt8
    ) {
        self.key = key
        self.exists = exists
        self.dataType = dataType
        self.dataSize = dataSize
        self.attributesHex = attributesHex
        self.valueHex = valueHex
        self.isWritable = isWritable
        self.rawBytes = rawBytes
        self.kernReturn = kernReturn
        self.smcResult = smcResult
    }
}

public enum MagSafeLEDMode: String, Codable, Equatable, Sendable {
    case auto
    case off
    case green
    case amber
    case unknown

    public var smcByte: UInt8 {
        switch self {
        case .auto: return 0x00
        case .off: return 0x01
        case .green: return 0x03
        case .amber: return 0x04
        case .unknown: return 0x00
        }
    }

    public var displayName: String {
        switch self {
        case .auto: return "Авто (macOS)"
        case .off: return "Выключен"
        case .green: return "Зелёный"
        case .amber: return "Оранжевый"
        case .unknown: return "Неизвестно"
        }
    }

    public init(smcByte: UInt8) {
        switch smcByte {
        case 0x00: self = .auto
        case 0x01: self = .off
        case 0x03: self = .green
        case 0x04: self = .amber
        default: self = .unknown
        }
    }
}

public struct SMCChargingState: Codable, Equatable, Sendable {
    public let keys: [SMCKeySnapshot]
    public let chargingInhibited: Bool
    public let adapterInhibited: Bool
    public let supportedMethods: [String]
    public let magsafeLEDMode: MagSafeLEDMode
    public let supportsMagSafeLED: Bool
    public let openError: String?

    public init(
        keys: [SMCKeySnapshot],
        chargingInhibited: Bool,
        adapterInhibited: Bool,
        supportedMethods: [String],
        magsafeLEDMode: MagSafeLEDMode = .unknown,
        supportsMagSafeLED: Bool = false,
        openError: String? = nil
    ) {
        self.keys = keys
        self.chargingInhibited = chargingInhibited
        self.adapterInhibited = adapterInhibited
        self.supportedMethods = supportedMethods
        self.magsafeLEDMode = magsafeLEDMode
        self.supportsMagSafeLED = supportsMagSafeLED
        self.openError = openError
    }

    private enum CodingKeys: String, CodingKey {
        case keys, chargingInhibited, adapterInhibited, supportedMethods, magsafeLEDMode, supportsMagSafeLED, openError
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        keys = try c.decode([SMCKeySnapshot].self, forKey: .keys)
        chargingInhibited = try c.decode(Bool.self, forKey: .chargingInhibited)
        adapterInhibited = try c.decode(Bool.self, forKey: .adapterInhibited)
        supportedMethods = try c.decode([String].self, forKey: .supportedMethods)
        magsafeLEDMode = try c.decodeIfPresent(MagSafeLEDMode.self, forKey: .magsafeLEDMode) ?? .unknown
        supportsMagSafeLED = try c.decodeIfPresent(Bool.self, forKey: .supportsMagSafeLED) ?? false
        openError = try c.decodeIfPresent(String.self, forKey: .openError)
    }
}

/// Read-only hardware & OS capability profile probed via `hw.model`, OS version/build, and read-only SMC key checks.
/// Never writes unknown keys; determines macOS 26.4+ native Charge Limit availability cleanly without reading private plists.
public struct SMCCapabilityProfile: Codable, Equatable, Sendable {
    public let hardwareModel: String
    public let osVersion: String
    public let osBuild: String
    public let supportsNativeOSChargeLimit: Bool
    public let chargingKeys: [String]
    public let adapterKeys: [String]
    public let supportsMagSafeLED: Bool

    public var supportsSMCChargingControl: Bool { !chargingKeys.isEmpty }
    public var supportsAdapterControl: Bool { !adapterKeys.isEmpty }

    public init(
        hardwareModel: String,
        osVersion: String,
        osBuild: String,
        supportsNativeOSChargeLimit: Bool,
        chargingKeys: [String],
        adapterKeys: [String],
        supportsMagSafeLED: Bool
    ) {
        self.hardwareModel = hardwareModel
        self.osVersion = osVersion
        self.osBuild = osBuild
        self.supportsNativeOSChargeLimit = supportsNativeOSChargeLimit
        self.chargingKeys = chargingKeys
        self.adapterKeys = adapterKeys
        self.supportsMagSafeLED = supportsMagSafeLED
    }

    public static func supportsNativeChargeLimit(version: OperatingSystemVersion) -> Bool {
        if version.majorVersion > 26 { return true }
        return version.majorVersion == 26 && version.minorVersion >= 4
    }
}

public struct SMCWriteKeyOutcome: Codable, Equatable, Sendable {
    public let key: String
    public let attemptedBytesHex: String
    public let success: Bool
    public let kernReturn: Int32
    public let kernReturnHex: String
    public let smcResult: UInt8
    public let message: String

    public init(
        key: String,
        attemptedBytesHex: String,
        success: Bool,
        kernReturn: Int32,
        kernReturnHex: String,
        smcResult: UInt8,
        message: String
    ) {
        self.key = key
        self.attemptedBytesHex = attemptedBytesHex
        self.success = success
        self.kernReturn = kernReturn
        self.kernReturnHex = kernReturnHex
        self.smcResult = smcResult
        self.message = message
    }
}

public struct SMCWriteReport: Codable, Equatable, Sendable {
    public let success: Bool
    public let outcomes: [SMCWriteKeyOutcome]
    public let errorMessage: String?
    public let stateAfter: SMCChargingState?
    public let rolledBack: Bool

    public init(
        success: Bool,
        outcomes: [SMCWriteKeyOutcome],
        errorMessage: String?,
        stateAfter: SMCChargingState?,
        rolledBack: Bool = false
    ) {
        self.success = success
        self.outcomes = outcomes
        self.errorMessage = errorMessage
        self.stateAfter = stateAfter
        self.rolledBack = rolledBack
    }

    private enum CodingKeys: String, CodingKey {
        case success, outcomes, errorMessage, stateAfter, rolledBack
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        success = try c.decode(Bool.self, forKey: .success)
        outcomes = try c.decode([SMCWriteKeyOutcome].self, forKey: .outcomes)
        errorMessage = try c.decodeIfPresent(String.self, forKey: .errorMessage)
        stateAfter = try c.decodeIfPresent(SMCChargingState.self, forKey: .stateAfter)
        rolledBack = try c.decodeIfPresent(Bool.self, forKey: .rolledBack) ?? false
    }
}

/// Hardware transport abstraction enabling deterministic unit testing of partial writes, bad read-back,
/// retry, rollback, and macOS 26.4+ profiles without ever touching live AppleSMC.
public protocol SMCTransport: Sendable {
    func open() -> (kr: Int32, handle: UInt32)
    func close(_ handle: UInt32)
    func readKey(handle: UInt32, name: String) -> SMCKeySnapshot
    func writeKey(handle: UInt32, name: String, bytes: [UInt8]) -> SMCWriteKeyOutcome
    func hardwareModel() -> String
    func osVersion() -> OperatingSystemVersion
    func osBuild() -> String
}

public struct LiveSMCTransport: SMCTransport {
    private static let kIOReturnNotPrivilegedValue: Int32 = Int32(bitPattern: 0xe00002c1)

    public init() {}

    public func open() -> (kr: Int32, handle: UInt32) {
        var conn: io_connect_t = 0
        let kr = smc_open(&conn)
        return (kr, conn)
    }

    public func close(_ handle: UInt32) {
        if handle != 0 {
            _ = smc_close(handle)
        }
    }

    public func readKey(handle: UInt32, name: String) -> SMCKeySnapshot {
        var result = SMCReadResult()
        let rc = name.withCString { ptr in
            smc_read_key(handle, ptr, &result)
        }
        let exists = (rc == 0 || rc == -3)
        let dataType = withUnsafeBytes(of: &result.dataType) { buf in
            let bytes = Array(buf.prefix(4)).filter { $0 != 0 }
            return String(bytes: bytes, encoding: .ascii) ?? ""
        }
        let rawBytes = withUnsafeBytes(of: &result.bytes) { buf in
            Array(buf.prefix(Int(min(result.dataSize, 32))))
        }
        let valueHex = rawBytes.map { String(format: "%02x", $0) }.joined(separator: " ")
        let attrHex = String(format: "0x%02x", result.dataAttributes)
        let isWritable = (result.dataAttributes & 0x40) != 0

        return SMCKeySnapshot(
            key: name,
            exists: exists,
            dataType: dataType,
            dataSize: Int(result.dataSize),
            attributesHex: attrHex,
            valueHex: valueHex,
            isWritable: isWritable,
            rawBytes: rawBytes,
            kernReturn: result.kernReturn,
            smcResult: result.smcResult
        )
    }

    public func writeKey(handle: UInt32, name: String, bytes: [UInt8]) -> SMCWriteKeyOutcome {
        var kr: Int32 = 0
        var smcRes: UInt8 = 0
        let rc = name.withCString { keyPtr in
            bytes.withUnsafeBufferPointer { bufPtr in
                smc_write_key(handle, keyPtr, bufPtr.baseAddress, UInt32(bytes.count), &kr, &smcRes)
            }
        }
        let krHex = "0x" + String(UInt32(bitPattern: kr), radix: 16)
        let bytesHex = bytes.map { String(format: "%02x", $0) }.joined(separator: " ")

        if rc == 0 {
            return SMCWriteKeyOutcome(
                key: name,
                attemptedBytesHex: bytesHex,
                success: true,
                kernReturn: kr,
                kernReturnHex: krHex,
                smcResult: smcRes,
                message: "OK"
            )
        }

        let msg: String
        if kr == Self.kIOReturnNotPrivilegedValue {
            msg = "Нет прав доступа (kIOReturnNotPrivileged \(krHex))"
        } else {
            msg = "Ошибка записи rc=\(rc), kr=\(krHex), smc=\(smcRes)"
        }
        return SMCWriteKeyOutcome(
            key: name,
            attemptedBytesHex: bytesHex,
            success: false,
            kernReturn: kr,
            kernReturnHex: krHex,
            smcResult: smcRes,
            message: msg
        )
    }

    public func hardwareModel() -> String {
        Self.sysctlString("hw.model") ?? "Unknown"
    }

    public func osVersion() -> OperatingSystemVersion {
        ProcessInfo.processInfo.operatingSystemVersion
    }

    public func osBuild() -> String {
        Self.sysctlString("kern.osversion") ?? "Unknown"
    }

    private static func sysctlString(_ name: String) -> String? {
        var size: Int = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
        let bytes = buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }
}

public enum SMCController {
    public static let trackedKeys = ["CHTE", "CH0B", "CH0C", "CHIE", "CH0I", "ACLC"]
    private static let kIOReturnNotPrivilegedValue: Int32 = Int32(bitPattern: 0xe00002c1)

    /// Builds a read-only hardware/OS capability profile without writing any SMC keys.
    public static func probeCapabilityProfile(transport: SMCTransport = LiveSMCTransport()) -> SMCCapabilityProfile {
        let state = readChargingState(transport: transport)
        let byKey = Dictionary(uniqueKeysWithValues: state.keys.map { ($0.key, $0) })

        var chargingKeys: [String] = []
        if let k = byKey["CHTE"], k.exists, k.dataSize == 4, k.isWritable { chargingKeys.append("CHTE") }
        if let k = byKey["CH0B"], k.exists, k.dataSize == 1, k.isWritable { chargingKeys.append("CH0B") }
        if let k = byKey["CH0C"], k.exists, k.dataSize == 1, k.isWritable { chargingKeys.append("CH0C") }

        var adapterKeys: [String] = []
        if let k = byKey["CHIE"], k.exists, k.dataSize == 1, k.isWritable { adapterKeys.append("CHIE") }
        if let k = byKey["CH0I"], k.exists, k.dataSize == 1, k.isWritable { adapterKeys.append("CH0I") }

        let ledWritable = byKey["ACLC"].map { $0.exists && $0.dataSize == 1 && $0.isWritable } ?? false
        let ver = transport.osVersion()
        let verStr = "\(ver.majorVersion).\(ver.minorVersion).\(ver.patchVersion)"

        return SMCCapabilityProfile(
            hardwareModel: transport.hardwareModel(),
            osVersion: verStr,
            osBuild: transport.osBuild(),
            supportsNativeOSChargeLimit: SMCCapabilityProfile.supportsNativeChargeLimit(version: ver),
            chargingKeys: chargingKeys,
            adapterKeys: adapterKeys,
            supportsMagSafeLED: ledWritable
        )
    }

    public static func readChargingState(transport: SMCTransport = LiveSMCTransport()) -> SMCChargingState {
        let (openKr, conn) = transport.open()
        guard openKr == kIOReturnSuccess, conn != 0 else {
            return SMCChargingState(
                keys: [],
                chargingInhibited: false,
                adapterInhibited: false,
                supportedMethods: [],
                openError: "Не удалось открыть AppleSMC (kr=0x\(String(UInt32(bitPattern: openKr), radix: 16)))"
            )
        }
        defer { transport.close(conn) }

        var snapshots: [SMCKeySnapshot] = []
        var byKey: [String: SMCKeySnapshot] = [:]

        for key in trackedKeys {
            let snap = transport.readKey(handle: conn, name: key)
            snapshots.append(snap)
            byKey[key] = snap
        }

        let chteInhibited = (byKey["CHTE"]?.rawBytes.first ?? 0) != 0
        let ch0bInhibited = (byKey["CH0B"]?.rawBytes.first ?? 0) != 0
        let ch0cInhibited = (byKey["CH0C"]?.rawBytes.first ?? 0) != 0
        let chieInhibited = (byKey["CHIE"]?.rawBytes.first ?? 0) != 0
        let ch0iInhibited = (byKey["CH0I"]?.rawBytes.first ?? 0) != 0

        var methods: [String] = []
        if let chte = byKey["CHTE"], chte.exists, chte.dataSize == 4 {
            methods.append("CHTE")
        }
        if let b = byKey["CH0B"], b.exists, b.dataSize == 1,
           let c = byKey["CH0C"], c.exists, c.dataSize == 1 {
            methods.append("CH0B+CH0C")
        } else {
            if let b = byKey["CH0B"], b.exists, b.dataSize == 1 { methods.append("CH0B") }
            if let c = byKey["CH0C"], c.exists, c.dataSize == 1 { methods.append("CH0C") }
        }
        if let chie = byKey["CHIE"], chie.exists, chie.dataSize == 1 {
            methods.append("CHIE")
        }
        if let ch0i = byKey["CH0I"], ch0i.exists, ch0i.dataSize == 1 {
            methods.append("CH0I")
        }

        var supportsLED = false
        var ledMode: MagSafeLEDMode = .unknown
        if let aclc = byKey["ACLC"], aclc.exists, aclc.dataSize == 1 {
            supportsLED = true
            ledMode = MagSafeLEDMode(smcByte: aclc.rawBytes.first ?? 0)
            methods.append("ACLC (MagSafe LED)")
        }

        return SMCChargingState(
            keys: snapshots,
            chargingInhibited: chteInhibited || ch0bInhibited || ch0cInhibited,
            adapterInhibited: chieInhibited || ch0iInhibited,
            supportedMethods: methods,
            magsafeLEDMode: ledMode,
            supportsMagSafeLED: supportsLED,
            openError: nil
        )
    }

    /// Independent MagSafe LED control (ACLC). Failures here never mask charging or adapter status.
    public static func setMagSafeLED(
        _ mode: MagSafeLEDMode,
        transport: SMCTransport = LiveSMCTransport()
    ) -> SMCWriteReport {
        let (openKr, conn) = transport.open()
        guard openKr == kIOReturnSuccess, conn != 0 else {
            return SMCWriteReport(
                success: false,
                outcomes: [],
                errorMessage: "Не удалось открыть AppleSMC (kr=0x\(String(UInt32(bitPattern: openKr), radix: 16)))",
                stateAfter: nil
            )
        }

        let aclcSnap = transport.readKey(handle: conn, name: "ACLC")
        guard aclcSnap.exists && aclcSnap.dataSize == 1 else {
            transport.close(conn)
            return SMCWriteReport(
                success: false,
                outcomes: [],
                errorMessage: "Ключ MagSafe LED (ACLC) не найден на этом Mac.",
                stateAfter: readChargingState(transport: transport)
            )
        }

        let outcome = transport.writeKey(handle: conn, name: "ACLC", bytes: [mode.smcByte])
        transport.close(conn)
        let stateAfter = readChargingState(transport: transport)

        // Confirm read-back when not .auto (macOS immediately picks amber/green for .auto, so 0x00 may read as 0x03/0x04).
        let readBackOK = outcome.success && stateAfter.openError == nil
            && (mode == .auto || stateAfter.magsafeLEDMode == mode)

        let errorMsg: String?
        if readBackOK {
            errorMsg = nil
        } else if outcome.kernReturn == kIOReturnNotPrivilegedValue {
            errorMsg = "AppleSMC отклонил запись ACLC (kIOReturnNotPrivileged 0xe00002c1). Нужны права администратора."
        } else if outcome.success {
            errorMsg = "Чтение ACLC после записи не подтвердило режим \(mode.displayName)."
        } else {
            errorMsg = "Не удалось изменить цвет индикатора MagSafe (ACLC)."
        }

        return SMCWriteReport(
            success: readBackOK,
            outcomes: [outcome],
            errorMessage: errorMsg,
            stateAfter: stateAfter
        )
    }

    /// Writes charging inhibit keys and succeeds ONLY when ALL required keys succeed AND read-back confirms
    /// the exact target state (zero `anySuccess`!). Retries on transient failure and rolls back partial writes.
    public static func setChargingInhibited(
        _ inhibit: Bool,
        transport: SMCTransport = LiveSMCTransport(),
        maxRetries: Int = 2
    ) -> SMCWriteReport {
        let profile = probeCapabilityProfile(transport: transport)
        let requiredWrites = chargingPayloads(inhibit: inhibit, profile: profile)
        guard !requiredWrites.isEmpty else {
            return SMCWriteReport(
                success: false,
                outcomes: [],
                errorMessage: "На этом Mac не найдены поддерживаемые записываемые SMC-ключи управления зарядкой.",
                stateAfter: readChargingState(transport: transport)
            )
        }

        var lastOutcomes: [SMCWriteKeyOutcome] = []
        var lastState: SMCChargingState?

        for attempt in 0...max(0, maxRetries) {
            if attempt > 0 { usleep(50_000) }

            let (openKr, conn) = transport.open()
            guard openKr == kIOReturnSuccess, conn != 0 else {
                return SMCWriteReport(
                    success: false,
                    outcomes: lastOutcomes,
                    errorMessage: "Не удалось открыть AppleSMC (kr=0x\(String(UInt32(bitPattern: openKr), radix: 16)))",
                    stateAfter: nil
                )
            }

            var outcomes: [SMCWriteKeyOutcome] = []
            for (key, payload) in requiredWrites {
                outcomes.append(transport.writeKey(handle: conn, name: key, bytes: payload))
            }
            transport.close(conn)

            let stateAfter = readChargingState(transport: transport)
            lastOutcomes = outcomes
            lastState = stateAfter

            let allWritesOK = outcomes.allSatisfy(\.success)
            let readBackConfirmed = confirmChargingReadBack(
                inhibit: inhibit,
                requiredKeys: requiredWrites.map(\.0),
                stateAfter: stateAfter
            )

            if allWritesOK && readBackConfirmed {
                return SMCWriteReport(
                    success: true,
                    outcomes: outcomes,
                    errorMessage: nil,
                    stateAfter: stateAfter
                )
            }

            // Do not retry if AppleSMC explicitly rejected due to missing root privilege.
            if outcomes.contains(where: { $0.kernReturn == kIOReturnNotPrivilegedValue }) {
                break
            }
        }

        // Partial-write rollback: if inhibiting failed partway, clear charging keys so SMC is not left half-locked.
        var didRollback = false
        if inhibit && lastOutcomes.contains(where: \.success) {
            let clearPayloads = chargingPayloads(inhibit: false, profile: profile)
            let (openKr, conn) = transport.open()
            if openKr == kIOReturnSuccess, conn != 0 {
                for (key, payload) in clearPayloads {
                    _ = transport.writeKey(handle: conn, name: key, bytes: payload)
                }
                transport.close(conn)
                lastState = readChargingState(transport: transport)
                didRollback = true
            }
        }

        let anyNotPrivileged = lastOutcomes.contains { $0.kernReturn == kIOReturnNotPrivilegedValue }
        let failedKeys = lastOutcomes.filter { !$0.success }.map(\.key)
        let errorMsg: String
        if anyNotPrivileged {
            errorMsg = "AppleSMC отклонил запись (kIOReturnNotPrivileged 0xe00002c1). Требуются права администратора или фоновый сервис."
        } else if !failedKeys.isEmpty {
            errorMsg = "Частичный сбой записи SMC-ключей (\(failedKeys.joined(separator: ", ")))\(didRollback ? " — выполнен откат" : "")."
        } else {
            errorMsg = "Чтение AppleSMC после записи не подтвердило состояние зарядки (\(inhibit ? "пауза" : "обычная зарядка"))\(didRollback ? " — выполнен откат" : "")."
        }

        return SMCWriteReport(
            success: false,
            outcomes: lastOutcomes,
            errorMessage: errorMsg,
            stateAfter: lastState,
            rolledBack: didRollback
        )
    }

    /// Writes adapter inhibit keys (`CHIE`/`CH0I`). Strictly refuses at `<= 25%` or unknown charge.
    /// Succeeds ONLY when ALL present adapter keys succeed AND read-back confirms `stateAfter.adapterInhibited == inhibit`.
    public static func setAdapterInhibited(
        _ inhibit: Bool,
        currentPercent: Int?,
        transport: SMCTransport = LiveSMCTransport(),
        maxRetries: Int = 2
    ) -> SMCWriteReport {
        if inhibit && !SMCSafetyPolicy.mayInhibitAdapter(percent: currentPercent) {
            return SMCWriteReport(
                success: false,
                outcomes: [],
                errorMessage: SMCSafetyPolicy.adapterRefusalMessage(percent: currentPercent),
                stateAfter: readChargingState(transport: transport)
            )
        }

        let profile = probeCapabilityProfile(transport: transport)
        let requiredWrites = adapterPayloads(inhibit: inhibit, profile: profile)
        guard !requiredWrites.isEmpty else {
            return SMCWriteReport(
                success: false,
                outcomes: [],
                errorMessage: "Ключи управления адаптером (CHIE / CH0I) не найдены.",
                stateAfter: readChargingState(transport: transport)
            )
        }

        var lastOutcomes: [SMCWriteKeyOutcome] = []
        var lastState: SMCChargingState?

        for attempt in 0...max(0, maxRetries) {
            if attempt > 0 { usleep(50_000) }

            let (openKr, conn) = transport.open()
            guard openKr == kIOReturnSuccess, conn != 0 else {
                return SMCWriteReport(
                    success: false,
                    outcomes: lastOutcomes,
                    errorMessage: "Не удалось открыть AppleSMC (kr=0x\(String(UInt32(bitPattern: openKr), radix: 16)))",
                    stateAfter: nil
                )
            }

            var outcomes: [SMCWriteKeyOutcome] = []
            for (key, payload) in requiredWrites {
                outcomes.append(transport.writeKey(handle: conn, name: key, bytes: payload))
            }
            transport.close(conn)

            let stateAfter = readChargingState(transport: transport)
            lastOutcomes = outcomes
            lastState = stateAfter

            let allWritesOK = outcomes.allSatisfy(\.success)
            let readBackOK = confirmAdapterReadBack(
                inhibit: inhibit,
                requiredKeys: requiredWrites.map(\.0),
                stateAfter: stateAfter
            )

            if allWritesOK && readBackOK {
                return SMCWriteReport(
                    success: true,
                    outcomes: outcomes,
                    errorMessage: nil,
                    stateAfter: stateAfter
                )
            }

            if outcomes.contains(where: { $0.kernReturn == kIOReturnNotPrivilegedValue }) {
                break
            }
        }

        // Rollback partial adapter inhibit so Mac is never left cut off from AC power on partial failure.
        var didRollback = false
        if inhibit && lastOutcomes.contains(where: \.success) {
            let clearPayloads = adapterPayloads(inhibit: false, profile: profile)
            let (openKr, conn) = transport.open()
            if openKr == kIOReturnSuccess, conn != 0 {
                for (key, payload) in clearPayloads {
                    _ = transport.writeKey(handle: conn, name: key, bytes: payload)
                }
                transport.close(conn)
                lastState = readChargingState(transport: transport)
                didRollback = true
            }
        }

        let anyNotPrivileged = lastOutcomes.contains { $0.kernReturn == kIOReturnNotPrivilegedValue }
        let failedKeys = lastOutcomes.filter { !$0.success }.map(\.key)
        let errorMsg: String
        if anyNotPrivileged {
            errorMsg = "AppleSMC отклонил запись (kIOReturnNotPrivileged 0xe00002c1). Нужны права администратора."
        } else if !failedKeys.isEmpty {
            errorMsg = "Частичный сбой записи ключей адаптера (\(failedKeys.joined(separator: ", ")))\(didRollback ? " — выполнен откат" : "")."
        } else {
            errorMsg = "Чтение AppleSMC после записи не подтвердило состояние адаптера\(didRollback ? " — выполнен откат" : "")."
        }

        return SMCWriteReport(
            success: false,
            outcomes: lastOutcomes,
            errorMessage: errorMsg,
            stateAfter: lastState,
            rolledBack: didRollback
        )
    }

    private static func chargingPayloads(inhibit: Bool, profile: SMCCapabilityProfile) -> [(String, [UInt8])] {
        var writes: [(String, [UInt8])] = []
        if profile.chargingKeys.contains("CHTE") {
            writes.append(("CHTE", inhibit ? [0x01, 0x00, 0x00, 0x00] : [0x00, 0x00, 0x00, 0x00]))
        }
        if profile.chargingKeys.contains("CH0B") {
            writes.append(("CH0B", inhibit ? [0x02] : [0x00]))
        }
        if profile.chargingKeys.contains("CH0C") {
            writes.append(("CH0C", inhibit ? [0x02] : [0x00]))
        }
        // When re-enabling charging, ALWAYS clear adapter inhibit keys too so charging cannot stay stuck.
        if !inhibit {
            writes.append(contentsOf: adapterPayloads(inhibit: false, profile: profile))
        }
        return writes
    }

    private static func adapterPayloads(inhibit: Bool, profile: SMCCapabilityProfile) -> [(String, [UInt8])] {
        var writes: [(String, [UInt8])] = []
        if profile.adapterKeys.contains("CHIE") {
            writes.append(("CHIE", inhibit ? [0x08] : [0x00]))
        }
        if profile.adapterKeys.contains("CH0I") {
            writes.append(("CH0I", inhibit ? [0x01] : [0x00]))
        }
        return writes
    }

    private static func confirmChargingReadBack(
        inhibit: Bool,
        requiredKeys: [String],
        stateAfter: SMCChargingState
    ) -> Bool {
        guard stateAfter.openError == nil else { return false }
        let byKey = Dictionary(uniqueKeysWithValues: stateAfter.keys.map { ($0.key, $0) })
        if !inhibit {
            guard !stateAfter.chargingInhibited && !stateAfter.adapterInhibited else { return false }
            return requiredKeys.allSatisfy { key in
                (byKey[key]?.rawBytes.first ?? 1) == 0
            }
        } else {
            guard stateAfter.chargingInhibited else { return false }
            return requiredKeys.allSatisfy { key in
                (byKey[key]?.rawBytes.first ?? 0) != 0
            }
        }
    }

    private static func confirmAdapterReadBack(
        inhibit: Bool,
        requiredKeys: [String],
        stateAfter: SMCChargingState
    ) -> Bool {
        guard stateAfter.openError == nil else { return false }
        guard stateAfter.adapterInhibited == inhibit else { return false }
        let byKey = Dictionary(uniqueKeysWithValues: stateAfter.keys.map { ($0.key, $0) })
        return requiredKeys.allSatisfy { key in
            let byte = byKey[key]?.rawBytes.first ?? 0
            return inhibit ? (byte != 0) : (byte == 0)
        }
    }

    /// Fan speeds in RPM. Read-only, and empty on Macs without fans.
    public static func readFanSpeeds(transport: SMCTransport = LiveSMCTransport()) -> [Int] {
        let (kr, conn) = transport.open()
        guard kr == kIOReturnSuccess, conn != 0 else { return [] }
        defer { transport.close(conn) }
        var speeds: [Int] = []
        for index in 0..<4 {
            let snap = transport.readKey(handle: conn, name: "F\(index)Ac")
            guard snap.exists, let rpm = decodeRPM(type: snap.dataType, bytes: snap.rawBytes) else { break }
            speeds.append(rpm)
        }
        return speeds
    }

    /// Apple Silicon reports `flt ` (little-endian Float), Intel Macs report `fpe2` (big-endian 14.2 fixed point).
    static func decodeRPM(type: String, bytes: [UInt8]) -> Int? {
        let value: Double
        switch type.trimmingCharacters(in: .whitespaces) {
        case "flt" where bytes.count == 4:
            let raw = UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24
            value = Double(Float(bitPattern: raw))
        case "fpe2" where bytes.count == 2:
            value = Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1])) / 4.0
        default:
            return nil
        }
        guard value.isFinite, (0...20_000).contains(value) else { return nil }
        return Int(value.rounded())
    }
}
