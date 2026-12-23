import Foundation

public enum FinderHiddenFilesHelper {
    /// Reads Finder's preference in-process. It used to launch `/usr/bin/defaults` on the main thread at startup.
    public static func isShowingHiddenFiles() -> Bool {
        #if os(macOS)
        let domain = "com.apple.finder" as CFString
        CFPreferencesAppSynchronize(domain)
        let value = CFPreferencesCopyAppValue("AppleShowAllFiles" as CFString, domain)
        return isTrue(value)
        #else
        return false
        #endif
    }

    /// Finder stores a Bool, a number or one of several strings depending on who wrote the key.
    static func isTrue(_ value: Any?) -> Bool {
        if let number = value as? NSNumber { return number.boolValue }
        guard let text = value as? String else { return false }
        return ["1", "true", "yes"].contains(text.lowercased())
    }

    public static func setShowingHiddenFiles(_ show: Bool) {
        ProcessRunner.run(
            "/usr/bin/defaults",
            ["write", "com.apple.finder", "AppleShowAllFiles", "-bool", show ? "true" : "false"],
            timeout: 5
        )
        ProcessRunner.run("/usr/bin/killall", ["Finder"], timeout: 5)
    }
}
