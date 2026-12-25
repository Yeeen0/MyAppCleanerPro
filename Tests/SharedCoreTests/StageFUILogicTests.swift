import Foundation
import Darwin
import Testing
@testable import SharedCore

@Suite("Stage F: DiskTreeModel, Treemap memoization, Sunburst, CleanupPlanner & RosettaAuditor")
struct StageFUILogicTests {

    @Test("TreemapAggregator merges tiny tail into Прочее without losing bytes and TreemapLayoutMemo caches geometry")
    func treemapAggregationAndMemoization() {
        var nodes: [DiskTreeNode] = []
        // 3 big nodes (300 MB each) + 30 tiny nodes (1 MB each)
        for i in 0..<3 {
            nodes.append(DiskTreeNode(
                url: URL(fileURLWithPath: "/root/big_\(i)"),
                name: "big_\(i)",
                allocatedBytes: 300_000_000,
                logicalBytes: 300_000_000,
                isDirectory: true, isHidden: false, isHardProtected: false
            ))
        }
        for i in 0..<30 {
            nodes.append(DiskTreeNode(
                url: URL(fileURLWithPath: "/root/tiny_\(i)"),
                name: "tiny_\(i)",
                allocatedBytes: 1_000_000,
                logicalBytes: 1_000_000,
                isDirectory: false, isHidden: false, isHardProtected: false
            ))
        }

        let memo = TreemapLayoutMemo()
        let first = memo.tiles(version: 1, filterKey: "", width: 800, height: 400, nodes: nodes)
        let second = memo.tiles(version: 1, filterKey: "", width: 800, height: 400, nodes: nodes)
        #expect(memo.computeCount == 1)
        #expect(first == second)

        // Tiny tail was collapsed into a single "Прочее" tile preserving total bytes
        let otherTile = first.first {
            if case .other = $0.kind { return true }
            return false
        }
        #expect(otherTile != nil)
        let sumBytes = first.reduce(Int64(0)) { $0 + $1.kind.bytes }
        #expect(sumBytes == 3 * 300_000_000 + 30 * 1_000_000)

        // Changing version triggers a fresh layout calculation
        _ = memo.tiles(version: 2, filterKey: "", width: 800, height: 400, nodes: nodes)
        #expect(memo.computeCount == 2)
    }

    @Test("DiskTreeScanner marks unreadable directory as isUnreadable instead of silent 0 bytes")
    func unreadableDirectoryFlagged() throws {
        let box = try Sandbox()
        let locked = try box.folder("root/Secret")
        try box.write("root/Secret/hidden.bin", bytes: 4096)
        try box.write("root/Open/ok.bin", bytes: 4096)
        #expect(chmod(locked.path, 0o000) == 0)
        defer { _ = chmod(locked.path, 0o755) }

        let result = DiskTreeScanner.scan(at: box.url.appendingPathComponent("root"), includeHidden: true, populateSubchildren: false, cache: nil)
        #expect(!result.isRootUnreadable)
        let secretNode = try #require(result.nodes.first { $0.name == "Secret" })
        #expect(secretNode.isUnreadable)
        let openNode = try #require(result.nodes.first { $0.name == "Open" })
        #expect(!openNode.isUnreadable)
        #expect(openNode.allocatedBytes > 0)
    }

    @Test("SunburstLayout builds valid 2-ring radial segments and resolves hit testing accurately")
    func sunburstLayoutAndHitTest() throws {
        let subA = DiskTreeNode(url: URL(fileURLWithPath: "/r/A/sub1"), name: "sub1", allocatedBytes: 400, logicalBytes: 400, isDirectory: false, isHidden: false, isHardProtected: false)
        let nodeA = DiskTreeNode(url: URL(fileURLWithPath: "/r/A"), name: "A", allocatedBytes: 600, logicalBytes: 600, isDirectory: true, isHidden: false, isHardProtected: false, children: [subA])
        let nodeB = DiskTreeNode(url: URL(fileURLWithPath: "/r/B"), name: "B", allocatedBytes: 400, logicalBytes: 400, isDirectory: false, isHidden: false, isHardProtected: false)

        let segments = SunburstLayout.buildSegments(nodes: [nodeA, nodeB])
        let ring0 = segments.filter { $0.ring == 0 }
        let ring1 = segments.filter { $0.ring == 1 }
        #expect(ring0.count == 2)
        #expect(ring1.count == 1)

        // Hit-test inside inner ring at 3 o'clock (dx = +75, dy = 0 → angle = π/2, inside nodeA [0, 0.6*2π])
        let hit0 = try #require(SunburstLayout.hitTest(dx: 75, dy: 0, centerRadius: 50, ringWidth: 50, segments: segments))
        #expect(hit0.ring == 0)
        #expect(hit0.kind.title == "A")

        // Hit-test inside outer ring at 1 o'clock (dx = +30, dy = -120 → dist ~123 in ring 1 [100, 150])
        let hit1 = try #require(SunburstLayout.hitTest(dx: 30, dy: -120, centerRadius: 50, ringWidth: 50, segments: segments))
        #expect(hit1.ring == 1)
        #expect(hit1.kind.title == "sub1")

        // Center hole returns nil
        #expect(SunburstLayout.hitTest(dx: 10, dy: 10, centerRadius: 50, ringWidth: 50, segments: segments) == nil)
    }

    @Test("CleanupPlanner orders by recovery cost and NEVER auto-selects personal data or unused apps")
    func guidedCleanupPlannerNeverAutoSelectsPersonal() {
        let safeCache = AppInternalDataItem(
            appName: "Chrome", appBundlePath: nil, title: "AI Model", relativePath: "OptGuide",
            url: URL(fileURLWithPath: "/Users/test/Library/Application Support/Google/Chrome/OptGuide"),
            sizeBytes: 2_000_000_000, ageDays: 10, safety: .safeToDelete, explanation: "Safe", kindLabel: "Cache"
        )
        let auditGroup = AppInternalAuditGroup(appName: "Chrome", appBundlePath: nil, rootPaths: [], items: [safeCache])

        let installer = ClutterItem(
            title: "App.dmg", subtitle: "~/Downloads", url: URL(fileURLWithPath: "/Users/test/Downloads/App.dmg"),
            section: .installers, sizeBytes: 1_500_000_000, ageDays: 30, unusedDays: 30,
            category: .mustDelete, verdictReason: "Installer", tags: [], isProtected: false, isSelected: true
        )
        let personalMovie = ClutterItem(
            title: "Vacation.mov", subtitle: "~/Movies", url: URL(fileURLWithPath: "/Users/test/Movies/Vacation.mov"),
            section: .largeFiles, sizeBytes: 20_000_000_000, ageDays: 20, unusedDays: 20,
            category: .review, verdictReason: "Personal video", tags: [], isProtected: false, isSelected: false
        )
        let unusedApp = InstalledAppItem(
            name: "OldApp", bundleID: "com.old.app", version: "1.0",
            url: URL(fileURLWithPath: "/Applications/OldApp.app"),
            architecture: .appleSilicon, isSystemApp: false, isRunning: false,
            isProtected: false, isInDownloads: false, appBundleBytes: 5_000_000_000,
            supportDataBytes: 0, cacheBytes: 0, totalBytes: 5_000_000_000,
            lastUsedDate: nil, dateAdded: nil, useCount: 1, unusedDays: 120, ageDays: 200,
            category: .recommended, verdictReason: "Unused", tags: [], relatedFiles: []
        )

        // Ask for 10 GB: safe (2 GB) + installer (1.5 GB) = 3.5 GB auto-selected; personal 20 GB & app 5 GB stay UNSELECTED!
        let plan = CleanupPlanner.buildPlan(
            targetBytes: 10_000_000_000,
            apps: [unusedApp],
            clutter: [installer, personalMovie],
            audits: [auditGroup]
        )

        #expect(plan.autoSelectedBytes == 3_500_000_000)
        #expect(!plan.reachesTargetAutomatically)
        for manual in plan.candidates(in: .manualPersonalData) {
            #expect(!manual.isAutoSelected)
        }
        #expect(plan.candidates.first?.tier == .regeneratesAutomatically)
    }

    @Test("RosettaAuditor detects Intel-only nested helpers, plugins, and LaunchItem executables read-only")
    func rosettaAuditorDetectsNestedIntelBinaries() throws {
        let box = try Sandbox()

        func thinMachO(cpuType: UInt32) -> Data {
            var data = Data(count: 64)
            // MH_MAGIC_64 (0xFEEDFACF) little-endian
            data[0] = 0xCF; data[1] = 0xFA; data[2] = 0xED; data[3] = 0xFE
            // cputype little-endian
            data[4] = UInt8(cpuType & 0xFF)
            data[5] = UInt8((cpuType >> 8) & 0xFF)
            data[6] = UInt8((cpuType >> 16) & 0xFF)
            data[7] = UInt8((cpuType >> 24) & 0xFF)
            return data
        }

        let x86Data = thinMachO(cpuType: 0x0100_0007)
        let armData = thinMachO(cpuType: 0x0100_000C)

        // ARM64 app with an Intel-only nested helper inside Contents/Helpers
        let appURL = try box.folder("Apps/Hybrid.app")
        try box.write("Apps/Hybrid.app/Contents/MacOS/Hybrid", armData)
        try box.write("Apps/Hybrid.app/Contents/Helpers/LegacyHelper", x86Data)

        // Intel-only plugin bundle
        let pluginPlist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict><key>CFBundleExecutable</key><string>OldPlugin</string></dict></plist>
        """
        try box.write("Plugins/Old.qlgenerator/Contents/Info.plist", Data(pluginPlist.utf8))
        try box.write("Plugins/Old.qlgenerator/Contents/MacOS/OldPlugin", x86Data)

        // Intel-only LaunchAgent executable
        let daemonExec = try box.write("Bin/legacy-agent", x86Data)
        let agentPlist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict>
            <key>Label</key><string>com.example.legacyagent</string>
            <key>Program</key><string>\(daemonExec.path)</string>
        </dict></plist>
        """
        try box.write("LaunchAgents/com.example.legacyagent.plist", Data(agentPlist.utf8))

        let appItem = InstalledAppItem(
            name: "Hybrid", bundleID: "com.example.hybrid", version: "1.0", url: appURL,
            architecture: .appleSilicon, isSystemApp: false, isRunning: false,
            isProtected: false, isInDownloads: false, appBundleBytes: 1000, supportDataBytes: 0,
            cacheBytes: 0, totalBytes: 1000, lastUsedDate: nil, dateAdded: nil, useCount: nil,
            unusedDays: nil, ageDays: nil, category: .keep, verdictReason: "", tags: [], relatedFiles: []
        )

        let report = RosettaAuditor.audit(
            apps: [appItem],
            pluginDirs: [box.path("Plugins")],
            launchPlistDirs: [box.path("LaunchAgents")]
        )

        let kinds = Set(report.intelOnly.map(\.kind))
        #expect(kinds.contains(.nestedBinary))
        #expect(kinds.contains(.systemPlugin))
        #expect(kinds.contains(.launchExecutable))
        #expect(report.intelOnly.count == 3)
    }
}
