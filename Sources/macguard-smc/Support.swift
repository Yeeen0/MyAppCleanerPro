import Foundation
import Darwin
import SharedCore

func makeEncoder() -> JSONEncoder {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    return encoder
}

func makeDecoder() -> JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return decoder
}

func printJSON<T: Encodable>(_ value: T) {
    if let data = try? makeEncoder().encode(value) {
        print(String(decoding: data, as: UTF8.self))
    }
}

func printError(_ text: String) {
    FileHandle.standardError.write(Data((text + "\n").utf8))
}

func runTool(_ executable: String, _ args: [String], timeoutSeconds: TimeInterval = 15.0) -> Int32 {
    ProcessRunner.run(executable, args, timeout: timeoutSeconds).exitCode
}

/// Reads the shared config. Returns nil when the file is missing or was caught in the middle of a write.
func readConfig() -> BatteryLimitConfig? {
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: AppPaths.configPath)) else { return nil }
    return (try? makeDecoder().decode(BatteryLimitConfig.self, from: data))?.clamped()
}

/// The folder belongs to root while the file is writable by the app, so it is updated in place.
func saveConfig(_ config: BatteryLimitConfig) {
    guard let data = try? makeEncoder().encode(config.clamped()) else { return }
    try? data.write(to: URL(fileURLWithPath: AppPaths.configPath), options: [])
    chmod(AppPaths.configPath, 0o666)
}

func loadDaemonStatus() -> BatteryDaemonStatus? {
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: AppPaths.statusPath)) else { return nil }
    return try? makeDecoder().decode(BatteryDaemonStatus.self, from: data)
}

func saveDaemonStatus(_ status: BatteryDaemonStatus) {
    guard let data = try? makeEncoder().encode(status) else { return }
    try? data.write(to: URL(fileURLWithPath: AppPaths.statusPath), options: .atomic)
    chmod(AppPaths.statusPath, 0o644)
}
