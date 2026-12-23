import Foundation

public struct TimeMachineSnapshot: Identifiable, Equatable, Sendable {
    public var id: String { stamp }
    /// Full name, for example `com.apple.TimeMachine.2026-12-22-184412.local`.
    public let name: String
    /// The part that `tmutil deletelocalsnapshots` expects: `2026-12-22-184412`.
    public let stamp: String
    public let date: Date?
}

/// Local snapshots keep deleted files on disk until macOS needs the room, which is why free space may not
/// grow after a cleanup.
public enum TimeMachineSnapshots {
    private static let prefix = "com.apple.TimeMachine."

    /// Only Time Machine snapshots. `com.apple.os.update-*` belong to macOS and are never listed.
    public static func parse(_ output: String) -> [TimeMachineSnapshot] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            let name = line.trimmingCharacters(in: .whitespaces)
            guard name.hasPrefix(prefix) else { return nil }
            let stamp = String(name.dropFirst(prefix.count).prefix(17))
            guard isValidStamp(stamp) else { return nil }
            return TimeMachineSnapshot(name: name, stamp: stamp, date: date(from: stamp))
        }
    }

    /// The stamp becomes an argument of a root command, so nothing but `YYYY-MM-DD-HHMMSS` gets through.
    public static func isValidStamp(_ stamp: String) -> Bool {
        let template = "dddd-dd-dd-dddddd"
        guard stamp.count == template.count else { return false }
        return zip(stamp, template).allSatisfy { char, slot in
            slot == "d" ? (char.isASCII && char.isNumber) : char == slot
        }
    }

    public static func date(from stamp: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return formatter.date(from: stamp)
    }

    public static func list() -> [TimeMachineSnapshot] {
        let result = ProcessRunner.run("/usr/bin/tmutil", ["listlocalsnapshots", "/"], timeout: 15, captureOutput: true)
        return result.succeeded ? parse(result.stdout) : []
    }
}
