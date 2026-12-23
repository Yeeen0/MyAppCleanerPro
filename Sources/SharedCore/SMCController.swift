import Foundation
import IOKit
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

public struct SMCWriteKeyOutcome: Codable, Equatable, Sendable {
    public let key: String
    public let attemptedBytesHex: String
    public let success: Bool
    public let kernReturn: Int32
    public let kernReturnHex: String
    public let smcResult: UInt8
    public let message: String
}

public struct SMCWriteReport: Codable, Equatable, Sendable {
    public let success: Bool
    public let outcomes: [SMCWriteKeyOutcome]
    public let errorMessage: String?
    public let stateAfter: SMCChargingState?

    public init(
        success: Bool,
        outcomes: [SMCWriteKeyOutcome],
        errorMessage: String?,
        stateAfter: SMCChargingState?
    ) {
        self.success = success
        self.outcomes = outcomes
        self.errorMessage = errorMessage
        self.stateAfter = stateAfter
    }
}

public enum SMCController {
    public static let trackedKeys = ["CHTE", "CH0B", "CH0C", "CHIE", "CH0I", "ACLC"]
    private static let kIOReturnNotPrivilegedValue: Int32 = Int32(bitPattern: 0xe00002c1)

    public static func readChargingState() -> SMCChargingState {
        var conn: io_connect_t = 0
        let openKr = smc_open(&conn)
        guard openKr == kIOReturnSuccess, conn != 0 else {
            return SMCChargingState(
                keys: [],
                chargingInhibited: false,
                adapterInhibited: false,
                supportedMethods: [],
                openError: "Не удалось открыть AppleSMC (kr=0x\(String(UInt32(bitPattern: openKr), radix: 16)))"
            )
        }
        defer { smc_close(conn) }

        var snapshots: [SMCKeySnapshot] = []
        var byKey: [String: SMCKeySnapshot] = [:]

        for key in trackedKeys {
            let snap = readKey(conn: conn, name: key)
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

    public static func setMagSafeLED(_ mode: MagSafeLEDMode) -> SMCWriteReport {
        var conn: io_connect_t = 0
        let openKr = smc_open(&conn)
        guard openKr == kIOReturnSuccess, conn != 0 else {
            return SMCWriteReport(
                success: false,
                outcomes: [],
                errorMessage: "Не удалось открыть AppleSMC (kr=0x\(String(UInt32(bitPattern: openKr), radix: 16)))",
                stateAfter: nil
            )
        }
        defer { smc_close(conn) }

        let aclcSnap = readKey(conn: conn, name: "ACLC")
        guard aclcSnap.exists && aclcSnap.dataSize == 1 else {
            return SMCWriteReport(
                success: false,
                outcomes: [],
                errorMessage: "Ключ MagSafe LED (ACLC) не найден на этом Mac.",
                stateAfter: readChargingState()
            )
        }

        let outcome = writeKey(conn: conn, name: "ACLC", bytes: [mode.smcByte])
        smc_close(conn)
        conn = 0
        let stateAfter = readChargingState()
        let errorMsg: String?
        if outcome.success {
            errorMsg = nil
        } else if outcome.kernReturn == kIOReturnNotPrivilegedValue {
            errorMsg = "AppleSMC отклонил запись ACLC (kIOReturnNotPrivileged 0xe00002c1). Нужны права администратора."
        } else {
            errorMsg = "Не удалось изменить цвет индикатора MagSafe (ACLC)."
        }

        return SMCWriteReport(
            success: outcome.success,
            outcomes: [outcome],
            errorMessage: errorMsg,
            stateAfter: stateAfter
        )
    }

    public static func setChargingInhibited(_ inhibit: Bool) -> SMCWriteReport {
        var conn: io_connect_t = 0
        let openKr = smc_open(&conn)
        guard openKr == kIOReturnSuccess, conn != 0 else {
            return SMCWriteReport(
                success: false,
                outcomes: [],
                errorMessage: "Не удалось открыть AppleSMC (kr=0x\(String(UInt32(bitPattern: openKr), radix: 16)))",
                stateAfter: nil
            )
        }
        defer { smc_close(conn) }

        var outcomes: [SMCWriteKeyOutcome] = []
        var writes: [(String, [UInt8])] = []

        let chteSnap = readKey(conn: conn, name: "CHTE")
        if chteSnap.exists && chteSnap.dataSize == 4 {
            writes.append(("CHTE", inhibit ? [0x01, 0x00, 0x00, 0x00] : [0x00, 0x00, 0x00, 0x00]))
        }

        let ch0bSnap = readKey(conn: conn, name: "CH0B")
        if ch0bSnap.exists && ch0bSnap.dataSize == 1 {
            writes.append(("CH0B", inhibit ? [0x02] : [0x00]))
        }

        let ch0cSnap = readKey(conn: conn, name: "CH0C")
        if ch0cSnap.exists && ch0cSnap.dataSize == 1 {
            writes.append(("CH0C", inhibit ? [0x02] : [0x00]))
        }

        // When re-enabling charging, always clear adapter inhibit flags too so charging cannot stay stuck.
        if !inhibit {
            let chieSnap = readKey(conn: conn, name: "CHIE")
            if chieSnap.exists && chieSnap.dataSize == 1 {
                writes.append(("CHIE", [0x00]))
            }
            let ch0iSnap = readKey(conn: conn, name: "CH0I")
            if ch0iSnap.exists && ch0iSnap.dataSize == 1 {
                writes.append(("CH0I", [0x00]))
            }
        }

        var anySuccess = false
        var anyNotPrivileged = false

        for (key, payload) in writes {
            let outcome = writeKey(conn: conn, name: key, bytes: payload)
            outcomes.append(outcome)
            if outcome.success {
                anySuccess = true
            }
            if outcome.kernReturn == kIOReturnNotPrivilegedValue {
                anyNotPrivileged = true
            }
        }

        smc_close(conn)
        conn = 0
        let stateAfter = readChargingState()

        var errorMsg: String?
        if writes.isEmpty {
            errorMsg = "На этом Mac не найдены поддерживаемые SMC-ключи управления зарядкой."
        } else if !anySuccess {
            if anyNotPrivileged {
                errorMsg = "AppleSMC отклонил запись (kIOReturnNotPrivileged 0xe00002c1). Требуются права администратора или фоновый сервис."
            } else {
                errorMsg = "Не удалось записать SMC-ключи зарядки. Проверьте диагностику."
            }
        }

        return SMCWriteReport(
            success: anySuccess,
            outcomes: outcomes,
            errorMessage: errorMsg,
            stateAfter: stateAfter
        )
    }

    public static func setAdapterInhibited(_ inhibit: Bool, currentPercent: Int?) -> SMCWriteReport {
        if inhibit && !SMCSafetyPolicy.mayInhibitAdapter(percent: currentPercent) {
            return SMCWriteReport(
                success: false,
                outcomes: [],
                errorMessage: SMCSafetyPolicy.adapterRefusalMessage(percent: currentPercent),
                stateAfter: readChargingState()
            )
        }

        var conn: io_connect_t = 0
        let openKr = smc_open(&conn)
        guard openKr == kIOReturnSuccess, conn != 0 else {
            return SMCWriteReport(
                success: false,
                outcomes: [],
                errorMessage: "Не удалось открыть AppleSMC (kr=0x\(String(UInt32(bitPattern: openKr), radix: 16)))",
                stateAfter: nil
            )
        }
        defer { smc_close(conn) }

        var outcomes: [SMCWriteKeyOutcome] = []
        var anySuccess = false
        var anyNotPrivileged = false

        let chieSnap = readKey(conn: conn, name: "CHIE")
        if chieSnap.exists && chieSnap.dataSize == 1 {
            let outcome = writeKey(conn: conn, name: "CHIE", bytes: inhibit ? [0x08] : [0x00])
            outcomes.append(outcome)
            if outcome.success { anySuccess = true }
            if outcome.kernReturn == kIOReturnNotPrivilegedValue { anyNotPrivileged = true }
        }

        let ch0iSnap = readKey(conn: conn, name: "CH0I")
        if ch0iSnap.exists && ch0iSnap.dataSize == 1 {
            let outcome = writeKey(conn: conn, name: "CH0I", bytes: inhibit ? [0x01] : [0x00])
            outcomes.append(outcome)
            if outcome.success { anySuccess = true }
            if outcome.kernReturn == kIOReturnNotPrivilegedValue { anyNotPrivileged = true }
        }

        smc_close(conn)
        conn = 0
        let stateAfter = readChargingState()

        var errorMsg: String?
        if outcomes.isEmpty {
            errorMsg = "Ключи управления адаптером (CHIE / CH0I) не найдены."
        } else if !anySuccess {
            errorMsg = anyNotPrivileged
                ? "AppleSMC отклонил запись (kIOReturnNotPrivileged 0xe00002c1). Нужны права администратора."
                : "Не удалось переключить питание от адаптера."
        }

        return SMCWriteReport(
            success: anySuccess,
            outcomes: outcomes,
            errorMessage: errorMsg,
            stateAfter: stateAfter
        )
    }

    /// Fan speeds in RPM. Read-only, and empty on Macs without fans.
    public static func readFanSpeeds() -> [Int] {
        var conn: io_connect_t = 0
        guard smc_open(&conn) == kIOReturnSuccess, conn != 0 else { return [] }
        defer { smc_close(conn) }
        var speeds: [Int] = []
        for index in 0..<4 {
            let snap = readKey(conn: conn, name: "F\(index)Ac")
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

    private static func readKey(conn: io_connect_t, name: String) -> SMCKeySnapshot {
        var result = SMCReadResult()
        let rc = name.withCString { ptr in
            smc_read_key(conn, ptr, &result)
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

    private static func writeKey(conn: io_connect_t, name: String, bytes: [UInt8]) -> SMCWriteKeyOutcome {
        var kr: Int32 = 0
        var smcRes: UInt8 = 0
        let rc = name.withCString { keyPtr in
            bytes.withUnsafeBufferPointer { bufPtr in
                smc_write_key(conn, keyPtr, bufPtr.baseAddress, UInt32(bytes.count), &kr, &smcRes)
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
        if kr == kIOReturnNotPrivilegedValue {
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
}
