import Foundation
import Darwin

/// Single safe entry point for every child process in the app.
///
/// Guarantees that used to be re-implemented (and sometimes missed) at each call site:
/// - output is drained on a background queue while the child runs, so a full 64 KB pipe can never deadlock;
/// - every call has a timeout, after which the child gets SIGTERM and then SIGKILL;
/// - a failed launch is reported as a result instead of crashing in `waitUntilExit()`.
public enum ProcessRunner {
    public struct Result: Sendable {
        public let launched: Bool
        public let timedOut: Bool
        public let exitCode: Int32
        public let stdout: String
        public let stderr: String

        public init(launched: Bool, timedOut: Bool, exitCode: Int32, stdout: String, stderr: String) {
            self.launched = launched
            self.timedOut = timedOut
            self.exitCode = exitCode
            self.stdout = stdout
            self.stderr = stderr
        }

        public var succeeded: Bool { launched && !timedOut && exitCode == 0 }
    }

    private final class OutputBox: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()

        func store(_ value: Data) {
            lock.lock()
            data = value
            lock.unlock()
        }

        var text: String {
            lock.lock()
            defer { lock.unlock() }
            return String(decoding: data, as: UTF8.self)
        }
    }

    @discardableResult
    public static func run(
        _ executable: String,
        _ arguments: [String] = [],
        timeout: TimeInterval = 15,
        captureOutput: Bool = false
    ) -> Result {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice

        let outBox = OutputBox()
        let errBox = OutputBox()
        let readers = DispatchGroup()
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }

        var outPipe: Pipe?
        var errPipe: Pipe?
        if captureOutput {
            let o = Pipe()
            let e = Pipe()
            process.standardOutput = o
            process.standardError = e
            outPipe = o
            errPipe = e
        } else {
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
        }

        do {
            try process.run()
        } catch {
            return Result(launched: false, timedOut: false, exitCode: -1, stdout: "", stderr: error.localizedDescription)
        }

        for (pipe, box) in [(outPipe, outBox), (errPipe, errBox)] {
            guard let handle = pipe?.fileHandleForReading else { continue }
            let descriptor = handle.fileDescriptor
            readers.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                box.store(drain(descriptor: descriptor))
                readers.leave()
            }
        }

        var timedOut = false
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            process.terminate()
            if exited.wait(timeout: .now() + 1.0) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                _ = exited.wait(timeout: .now() + 1.0)
            }
        }
        // A grandchild may keep the write end open, so never wait for EOF without a limit.
        _ = readers.wait(timeout: .now() + 2.0)

        let code = process.isRunning ? -2 : process.terminationStatus
        return withExtendedLifetime((outPipe, errPipe)) {
            Result(
                launched: true,
                timedOut: timedOut,
                exitCode: timedOut ? -2 : code,
                stdout: outBox.text,
                stderr: errBox.text
            )
        }
    }

    private static func drain(descriptor: Int32) -> Data {
        var collected = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let n = read(descriptor, &buffer, buffer.count)
            if n > 0 {
                collected.append(contentsOf: buffer[0..<n])
            } else if n < 0 && errno == EINTR {
                continue
            } else {
                return collected
            }
        }
    }

    // MARK: - Administrator commands

    public static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Builds the AppleScript source that runs `shellCommand` behind the system password prompt.
    public static func administratorScript(for shellCommand: String) -> String {
        let escaped = shellCommand
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "do shell script \"\(escaped)\" with administrator privileges"
    }

    /// Escapes a literal path so it can be passed to `pkill -f`, which expects a regular expression.
    /// Without this, "/Applications/Notepad++.app/" silently matched nothing.
    public static func pkillPattern(forPath path: String) -> String {
        let special: Set<Character> = ["\\", ".", "+", "*", "?", "(", ")", "[", "]", "{", "}", "^", "$", "|"]
        var out = ""
        for ch in path {
            if special.contains(ch) { out.append("\\") }
            out.append(ch)
        }
        return out
    }
}
