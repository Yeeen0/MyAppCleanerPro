/// Single source of truth for the version.
///
/// The UI compares it with the running daemon and offers an update when they differ, and
/// `Scripts/bundle_app.sh` reads it from here for both Info.plist files (3.0.0 becomes build 300).
public enum AppVersion {
    public static let current = "3.1.2"
}
