/// Single source of truth for versions.
///
/// `current` is the UI/bundle version (`Scripts/bundle_app.sh` reads it for both Info.plist files).
/// `daemonProtocolVersion` is bumped ONLY when the root daemon protocol or safety behavior changes,
/// so routine UI patches never force the user to reinstall the daemon with an admin password.
public enum AppVersion {
    public static let current = "3.1.2"
    public static let daemonProtocolVersion = "2"
}
