import Foundation
import Testing
@testable import SharedCore

@Suite("Parsers and pure logic")
struct ParserTests {
    // MARK: Processes

    @Test("Output larger than a pipe buffer does not deadlock")
    func largeOutput() {
        let result = ProcessRunner.run("/bin/sh", ["-c", "head -c 300000 /dev/zero | tr '\\0' 'x'; echo err >&2"], timeout: 20, captureOutput: true)
        #expect(result.succeeded)
        #expect(result.stdout.count == 300_000)
        #expect(result.stderr == "err\n")
    }

    @Test("Timeouts, failures and missing programs are results, not crashes")
    func processFailures() {
        let slow = ProcessRunner.run("/bin/sleep", ["30"], timeout: 0.3)
        #expect(slow.timedOut && !slow.succeeded)
        #expect(ProcessRunner.run("/bin/sh", ["-c", "exit 3"]).exitCode == 3)
        let missing = ProcessRunner.run("/nonexistent/tool")
        #expect(!missing.launched && !missing.succeeded)
    }

    @Test("Shell and pkill escaping")
    func escaping() {
        #expect(ProcessRunner.shellQuote("it's") == "'it'\\''s'")
        #expect(ProcessRunner.administratorScript(for: #"echo "a\b""#) == #"do shell script "echo \"a\\b\"" with administrator privileges"#)
        #expect(ProcessRunner.pkillPattern(forPath: "/Applications/Notepad++ (x).app/") == #"/Applications/Notepad\+\+ \(x\)\.app/"#)
    }

    // MARK: Mach-O

    private func bigEndian(_ values: [UInt32]) -> [UInt8] {
        values.flatMap { value in [24, 16, 8, 0].map { UInt8((value >> UInt32($0)) & 0xFF) } }
    }

    @Test("Universal, thin and foreign headers")
    func machO() {
        let fat = Data(bigEndian([0xCAFE_BABE, 2, 0x0100_0007, 3, 0x4000, 1000, 14, 0x0100_000C, 0, 0x8000, 2000, 14]))
        let slices = MachOInspector.slices(header: fat, fileSize: 50_000)
        #expect(slices == [MachOSlice(cpu: .x86_64, offset: 0x4000, sizeBytes: 1000), MachOSlice(cpu: .arm64, offset: 0x8000, sizeBytes: 2000)])
        #expect(MachOInspector.architecture(of: slices) == .universal)

        let thin = Data([0xCF, 0xFA, 0xED, 0xFE, 0x0C, 0x00, 0x00, 0x01])
        #expect(MachOInspector.slices(header: thin, fileSize: 777) == [MachOSlice(cpu: .arm64, offset: 0, sizeBytes: 777)])

        // A Java class starts with the same magic; 0x34 is its version, not a slice count.
        #expect(MachOInspector.slices(header: Data(bigEndian([0xCAFE_BABE, 0x34, 0, 0])), fileSize: 16).isEmpty)
        #expect(MachOInspector.slices(header: Data([1, 2, 3]), fileSize: 3).isEmpty)
        // Declares two slices, contains one.
        #expect(MachOInspector.slices(header: fat.prefix(30), fileSize: 30).count == 1)
    }

    // MARK: Time Machine

    @Test("Only Time Machine snapshots are listed")
    func snapshots() throws {
        let output = """
        Snapshots for disk /:
        com.apple.TimeMachine.2026-12-22-184412.local
        com.apple.os.update-0123456789ABCDEF
        com.apple.TimeMachine.2026-12-23-090000.local
        com.apple.TimeMachine.garbage
        """
        let found = TimeMachineSnapshots.parse(output)
        #expect(found.map(\.stamp) == ["2026-12-22-184412", "2026-12-23-090000"])
        #expect(try #require(found[0].date) < #require(found[1].date))
    }

    @Test("Snapshot stamps cannot smuggle arguments", arguments: [
        "", "/", "2026-12-22", "2026-12-22-18441a", "2026-12-22-184412 /", "--all-snapshots-xx", "2026-12-22-18441\u{0663}", "2026-12-22-184412\n"
    ])
    func badStamps(stamp: String) {
        #expect(!TimeMachineSnapshots.isValidStamp(stamp))
    }

    // MARK: Autostart

    @Test("launchctl print-disabled, old and new format")
    func disabledServices() {
        let output = """
        disabled services = {
            "com.example.off" => disabled
            "com.example.on" => enabled
            "com.example.oldoff" => true
            "com.example.oldon" => false
        }
        """
        #expect(PersistenceAuditor.parseDisabled(output) == ["com.example.off", "com.example.oldoff"])
    }

    @Test("Crontab lines without comments and variables")
    func crontab() {
        #expect(PersistenceAuditor.parseCrontab("# c\nPATH=/usr/bin\n\n0 5 * * * /usr/local/bin/backup --all=1\n@reboot x") == ["0 5 * * * /usr/local/bin/backup --all=1", "@reboot x"])
    }

    @Test("Autostart entries are read from the plist, protected ones cannot be switched")
    func persistenceItem() throws {
        let box = try Sandbox()
        func plist(_ name: String, _ content: [String: Any]) throws -> URL {
            try box.write(name, PropertyListSerialization.data(fromPropertyList: content, format: .xml, options: 0))
        }
        let gone = try plist("a.plist", ["Label": "com.example.gone", "ProgramArguments": [box.path("gone"), "-x"], "RunAtLoad": true])
        let item = PersistenceAuditor.inspect(plist: gone, kind: .userAgent, disabled: ["com.example.gone"])
        #expect(item.trust == .missingFile && item.runsAtLoad && item.isDisabled && item.canToggle)

        let daemon = PersistenceAuditor.inspect(plist: gone, kind: .daemon, disabled: [])
        #expect(!daemon.canToggle)
        #expect(PersistenceAuditor.setEnabled(false, item: daemon) != nil)

        let own = try plist("b.plist", ["Label": "com.appcleanerpro.batteryd", "Program": "/x"])
        #expect(!PersistenceAuditor.inspect(plist: own, kind: .userAgent, disabled: []).canToggle)

        let damaged = try box.write("c.plist", bytes: 20)
        #expect(PersistenceAuditor.inspect(plist: damaged, kind: .userAgent, disabled: []).label == "c")
    }

    @Test("Developer names from certificate summaries")
    func signerNames() {
        #expect(CodeSignatureInspector.displayName(certificateSummary: "Developer ID Application: Google LLC (EQHXZ8M8AV)", team: "EQHXZ8M8AV") == "Google LLC (EQHXZ8M8AV)")
        #expect(CodeSignatureInspector.displayName(certificateSummary: "Apple Mac OS Application Signing", team: nil) == "Apple Mac OS Application Signing")
    }

    // MARK: Ollama

    private func digest(_ char: Character) -> String { "sha256:" + String(repeating: char, count: 64) }

    private func ollama(_ box: Sandbox) throws -> OllamaLibrary {
        func manifest(_ path: String, _ layers: [Character]) throws {
            let list = layers.map { #"{"digest":"\#(digest($0))","size":1}"# }.joined(separator: ",")
            try box.write("manifests/registry.ollama.ai/\(path)", Data(#"{"config":{"digest":"\#(digest("c"))"},"layers":[\#(list)]}"#.utf8))
        }
        for char in "abcd" { try box.write("blobs/sha256-\(String(repeating: char, count: 64))", bytes: 40_000) }
        try manifest("library/llama3.2/latest", ["a", "b"])
        try manifest("library/llama3.2/copy", ["a", "d"])
        try manifest("someone/tuned/7b", ["a"])
        return OllamaLibrary(root: box.url)
    }

    @Test("Deleting one Ollama model keeps blobs that other models use")
    func ollamaSharedBlobs() throws {
        let box = try Sandbox()
        let library = try ollama(box)
        let models = library.models()
        #expect(Set(models.map(\.displayName)) == ["llama3.2:latest", "llama3.2:copy", "someone/tuned:7b"])

        let latest = try #require(models.first { $0.displayName == "llama3.2:latest" })
        #expect(latest.exclusiveBlobs.map(\.lastPathComponent) == ["sha256-" + String(repeating: "b", count: 64)])
        #expect(latest.totalBytes > latest.exclusiveBytes)
        #expect(library.removalURLs(forManifest: latest.manifestURL).count == 2)
        // Nothing of its own: only the manifest goes.
        let tuned = try #require(models.first { $0.displayName == "someone/tuned:7b" })
        #expect(library.removalURLs(forManifest: tuned.manifestURL) == [tuned.manifestURL])
    }

    @Test("An unreadable manifest blocks deletion, a hostile digest is ignored")
    func ollamaDamagedStore() throws {
        let box = try Sandbox()
        let library = try ollama(box)
        let manifest = try #require(library.models().first).manifestURL
        try box.write("manifests/registry.ollama.ai/library/evil/latest", Data(#"{"layers":[{"digest":"sha256:../../../../etc/passwd"}]}"#.utf8))
        #expect(library.models().first { $0.displayName == "evil:latest" }?.exclusiveBlobs.isEmpty == true)

        try box.write("manifests/registry.ollama.ai/library/broken/latest", Data("{".utf8))
        #expect(library.models().isEmpty)
        #expect(library.removalURLs(forManifest: manifest).isEmpty)
    }

    @Test("Developer storage is grouped by what can be recreated")
    func devStorage() throws {
        let box = try Sandbox()
        try box.write("Library/Developer/Xcode/DerivedData/MyApp-abcdefghijklmnopqrstuvwxyzab/x", bytes: 50_000)
        try box.write("Library/Developer/Xcode/Archives/2026-01-01/Release.xcarchive/x", bytes: 50_000)
        try box.write(".cache/huggingface/hub/models--org--name/blobs/x", bytes: 50_000)
        try box.write(".lmstudio/models/pub/model/file.gguf", bytes: 50_000)
        try box.write(".cache/whisper/large-v3.pt", bytes: 50_000)
        try box.write(".npm/_cacache/x", bytes: 50_000)
        try box.write(".colima/disk", bytes: 50_000)
        try box.write("Library/Caches/pip/tiny", bytes: 10)
        let items = DevStorageScanner(home: box.url, minimumBytes: 40_000).scan()
        let byTitle = Dictionary(uniqueKeysWithValues: items.map { ($0.title, $0) })
        #expect(Set(byTitle.keys) == ["MyApp", "Release", "org/name", "pub/model", "large-v3", "npm", "Colima"])
        #expect(byTitle["MyApp"]?.removal == .rebuildable)
        #expect(byTitle["Release"]?.removal == .needsReview)
        #expect(byTitle["npm"]?.removal == .rebuildable)
        #expect(byTitle["org/name"]?.removal == .needsReview)
        #expect(byTitle["pub/model"]?.detail == "LM Studio · GGUF")
        #expect(byTitle["Colima"]?.canDelete == false)
    }

    // MARK: Updates and Homebrew

    @Test("Version comparison", arguments: [
        ("1.10", "1.9", ComparisonResult.orderedDescending), ("2.0", "2.0.0", .orderedSame), ("2.0b1", "2.0", .orderedAscending),
        ("1.0-beta.2", "1.0-beta.10", .orderedAscending), ("v3.1", "v3.1", .orderedSame), ("4120", "4119.5", .orderedDescending)
    ])
    func versions(lhs: String, rhs: String, expected: ComparisonResult) {
        #expect(VersionComparator.compare(lhs, rhs) == expected)
    }

    @Test("Sparkle feeds: attributes, elements, channels and system requirements")
    func appcast() throws {
        let xml = """
        <?xml version="1.0"?><rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel>
        <item><enclosure url="https://x/1.zip" sparkle:version="100" sparkle:shortVersionString="1.0"/></item>
        <item><sparkle:version>200</sparkle:version><sparkle:shortVersionString>2.0</sparkle:shortVersionString></item>
        <item><sparkle:version>300</sparkle:version><sparkle:channel>beta</sparkle:channel></item>
        <item><sparkle:version>400</sparkle:version><sparkle:minimumSystemVersion>99.0</sparkle:minimumSystemVersion></item>
        </channel></rss>
        """
        let items = AppcastParser.parse(Data(xml.utf8))
        #expect(items.count == 4)
        let latest = try #require(AppcastParser.latest(in: items, systemVersion: "15.6"))
        #expect(latest.displayVersion == "2.0")
        #expect(AppcastParser.isNewer(latest, thanBuild: "150", shortVersion: "9.9"))
        #expect(!AppcastParser.isNewer(latest, thanBuild: "200", shortVersion: "1.0"))
        #expect(!AppcastParser.isNewer(latest, thanBuild: nil, shortVersion: nil))
        #expect(AppcastParser.parse(Data("<html>".utf8)).isEmpty)
    }

    @Test("Only HTTPS feeds are used")
    func updateSource() throws {
        let box = try Sandbox()
        func app(_ name: String, feed: String) throws -> URL {
            let plist: [String: Any] = ["SUFeedURL": feed, "CFBundleVersion": "7", "CFBundleShortVersionString": "1.2"]
            try box.write("\(name).app/Contents/Info.plist", PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0))
            return box.url.appendingPathComponent("\(name).app")
        }
        #expect(UpdateSource(appURL: try app("Good", feed: "https://x.com/a.xml"), name: "Good")?.build == "7")
        #expect(UpdateSource(appURL: try app("Plain", feed: "http://x.com/a.xml"), name: "Plain") == nil)
        #expect(UpdateSource(appURL: box.url.appendingPathComponent("None.app"), name: "None") == nil)
    }

    @Test("Casks are matched by the app inside the Caskroom")
    func casks() throws {
        let box = try Sandbox()
        try box.folder("firefox/133.0/Firefox.app")
        try box.folder("firefox/.metadata")
        let index = HomebrewCaskIndex(caskrooms: [box.url])
        #expect(index.token(forApp: URL(fileURLWithPath: "/Applications/Firefox.app")) == "firefox")
        #expect(index.token(forApp: URL(fileURLWithPath: "/Applications/Safari.app")) == nil)
        #expect(HomebrewCaskIndex(caskrooms: [box.url.appendingPathComponent("none")]).isEmpty)
    }

    // MARK: Treemap, palette, links, growth

    @Test("Treemap areas are proportional, inside the bounds and do not overlap")
    func treemap() {
        let bounds = TreemapLayout.Rect(x: 10, y: 20, width: 600, height: 400)
        let values: [Double] = [500, 300, 120, 80, 40, 40, 10, 5, 5, 0]
        let rects = TreemapLayout.squarify(values, in: bounds)
        #expect(rects.count == values.count)
        let scale = bounds.area / values.reduce(0, +)
        for (value, rect) in zip(values, rects) {
            #expect(abs(rect.area - value * scale) < 0.01)
            #expect(rect.x >= bounds.x - 0.01 && rect.y >= bounds.y - 0.01)
            #expect(rect.x + rect.width <= bounds.x + bounds.width + 0.01)
            #expect(rect.y + rect.height <= bounds.y + bounds.height + 0.01)
        }
        for i in rects.indices {
            for j in rects.indices where j > i {
                let (a, b) = (rects[i], rects[j])
                let w = min(a.x + a.width, b.x + b.width) - max(a.x, b.x)
                let h = min(a.y + a.height, b.y + b.height) - max(a.y, b.y)
                #expect(w < 0.01 || h < 0.01)
            }
        }
        // Squarified means readable: the biggest tile is no thin strip.
        #expect(max(rects[0].width / rects[0].height, rects[0].height / rects[0].width) < 2)
    }

    @Test("DiskPathBreadcrumbs terminates cleanly at root and preserves ancestors")
    func diskBreadcrumbs() {
        let root = DiskPathBreadcrumbs.urls(for: URL(fileURLWithPath: "/"))
        #expect(root.map(\.path) == ["/"])
        let home = DiskPathBreadcrumbs.urls(for: URL(fileURLWithPath: "/Users/alice"))
        #expect(home.map(\.path) == ["/", "/Users", "/Users/alice"])
        let deep = DiskPathBreadcrumbs.urls(for: URL(fileURLWithPath: "/Users/alice/Games/Generals"))
        #expect(deep.map(\.path) == ["/", "/Users", "/Users/alice", "/Users/alice/Games", "/Users/alice/Games/Generals"])
    }

    @Test("Treemap survives degenerate input")
    func treemapEdges() {
        let bounds = TreemapLayout.Rect(x: 0, y: 0, width: 100, height: 100)
        #expect(TreemapLayout.squarify([], in: bounds).isEmpty)
        #expect(TreemapLayout.squarify([0, 0], in: bounds).allSatisfy { $0.area == 0 })
        #expect(TreemapLayout.squarify([.nan, 1], in: bounds)[1].area == 10_000)
        #expect(TreemapLayout.squarify([1], in: .init(x: 0, y: 0, width: 0, height: 50))[0].area == 0)
        #expect(TreemapLayout.squarify([1], in: bounds)[0].contains(x: 50, y: 50))
    }

    @Test("Palette ranking")
    func fuzzy() throws {
        func score(_ query: String, _ text: String) -> Int? { FuzzyMatcher.score(query: query, in: text) }
        #expect(try #require(score("бат", "Батарея и лимит")) > #require(score("бат", "Лимит батареи")))
        #expect(score("чрм", "Google Chrome") == nil)
        #expect(score("gchr", "Google Chrome") != nil)
        #expect(score("go chr", "Google Chrome") != nil)
        #expect(score("xyz", "Google Chrome") == nil)
        #expect(score("подключенные", "Подключённые диски") != nil)
        #expect(score("  ", "x") == 0)
    }

    @Test("Links change the battery only within the slider's range")
    func urlCommands() throws {
        func parse(_ text: String) throws -> AppURLCommand? { AppURLCommand.parse(try #require(URL(string: text))) }
        #expect(try parse("appcleanerpro://battery?limit=80&topup=0") == .battery(.init(limitPercent: 80, topUpOnce: false)))
        #expect(try parse("appcleanerpro://battery?limit=5") == .open)
        #expect(try parse("appcleanerpro://battery?limit=500&enabled=on") == .battery(.init(enabled: true)))
        #expect(try parse("appcleanerpro://absolute-delete?path=/a&path=relative") == .queueForDeletion(paths: ["/a"]))
        #expect(try parse("appcleanerpro://hide-item?path=/a%20b") == .setHidden(true, paths: ["/a b"]))
        #expect(try parse("appcleanerpro://hide-item") == .open)
        #expect(try parse("https://example.com/battery?limit=80") == nil)

        var config = BatteryLimitConfig(enabled: true, limitPercent: 90)
        AppURLCommand.BatteryChange(limitPercent: 100).apply(to: &config)
        #expect(!config.enabled)
        AppURLCommand.BatteryChange(limitPercent: 80).apply(to: &config)
        #expect(config.enabled && config.limitPercent == 80)
    }

    @Test("Growth shows the folder that grew, not its parents or new installs")
    func growth() throws {
        func index(_ sizes: [String: Int64]) -> ScanSizeIndex { ScanSizeIndex(date: Date(timeIntervalSince1970: 0), sizes: sizes.mapValues { $0 * 1_000_000 }) }
        let before = index(["/L": 1000, "/L/Chrome": 500, "/L/Slack": 300, "/L/Small": 100])
        let after = index(["/L": 1900, "/L/Chrome": 1350, "/L/Slack": 290, "/L/Small": 150, "/L/New": 5000])
        let grown = ScanGrowth.compare(previous: before, current: after)
        #expect(grown.map(\.path) == ["/L/Chrome"])
        #expect(grown.first?.deltaBytes == 850_000_000)

        let box = try Sandbox()
        let file = box.url.appendingPathComponent("sizes.json")
        ScanGrowth.save(after, to: file)
        #expect(ScanGrowth.load(from: file) == after)
        #expect(ScanGrowth.load(from: box.url) == nil)
    }

    @Test("Finder preference values of every type")
    func finderFlag() {
        #expect(FinderHiddenFilesHelper.isTrue(NSNumber(value: true)))
        #expect(FinderHiddenFilesHelper.isTrue("YES") && FinderHiddenFilesHelper.isTrue("1"))
        #expect(!FinderHiddenFilesHelper.isTrue("0") && !FinderHiddenFilesHelper.isTrue(nil))
    }

    @Test("Extension names follow localisation placeholders")
    func extensionNames() throws {
        let box = try Sandbox()
        try box.write("ext/1.0/manifest.json", Data(#"{"name":"__MSG_appName__","default_locale":"en"}"#.utf8))
        try box.write("ext/1.0/_locales/en/messages.json", Data(#"{"appname":{"message":"Ad Blocker"}}"#.utf8))
        try box.write("plain/2/manifest.json", Data(#"{"name":"Plain"}"#.utf8))
        #expect(BrowserExtensionName.resolve(in: box.url.appendingPathComponent("ext")) == "Ad Blocker")
        #expect(BrowserExtensionName.resolve(in: box.url.appendingPathComponent("plain")) == "Plain")
        #expect(BrowserExtensionName.resolve(in: box.url.appendingPathComponent("none")) == nil)
    }
}
