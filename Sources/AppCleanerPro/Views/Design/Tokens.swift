import SwiftUI
import AppKit
import SharedCore

/// Canonical sRGB palette for AppCleaner Pro v4.0 ("Срез").
/// Cool studio paper in Light Mode, deep graphite in Dark Mode, anodized cobalt for actions,
/// mint for verified facts, warm amber for manual review, violet for user projects.
public struct AppPalette: Sendable {
    public let canvas: Color
    public let panel: Color
    public let sidebarSolid: Color
    public let ink: Color
    public let muted: Color
    public let hairline: Color
    public let actionInk: Color
    public let actionFill: Color
    public let selection: Color
    public let evidence: Color
    public let review: Color
    public let personal: Color
    public let irreversible: Color
    public let plot: [Color]
    public let plotOnFillInk: Color

    public static func resolve(scheme: ColorScheme, contrast: ColorSchemeContrast = .standard) -> AppPalette {
        switch scheme {
        case .dark:
            return AppPalette(
                canvas: Color(srgbHex: 0x16191E),
                panel: Color(srgbHex: 0x21252C),
                sidebarSolid: Color(srgbHex: 0x1B2029),
                ink: Color(srgbHex: 0xF2F5FA),
                muted: Color(srgbHex: contrast == .increased ? 0xCFD8E5 : 0xAFBAC9),
                hairline: Color(srgbHex: contrast == .increased ? 0x5A6475 : 0x353B45),
                actionInk: Color(srgbHex: 0x88B6FF),
                actionFill: Color(srgbHex: 0x2265CC),
                selection: Color(srgbHex: 0x243C5C),
                evidence: Color(srgbHex: 0x62DDC4),
                review: Color(srgbHex: 0xFFBF6C),
                personal: Color(srgbHex: 0xC7AAFF),
                irreversible: Color(srgbHex: 0xFF9399),
                plot: [
                    Color(srgbHex: 0x306BCD),
                    Color(srgbHex: 0x77ACF3),
                    Color(srgbHex: 0x48B4AE),
                    Color(srgbHex: 0x9C93DA),
                    Color(srgbHex: 0xA1AEC3)
                ],
                plotOnFillInk: Color(srgbHex: 0x10233B)
            )
        default:
            return AppPalette(
                canvas: Color(srgbHex: 0xF6F7F9),
                panel: Color(srgbHex: 0xFFFFFF),
                sidebarSolid: Color(srgbHex: 0xE9EEF5),
                ink: Color(srgbHex: 0x19212B),
                muted: Color(srgbHex: contrast == .increased ? 0x3A4554 : 0x566374),
                hairline: Color(srgbHex: contrast == .increased ? 0x99A5B5 : 0xDFE4EB),
                actionInk: Color(srgbHex: 0x185AC7),
                actionFill: Color(srgbHex: 0x185AC7),
                selection: Color(srgbHex: 0xE4EEFF),
                evidence: Color(srgbHex: 0x006D62),
                review: Color(srgbHex: 0x895000),
                personal: Color(srgbHex: 0x7040AD),
                irreversible: Color(srgbHex: 0xB42330),
                plot: [
                    Color(srgbHex: 0x2265CC),
                    Color(srgbHex: 0x6DA4EF),
                    Color(srgbHex: 0x59C6B8),
                    Color(srgbHex: 0xA39ADC),
                    Color(srgbHex: 0xB1BDCD)
                ],
                plotOnFillInk: Color(srgbHex: 0x10233B)
            )
        }
    }

    public func plotColor(at index: Int) -> Color {
        guard !plot.isEmpty else { return actionFill }
        return plot[abs(index) % plot.count]
    }
}

public extension Color {
    init(srgbHex hex: UInt32, alpha: Double = 1.0) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue: Double(hex & 0xFF) / 255.0,
            opacity: alpha
        )
    }
}

/// Consistent geometry & typography metrics (4 pt base grid).
public enum DesignMetrics {
    public static let radiusBadge: CGFloat = 6
    public static let radiusRow: CGFloat = 8
    public static let radiusControl: CGFloat = 10
    public static let radiusPanel: CGFloat = 16
    public static let radiusFloating: CGFloat = 20

    public static let sidebarMin: CGFloat = 220
    public static let sidebarCompactIdeal: CGFloat = 236
    public static let sidebarMax: CGFloat = 310

    public static let heroNumberFont = Font.system(size: 48, weight: .semibold).monospacedDigit()
    public static let screenTitleFont = Font.system(size: 28, weight: .bold)
    public static let sectionTitleFont = Font.system(size: 20, weight: .semibold)
    public static let rowTitleFont = Font.system(size: 13, weight: .medium)
    public static let rowBodyFont = Font.system(size: 13, weight: .regular)
    public static let metaFont = Font.system(size: 12, weight: .regular)
    public static let microFont = Font.system(size: 11, weight: .medium)
}

/// Loads curated v4.0 3D ceramic/cobalt/mint RGBA artwork from `Contents/Resources/Artwork/`
/// with cost-bounded `NSCache` and corrupt-`@2x` fallback to `@1x` (`#43`).
final class ArtworkLoader: @unchecked Sendable {
    static let shared = ArtworkLoader()
    private let cache = NSCache<NSString, NSImage>()

    private init() {
        cache.countLimit = 32
        cache.totalCostLimit = 32 * 1024 * 1024 // 32 MB ceiling (`#43`)
    }

    func image(named id: String, from artworkDirectory: URL? = nil, preferRetina: Bool = true) -> NSImage? {
        let key = "\(artworkDirectory?.path ?? "bundle")|\(preferRetina ? "2x" : "1x")|\(id)" as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        let artworkDir: URL
        if let custom = artworkDirectory {
            artworkDir = custom
        } else if let resURL = Bundle.main.resourceURL {
            artworkDir = resURL.appendingPathComponent("Artwork", isDirectory: true)
        } else {
            return nil
        }

        let retina = artworkDir.appendingPathComponent("\(id)@2x.png")
        let base = artworkDir.appendingPathComponent("\(id).png")
        let candidates = preferRetina ? [retina, base] : [base, retina]

        for candidate in candidates {
            guard FileManager.default.fileExists(atPath: candidate.path),
                  let loaded = NSImage(contentsOf: candidate),
                  loaded.size.width > 0, loaded.size.height > 0 else { continue }
            let cost = max(1, Int(loaded.size.width * loaded.size.height * 4))
            cache.setObject(loaded, forKey: key, cost: cost)
            return loaded
        }
        return nil
    }

    func iconResourceName(for choice: AppIconChoice) -> String {
        switch choice {
        case .liquidGlass: return "AppIcon-LiquidGlass"
        case .obsidianPro: return "AppIcon-ObsidianPro"
        case .classicCobalt: return "AppIcon-Classic"
        }
    }

    @MainActor
    func applyAppIcon(choice: AppIconChoice) {
        if let img = image(named: iconResourceName(for: choice)) {
            NSApp.applicationIconImage = img
        }
    }
}

/// Renders a curated 3D ceramic artwork asset with optional subtle hover depth tilt (zero idle CPU).
struct AppArtworkView: View {
    let id: String
    let fallbackSymbol: String
    let size: CGFloat
    var enableHoverTilt: Bool = true

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered: Bool = false

    var body: some View {
        let palette = AppPalette.resolve(scheme: scheme)
        let motionAllowed = enableHoverTilt && !reduceMotion && !ProcessInfo.processInfo.isLowPowerModeEnabled

        Group {
            if let img = ArtworkLoader.shared.image(named: id) {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: size, height: size)
                    .shadow(
                        color: Color.black.opacity(scheme == .dark ? 0.34 : 0.14),
                        radius: isHovered && motionAllowed ? 14 : 8,
                        x: 0,
                        y: isHovered && motionAllowed ? 8 : 4
                    )
                    .rotation3DEffect(
                        .degrees(isHovered && motionAllowed ? 5 : 0),
                        axis: (x: 0.4, y: -0.9, z: 0.0),
                        perspective: 0.55
                    )
                    .scaleEffect(isHovered && motionAllowed ? 1.03 : 1.0)
                    .animation(.spring(duration: 0.24, bounce: 0.14), value: isHovered)
                    .onHover { hovering in
                        if motionAllowed { isHovered = hovering }
                    }
            } else {
                Image(systemName: fallbackSymbol)
                    .font(.system(size: size * 0.46, weight: .medium))
                    .foregroundStyle(palette.actionInk)
                    .frame(width: size, height: size)
                    .background(palette.selection.opacity(0.65), in: RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
            }
        }
        .allowsHitTesting(motionAllowed)
        .accessibilityHidden(true)
    }
}
