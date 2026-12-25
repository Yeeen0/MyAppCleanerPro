import Foundation
import Testing
@testable import SharedCore

@Suite("Scanner safety and accuracy")
struct ScannerSafetyTests {
    // MARK: Measuring

    @Test("Hard links are counted once, symlinks not at all, hidden files are included")
    func measuringLinks() throws {
        let box = try Sandbox()
        let original = try box.write("data/file.bin", bytes: 100_000)
        try box.write("data/.hidden", bytes: 50_000)
        try FileManager.default.linkItem(at: original, to: box.url.appendingPathComponent("data/link.bin"))
        try FileManager.default.createSymbolicLink(atPath: box.path("data/sym"), withDestinationPath: original.path)

        let measure = DirectoryMeasurer.measure(path: box.path("data"), cache: nil)
        #expect(measure.logicalBytes == 150_000)
        #expect(measure.fileCount == 2)
        #expect(DirectoryMeasurer.measure(path: box.path("data/sym"), cache: nil) == .zero)
        #expect(DirectoryMeasurer.measure(path: box.path("absent"), cache: nil) == .zero)
    }

    @Test("A sparse file reports the space it really takes")
    func sparseFile() throws {
        let box = try Sandbox()
        let file = try box.write("Docker.raw", Data())
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 400_000_000)
        try handle.close()
        let measure = DirectoryMeasurer.measure(path: file.path, cache: nil)
        #expect(measure.logicalBytes == 400_000_000)
        #expect(measure.allocatedBytes < 10_000_000)
        #expect(measure.isNoticeablySparse)
        #expect(!DirectoryMeasure(allocatedBytes: 900, logicalBytes: 1000, fileCount: 1).isNoticeablySparse)
    }

    @Test("One pass caches nested folders, and deleting a child invalidates its parents")
    func nestedCache() throws {
        let box = try Sandbox()
        try box.write("a/b/big.bin", bytes: 1_000_000)
        try box.write("a/c/other.bin", bytes: 1_000_000)
        let cache = DirectorySizeCache()
        cache.beginSession()
        defer { cache.endSession() }

        let whole = DirectoryMeasurer.measure(path: box.path("a"), cache: cache)
        #expect(whole.logicalBytes == 2_000_000)
        #expect(cache.measure(for: box.path("a/b"))?.logicalBytes == 1_000_000)

        try FileManager.default.removeItem(atPath: box.path("a/b"))
        cache.invalidate(path: box.path("a/b"))
        #expect(cache.measure(for: box.path("a")) == nil)
        #expect(cache.measure(for: box.path("a/c")) != nil)
        #expect(DirectoryMeasurer.measure(path: box.path("a"), cache: cache).logicalBytes == 1_000_000)
    }

    @Test("Nested cache sessions do not wipe each other")
    func nestedSessions() {
        let cache = DirectorySizeCache()
        cache.beginSession()
        cache.set("/x", value: 5)
        cache.beginSession()
        #expect(cache.get("/x") == 5)
        cache.endSession()
        #expect(cache.get("/x") == 5)
        cache.endSession()
        #expect(cache.get("/x") == nil)
        cache.set("/x", value: 5)
        #expect(cache.count == 0)
    }

    @Test("Every file of a wide tree is counted")
    func wideTree() throws {
        let box = try Sandbox()
        for index in 0..<300 { try box.write("many/\(index % 20)/\(index)", bytes: 10) }
        let measure = DirectoryMeasurer.measure(path: box.path("many"), cache: nil)
        #expect(measure.fileCount == 300)
        #expect(measure.logicalBytes == 3000)
    }

    @Test("Measuring stops when cancelled")
    func cancelledMeasure() throws {
        let box = try Sandbox()
        for index in 0..<1500 { try box.write("many/\(index)", bytes: 1) }
        let measure = DirectoryMeasurer.measure(path: box.path("many"), cache: nil, isCancelled: { true })
        #expect(measure.fileCount < 1500)
    }

    // MARK: Duplicates

    private func duplicates(in box: Sandbox, rule: DuplicateKeepRule = .oldest) -> [DuplicateFinder.Group] {
        DuplicateFinder.find(in: PersonalFileIndex.scan(roots: [box.url.path]), keepRule: rule)
    }

    @Test("Real copies are found; same-size different files are not")
    func realDuplicates() throws {
        let box = try Sandbox()
        try box.write("one.bin", bytes: 600_000, fill: 1)
        try box.write("one copy.bin", bytes: 600_000, fill: 1)
        try box.write("other.bin", bytes: 600_000, fill: 2)
        // Same first and last 64 KB, different middle: only the full hash can tell.
        var middle = Data(repeating: 1, count: 600_000)
        middle[300_000] = 9
        try box.write("middle.bin", middle)

        let groups = duplicates(in: box)
        #expect(groups.count == 1)
        #expect(groups.first?.files.map { ($0.path as NSString).lastPathComponent } == ["one.bin", "one copy.bin"])
    }

    @Test("Unreadable files are never called duplicates")
    func unreadableFilesAreNotDuplicates() {
        // Two same-size files that cannot be opened. They used to share the hash of an empty string.
        let ghosts = ["/nonexistent/a.bin", "/nonexistent/b.bin"].enumerated().map { index, path in
            PersonalFile(path: path, logicalBytes: 1_000_000, allocatedBytes: 1_000_000, modified: 0, device: 1, inode: UInt64(index), isDataless: false, isInsideProject: false)
        }
        #expect(DuplicateFinder.find(in: ghosts, keepRule: .oldest).isEmpty)
    }

    @Test("A file that is shorter than expected is not a duplicate")
    func truncatedFile() throws {
        let box = try Sandbox()
        let files = try ["a", "b"].enumerated().map { index, name in
            let url = try box.write(name, bytes: 600_000)
            return PersonalFile(path: url.path, logicalBytes: 900_000, allocatedBytes: 900_000, modified: 0, device: 1, inode: UInt64(index), isDataless: false, isInsideProject: false)
        }
        #expect(DuplicateFinder.find(in: files, keepRule: .oldest).isEmpty)
    }

    @Test("Files that exist only in iCloud are never opened")
    func datalessFilesAreSkipped() throws {
        let box = try Sandbox()
        let files = try ["a", "b"].enumerated().map { index, name in
            let url = try box.write(name, bytes: 600_000)
            return PersonalFile(path: url.path, logicalBytes: 600_000, allocatedBytes: 0, modified: 0, device: 1, inode: UInt64(index), isDataless: true, isInsideProject: false)
        }
        #expect(DuplicateFinder.find(in: files, keepRule: .oldest).isEmpty)
    }

    @Test("Hard links, source checkouts, dependencies and bundles are left alone")
    func duplicateExclusions() throws {
        let box = try Sandbox()
        let first = try box.write("a.bin", bytes: 600_000)
        try FileManager.default.linkItem(at: first, to: box.url.appendingPathComponent("hard.bin"))
        try box.folder("project/.git")
        try box.write("project/lib/a.bin", bytes: 600_000)
        try box.write("web/node_modules/pkg/a.bin", bytes: 600_000)
        try box.write("Photos.photoslibrary/originals/a.bin", bytes: 600_000)
        #expect(duplicates(in: box).isEmpty)

        // After the project folder ends, ordinary files count again.
        try box.write("zzz/a.bin", bytes: 600_000)
        #expect(duplicates(in: box).first?.files.count == 2)
    }

    @Test("Keep rules")
    func keepRules() {
        func file(_ path: String, _ modified: TimeInterval) -> PersonalFile {
            PersonalFile(path: path, logicalBytes: 1, allocatedBytes: 1, modified: modified, device: 1, inode: 1, isDataless: false, isInsideProject: false)
        }
        let old = file("/d/long/report.pdf", 10)
        let new = file("/d/report (1).pdf", 20)
        #expect(DuplicateFinder.shouldKeep(old, over: new, rule: .oldest))
        #expect(DuplicateFinder.shouldKeep(new, over: old, rule: .newest))
        #expect(DuplicateFinder.shouldKeep(new, over: old, rule: .shortestPath))
        // A name like "copy" loses even when its date is older.
        #expect(DuplicateFinder.shouldKeep(file("/d/a.pdf", 99), over: file("/d/a copy.pdf", 1), rule: .oldest))
    }

    @Test("The last surviving copy stops being a duplicate and is no longer selected")
    func lastCopyIsProtected() {
        let copies = [clutter("/a", group: "g", original: true), clutter("/b", group: "g", selected: true), clutter("/cc", group: "g", selected: true)]
        #expect(DuplicateGroupReconciler.normalized(copies).count == 3)

        let withoutOriginal = DuplicateGroupReconciler.normalized(Array(copies.dropFirst()))
        #expect(withoutOriginal.count == 2)
        #expect(withoutOriginal[0].isOriginalCopy && withoutOriginal[0].isProtected && !withoutOriginal[0].isSelected)
        #expect(withoutOriginal[0].category == .keep)
        #expect(!withoutOriginal[1].isOriginalCopy)

        #expect(DuplicateGroupReconciler.normalized([copies[1]]).isEmpty)
        let unrelated = clutter("/x.dmg", section: .installers)
        #expect(DuplicateGroupReconciler.normalized([copies[1], unrelated]).map(\.id) == [unrelated.id])
    }

    @Test("A copy is deleted only while another one is really on disk")
    func deletionNeedsSurvivor() {
        let all = [clutter("/a", group: "g", original: true), clutter("/b", group: "g"), clutter("/c", group: "g")]
        func split(_ items: [ClutterItem], sizes: [String: Int64]) -> (Int, Int) {
            let result = DuplicateGroupReconciler.splitBySurvivingCopy(deleting: items, all: all) { sizes[$0.path] }
            return (result.allowed.count, result.refused.count)
        }
        #expect(split([all[1], all[2]], sizes: ["/a": 5, "/b": 5, "/c": 5]) == (2, 0))
        // The original has been deleted or changed since the scan.
        #expect(split([all[1], all[2]], sizes: ["/b": 5, "/c": 5]) == (0, 2))
        #expect(split([all[1]], sizes: ["/a": 7, "/b": 5]) == (0, 1))
        #expect(split(all, sizes: ["/a": 5, "/b": 5, "/c": 5]) == (0, 3))
        let installer = clutter("/x.dmg", section: .installers)
        #expect(split([installer], sizes: [:]) == (1, 0))
    }

    // MARK: Leftovers and installers

    @Test("Leftovers with user data or recent changes are never pre-selected")
    func orphanPolicy() {
        let clean = OrphanPolicy.evaluate(sizeBytes: 50_000_000, daysSinceChange: 200, containsPreciousData: false)
        #expect(clean.category == .mustDelete && clean.isPreselected)
        let precious = OrphanPolicy.evaluate(sizeBytes: 50_000_000, daysSinceChange: 200, containsPreciousData: true)
        #expect(precious.category == .review && !precious.isPreselected)
        let recent = OrphanPolicy.evaluate(sizeBytes: 50_000_000, daysSinceChange: 0, containsPreciousData: false)
        #expect(recent.category == .review && !recent.isPreselected)
        #expect(!OrphanPolicy.evaluate(sizeBytes: 2_000_000, daysSinceChange: 200, containsPreciousData: false).isPreselected)
    }

    @Test("Precious data is recognised two levels deep, empty folders do not count")
    func preciousData() throws {
        let box = try Sandbox()
        try box.write("Browser/Default/Login Data", bytes: 10)
        try box.write("Game/saves/world.dat", bytes: 10)
        try box.write("Game2/worlds_local/w.db", bytes: 10)
        try box.write("Cache/blob", bytes: 10)
        try box.folder("Container/Data/Documents")
        #expect(OrphanPolicy.containsPreciousData(at: box.url.appendingPathComponent("Browser")))
        #expect(OrphanPolicy.containsPreciousData(at: box.url.appendingPathComponent("Game")))
        #expect(OrphanPolicy.containsPreciousData(at: box.url.appendingPathComponent("Game2")))
        #expect(!OrphanPolicy.containsPreciousData(at: box.url.appendingPathComponent("Cache")))
        #expect(!OrphanPolicy.containsPreciousData(at: box.url.appendingPathComponent("Container")))
        try box.write("Container/Data/Documents/thesis.docx", bytes: 10)
        #expect(OrphanPolicy.containsPreciousData(at: box.url.appendingPathComponent("Container")))
    }

    @Test("A ZIP is an installer only when an app is really inside")
    func installerArchives() {
        #expect(InstallerArchive.looksLikeInstaller(entryNames: ["Telegram.app/Contents/Info.plist", "__MACOSX/x"]))
        #expect(InstallerArchive.looksLikeInstaller(entryNames: ["Tool/", "Tool/Setup.pkg", "Tool/README.txt"]))
        #expect(!InstallerArchive.looksLikeInstaller(entryNames: ["happy/photo1.jpg", "happy/photo2.jpg"]))
        #expect(!InstallerArchive.looksLikeInstaller(entryNames: ["backup/Users/me/Applications/Foo.app/Contents/Info.plist"]))
        let bigBackup = (0..<20).map { "folder\($0)/file" } + ["Foo.app/Contents/Info.plist"]
        #expect(!InstallerArchive.looksLikeInstaller(entryNames: bigBackup))
    }

    @Test("Names are read from a real ZIP central directory")
    func zipDirectory() throws {
        let box = try Sandbox()
        let file = try box.write("a.zip", zip(names: ["Foo.app/Contents/Info.plist", "Приложение/файл.txt"]))
        #expect(InstallerArchive.entryNames(at: file) == ["Foo.app/Contents/Info.plist", "Приложение/файл.txt"])
        #expect(InstallerArchive.containsApplication(at: file))
        #expect(InstallerArchive.entryNames(at: try box.write("bad.zip", bytes: 5000)) == nil)
        #expect(InstallerArchive.entryNames(at: try box.write("tiny.zip", bytes: 3)) == nil)
        // A directory that claims to be larger than the file.
        var broken = zip(names: ["x"])
        broken.replaceSubrange((broken.count - 10)..<(broken.count - 6), with: [0xF0, 0xFF, 0xFF, 0x00])
        #expect(InstallerArchive.entryNames(at: try box.write("broken.zip", broken)) == nil)
    }

    private func zip(names: [String]) -> Data {
        func le16(_ v: Int) -> [UInt8] { [UInt8(v & 255), UInt8((v >> 8) & 255)] }
        func le32(_ v: Int) -> [UInt8] { le16(v & 0xFFFF) + le16(v >> 16) }
        func zeros(_ count: Int) -> [UInt8] { [UInt8](repeating: 0, count: count) }

        var directory: [UInt8] = []
        for name in names {
            let bytes = Array(name.utf8)
            directory += [0x50, 0x4B, 1, 2]
            directory += zeros(24)
            directory += le16(bytes.count)
            directory += zeros(16)
            directory += bytes
        }
        let local: [UInt8] = [0x50, 0x4B, 3, 4]
        var archive = local + directory
        archive += [0x50, 0x4B, 5, 6]
        archive += zeros(4)
        archive += le16(names.count)
        archive += le16(names.count)
        archive += le32(directory.count)
        archive += le32(local.count)
        archive += zeros(2)
        return Data(archive)
    }

    // MARK: Autostart

    @Test("Broken autostart is reported only when the program is certainly gone")
    func launchItemTargets() throws {
        let box = try Sandbox()
        let tool = try box.write("tool", bytes: 10)
        #expect(LaunchItemPolicy.executableExists(tool.path))
        #expect(!LaunchItemPolicy.executableExists(box.path("gone")))
        #expect(LaunchItemPolicy.executableExists("bash"))
        #expect(LaunchItemPolicy.executableExists(nil))
        #expect(LaunchItemPolicy.executableExists("/Volumes/Disk that is not connected/tool"))
    }

    @Test("An Apple label on a foreign program is not trusted")
    func appleImpostor() {
        #expect(LaunchItemPolicy.origin(label: "com.apple.update", executable: "/Users/me/.x/agent") == .imitatesApple)
        #expect(LaunchItemPolicy.origin(label: "com.apple.foo", executable: "/usr/libexec/foo") == .system)
        #expect(LaunchItemPolicy.origin(label: "com.google.keystone", executable: "/Users/me/x") == .thirdParty)
        #expect(LaunchItemPolicy.origin(label: "com.appcleanerpro.batteryd", executable: "/x") == .system)
    }

    // MARK: Protected paths

    @Test("Whole disks, home folders and iCloud roots cannot be deleted", arguments: [
        "/Volumes", "/Volumes/Backup", "/Users/somebody", "/Users/Shared", "/opt", "/opt/homebrew", "",
        // The root helper has another home folder, so these must not depend on the current user.
        "/Users/somebody/Library", "/Users/somebody/Documents", "/Users/somebody/Library/Keychains", "/Users/somebody/.ssh",
        "relative/path", "/Applications/Safari.app"
    ])
    func protectedRoots(path: String) {
        #expect(VerdictEngine.isHardCriticalPath(path))
    }

    @Test("Personal roots are protected, their contents are not")
    func personalRoots() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        for name in ["Library/Mobile Documents", "Library/CloudStorage", "Library/Mail", "Library/Keychains", ".ssh", ".Trash", "Documents"] {
            #expect(VerdictEngine.isHardCriticalPath("\(home)/\(name)"))
        }
        #expect(!VerdictEngine.isHardCriticalPath("\(home)/Library/Caches/com.example.app"))
        #expect(!VerdictEngine.isHardCriticalPath("\(home)/.Trash/old-game.iso"))
        #expect(!VerdictEngine.isHardCriticalPath("/Volumes/Backup/old.dmg"))
    }

    @Test("Large .fcpbundle is reported as one library package and its Render Files cache is detected")
    func fcpLibraryAndRenderCacheDetection() throws {
        let box = try Sandbox()
        let moviesDir = box.url.appendingPathComponent("Movies")
        let renderFile = moviesDir.appendingPathComponent("Demo.fcpbundle/Event1/Render Files/High Quality Media/frame.bin")
        let originalFile = moviesDir.appendingPathComponent("Demo.fcpbundle/Event1/Original Media/clip.mov")
        try FileManager.default.createDirectory(at: renderFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: originalFile.deletingLastPathComponent(), withIntermediateDirectories: true)

        let chunk = Data(repeating: 0x42, count: 1_048_576)
        FileManager.default.createFile(atPath: renderFile.path, contents: nil)
        let fh1 = try FileHandle(forWritingTo: renderFile)
        for _ in 0..<52 { try fh1.write(contentsOf: chunk) }
        try fh1.close()

        FileManager.default.createFile(atPath: originalFile.path, contents: nil)
        let fh2 = try FileHandle(forWritingTo: originalFile)
        for _ in 0..<52 { try fh2.write(contentsOf: chunk) }
        try fh2.close()

        let personal = PersonalFileIndex.scan(roots: [moviesDir.path])
        #expect(personal.count == 1)
        let pkg = try #require(personal.first)
        #expect(pkg.isPackage)
        #expect(pkg.url.lastPathComponent == "Demo.fcpbundle")

        let large = DeepDiskScanner().scanLargeFiles(in: personal, installedApps: [])
        #expect(large.count == 1)
        let item = try #require(large.first)
        #expect(item.tags.contains { $0.text == "Приложение удалено (Final Cut Pro)" })

        let renderCaches = DeepDiskScanner().scanFinalCutRenderCaches(moviesDirectory: moviesDir.path)
        #expect(renderCaches.count == 1)
        #expect(renderCaches[0].title == "Demo.fcpbundle → Render Files")
        #expect(renderCaches[0].category == .recommended)
        #expect(!renderCaches[0].isSelected)
    }

    // MARK: Deletion pipeline

    @Test("A dangling symlink is really removed, and so are odd file names")
    func danglingLinksAndNames() throws {
        let box = try Sandbox()
        try FileManager.default.createSymbolicLink(atPath: box.path("мёртвая ссылка"), withDestinationPath: "/nonexistent/target")
        try box.write("имя с пробелом 'и' \"кавычками\".txt", bytes: 5)
        let targets = ["мёртвая ссылка", "имя с пробелом 'и' \"кавычками\".txt", "уже удалён"].map {
            (url: box.url.appendingPathComponent($0), sizeBytes: Int64(5), isProtected: false)
        }
        let outcome = CleanupService.shredLocally(items: targets, quitRunning: false)
        #expect(outcome.movedURLs.count == 2)
        #expect(outcome.failed.isEmpty && outcome.needsElevation.isEmpty)
        #expect(!MetadataHelper.entryExists(atPath: box.path("мёртвая ссылка")))
    }

    @Test("Deletion stops between items when cancelled")
    func cancelledDeletion() throws {
        let box = try Sandbox()
        let targets = try (0..<5).map { (url: try box.write("f\($0)", bytes: 1), sizeBytes: Int64(1), isProtected: false) }
        var calls = 0
        let outcome = CleanupService.shredLocally(items: targets, quitRunning: false) {
            calls += 1
            return calls > 2
        }
        #expect(outcome.movedURLs.count == 2)
        #expect(MetadataHelper.entryExists(atPath: box.path("f4")))
    }

    @Test("Undo reports which files came back")
    func undoReportsRestored() throws {
        let box = try Sandbox()
        let file = try box.write("doc.txt", bytes: 5)
        let outcome = CleanupService.moveToTrash(items: [(url: file, sizeBytes: 5, isProtected: false)], summaryTitle: "t", recordHistory: false)
        let batch = try #require(outcome.batch)
        #expect(CleanupService.undoBatch(batch).restoredURLs == [file])
        #expect(CleanupService.undoBatch(batch).failed.count == 1)
    }

    @Test("Snapshots saved by v2.4 still open")
    func oldClutterItemDecodes() throws {
        let json = #"{"title":"a","subtitle":"","url":"file:///a","section":"duplicates","sizeBytes":1,"category":"keep","verdictReason":"","tags":[],"isProtected":false,"isSelected":false,"isOriginalCopy":false}"#
        #expect(try JSONDecoder().decode(ClutterItem.self, from: Data(json.utf8)).logicalBytes == nil)
    }
}

@Suite("Scan state")
struct ScanStateTests {
    @Test("Removed folders cover their contents but not their neighbours")
    func removedPaths() {
        let removed = RemovedPathSet(["/a/b", "/c"])
        #expect(removed.contains(URL(fileURLWithPath: "/a/b")))
        #expect(removed.contains(URL(fileURLWithPath: "/a/b/c/d.txt")))
        #expect(!removed.contains(URL(fileURLWithPath: "/a/bc")))
        #expect(!removed.contains(URL(fileURLWithPath: "/a")))
        #expect(!RemovedPathSet([]).contains(URL(fileURLWithPath: "/")))
    }

    @Test("Summary counts everything and frees only what is not protected")
    func summary() {
        let items = [
            clutter("/a", group: "g", original: true), clutter("/b", group: "g"),
            clutter("/c.dmg", section: .installers)
        ]
        let summary = ScanSummary(apps: [], clutter: items, audits: [])
        #expect(summary.sectionCounts[.duplicates] == 2)
        #expect(summary.sectionBytes[.duplicates] == 1_000_000)
        #expect(summary.categories[.mustDelete]?.count == 2)
        #expect(summary.reclaimable[.mustDelete] == 2_000_000)
        #expect(summary.reclaimable[.keep] == nil)
    }

    @Test("A deletion job reports removed files and refuses protected ones")
    func deletionJob() throws {
        let box = try Sandbox()
        let file = try box.write("f", bytes: 3)
        let locked = try box.write("locked", bytes: 3)
        // `appendHistory` writes to the user's folder, so only a job that removes nothing runs here.
        let job = DeletionJob(targets: [(url: locked, sizeBytes: 3, isProtected: true)], permanent: true, quitRunning: false, summary: "t", helperPath: nil)
        let report = DeletionRunner.run(job, isCancelled: { false }, onPhase: { _, _ in }, onProgress: { _ in })
        #expect(report.removedPaths.isEmpty && report.errors.count == 1)
        #expect(MetadataHelper.entryExists(atPath: locked.path))

        let cancelled = DeletionJob(targets: [(url: file, sizeBytes: 3, isProtected: false)], permanent: true, quitRunning: false, summary: "t", helperPath: nil)
        let stopped = DeletionRunner.run(cancelled, isCancelled: { true }, onPhase: { _, _ in }, onProgress: { _ in })
        #expect(stopped.wasCancelled && stopped.removedPaths.isEmpty && stopped.errors.isEmpty)
        #expect(MetadataHelper.entryExists(atPath: file.path))
    }
}
