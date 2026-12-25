import Foundation

public enum RosettaFindingKind: String, CaseIterable, Codable, Sendable {
    case app = "Приложение"
    case nestedBinary = "Вложенный бинарник / плагин"
    case systemPlugin = "Системный плагин"
    case launchExecutable = "Фоновый процесс (LaunchItem)"
}

public struct RosettaAuditFinding: Identifiable, Equatable, Sendable {
    public var id: String { url.standardizedFileURL.path }
    public let name: String
    public let parentName: String?
    public let url: URL
    public let kind: RosettaFindingKind
    public let architecture: AppArchitecture
    /// Informational size of the x86_64 slice (for Universal binaries) or file size (for Intel-only binaries).
    public let intelBytes: Int64

    public var requiresRosetta: Bool { architecture == .intelRosetta }

    public init(
        name: String,
        parentName: String? = nil,
        url: URL,
        kind: RosettaFindingKind,
        architecture: AppArchitecture,
        intelBytes: Int64
    ) {
        self.name = name
        self.parentName = parentName
        self.url = url
        self.kind = kind
        self.architecture = architecture
        self.intelBytes = intelBytes
    }
}

public struct RosettaAuditReport: Equatable, Sendable {
    public let intelOnly: [RosettaAuditFinding]
    public let universalWithIntel: [RosettaAuditFinding]

    public var totalIntelOnlyCount: Int { intelOnly.count }
    public var totalUniversalIntelBytes: Int64 { universalWithIntel.reduce(0) { $0 + $1.intelBytes } }

    public static let empty = RosettaAuditReport(intelOnly: [], universalWithIntel: [])

    public init(intelOnly: [RosettaAuditFinding], universalWithIntel: [RosettaAuditFinding]) {
        self.intelOnly = intelOnly
        self.universalWithIntel = universalWithIntel
    }
}

/// Strictly read-only Intel / Rosetta 2 architecture auditor across apps, nested helpers/plugins,
/// system plugins, and launchd executables. Never strips universal binaries (which would break code signing).
public enum RosettaAuditor {
    private static let nestedBundleSubdirs = [
        "Contents/Helpers",
        "Contents/PlugIns",
        "Contents/XPCServices",
        "Contents/Library/LoginItems"
    ]

    public static func audit(
        apps: [InstalledAppItem],
        pluginDirs: [String]? = nil,
        launchPlistDirs: [String]? = nil,
        isCancelled: (@Sendable () -> Bool)? = nil
    ) -> RosettaAuditReport {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        var intelOnly: [RosettaAuditFinding] = []
        var universalWithIntel: [RosettaAuditFinding] = []
        var seen = Set<String>()

        func inspectBinary(url: URL, name: String, parentName: String?, kind: RosettaFindingKind, totalBundleBytes: Int64? = nil) {
            let std = url.standardizedFileURL.path
            guard seen.insert(std).inserted else { return }
            let slices = MachOInspector.slices(at: url)
            guard !slices.isEmpty else { return }
            let arch = MachOInspector.architecture(of: slices)
            let x86Size = slices.filter { $0.cpu == .x86_64 }.reduce(Int64(0)) { $0 + $1.sizeBytes }
            switch arch {
            case .intelRosetta:
                intelOnly.append(RosettaAuditFinding(
                    name: name,
                    parentName: parentName,
                    url: url,
                    kind: kind,
                    architecture: .intelRosetta,
                    intelBytes: totalBundleBytes ?? x86Size
                ))
            case .universal:
                if x86Size > 0 {
                    universalWithIntel.append(RosettaAuditFinding(
                        name: name,
                        parentName: parentName,
                        url: url,
                        kind: kind,
                        architecture: .universal,
                        intelBytes: x86Size
                    ))
                }
            case .appleSilicon, .unknown:
                break
            }
        }

        func mainExecutable(ofBundle bundleURL: URL) -> URL? {
            let plistURL = bundleURL.appendingPathComponent("Contents/Info.plist")
            guard let data = try? Data(contentsOf: plistURL),
                  let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let exec = plist["CFBundleExecutable"] as? String else { return nil }
            let url = bundleURL.appendingPathComponent("Contents/MacOS").appendingPathComponent(exec)
            return fm.fileExists(atPath: url.path) ? url : nil
        }

        // 1. Installed apps + nested helpers/plugins/XPC/LoginItems
        for app in apps where !app.isSystemApp {
            if isCancelled?() == true { break }
            if app.architecture == .intelRosetta {
                if seen.insert(app.url.standardizedFileURL.path).inserted {
                    intelOnly.append(RosettaAuditFinding(
                        name: app.name,
                        parentName: nil,
                        url: app.url,
                        kind: .app,
                        architecture: .intelRosetta,
                        intelBytes: app.appBundleBytes
                    ))
                }
            } else if app.architecture == .universal {
                if let exec = mainExecutable(ofBundle: app.url) {
                    inspectBinary(url: exec, name: app.name, parentName: nil, kind: .app)
                }
            }

            // Inspect nested helpers, appex, XPC services, login items inside the bundle
            for rel in nestedBundleSubdirs {
                let dir = app.url.appendingPathComponent(rel)
                guard let kids = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
                for kid in kids {
                    if isCancelled?() == true { break }
                    if let nestedExec = mainExecutable(ofBundle: kid) {
                        let slices = MachOInspector.slices(at: nestedExec)
                        if MachOInspector.architecture(of: slices) == .intelRosetta {
                            inspectBinary(url: nestedExec, name: kid.lastPathComponent, parentName: app.name, kind: .nestedBinary)
                        }
                    } else {
                        let slices = MachOInspector.slices(at: kid)
                        if MachOInspector.architecture(of: slices) == .intelRosetta {
                            inspectBinary(url: kid, name: kid.lastPathComponent, parentName: app.name, kind: .nestedBinary)
                        }
                    }
                }
            }
        }

        // 2. Third-party system & user plugins
        let resolvedPluginDirs = pluginDirs ?? [
            "\(home)/Library/QuickLook",
            "/Library/QuickLook",
            "\(home)/Library/Audio/Plug-Ins/Components",
            "/Library/Audio/Plug-Ins/Components",
            "\(home)/Library/Internet Plug-Ins",
            "/Library/Internet Plug-Ins",
            "\(home)/Library/PreferencePanes",
            "/Library/PreferencePanes"
        ]
        for dir in resolvedPluginDirs {
            if isCancelled?() == true { break }
            guard let items = try? fm.contentsOfDirectory(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            for item in items {
                guard let exec = mainExecutable(ofBundle: item) else { continue }
                let slices = MachOInspector.slices(at: exec)
                if MachOInspector.architecture(of: slices) == .intelRosetta {
                    inspectBinary(url: exec, name: item.lastPathComponent, parentName: URL(fileURLWithPath: dir).lastPathComponent, kind: .systemPlugin)
                }
            }
        }

        // 3. Third-party LaunchAgents / LaunchDaemons executables
        let resolvedLaunchDirs = launchPlistDirs ?? [
            "\(home)/Library/LaunchAgents",
            "/Library/LaunchAgents",
            "/Library/LaunchDaemons"
        ]
        for dir in resolvedLaunchDirs {
            if isCancelled?() == true { break }
            guard let plists = try? fm.contentsOfDirectory(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            for plistURL in plists where plistURL.pathExtension.lowercased() == "plist" {
                guard let data = try? Data(contentsOf: plistURL),
                      let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { continue }
                let label = (dict["Label"] as? String) ?? plistURL.deletingPathExtension().lastPathComponent
                let prog = (dict["Program"] as? String) ?? (dict["ProgramArguments"] as? [String])?.first
                guard let prog, prog.hasPrefix("/"), fm.fileExists(atPath: prog) else { continue }
                if LaunchItemPolicy.origin(label: label, executable: prog) == .system { continue }
                let execURL = URL(fileURLWithPath: prog)
                let slices = MachOInspector.slices(at: execURL)
                if MachOInspector.architecture(of: slices) == .intelRosetta {
                    inspectBinary(url: execURL, name: label, parentName: plistURL.lastPathComponent, kind: .launchExecutable)
                }
            }
        }

        return RosettaAuditReport(
            intelOnly: intelOnly.sorted { $0.intelBytes > $1.intelBytes },
            universalWithIntel: universalWithIntel.sorted { $0.intelBytes > $1.intelBytes }
        )
    }
}
