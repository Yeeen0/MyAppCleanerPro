import Foundation

/// Decides whether a ZIP is really a distribution of an application.
///
/// The old check looked for fragments such as "app" or "mac" in the file name, so "happy-photos.zip" and
/// "MacBook backup.zip" were listed as forgotten installers and pre-selected for deletion.
public enum InstallerArchive {
    private static let maximumDirectoryBytes = 8 * 1_048_576

    public static func containsApplication(at url: URL) -> Bool {
        guard let names = entryNames(at: url) else { return false }
        return looksLikeInstaller(entryNames: names)
    }

    /// An app (or an installer package) must sit near the top of the archive. A backup that happens to have
    /// an application somewhere deep inside is still the user's backup.
    static func looksLikeInstaller(entryNames: [String]) -> Bool {
        var topLevel = Set<String>()
        var hasInstaller = false
        for name in entryNames {
            let parts = name.split(separator: "/").map(String.init)
            guard let first = parts.first, first != "__MACOSX", first != ".DS_Store" else { continue }
            topLevel.insert(first)
            for part in parts.prefix(2) {
                let low = part.lowercased()
                if low.hasSuffix(".app") || low.hasSuffix(".pkg") || low.hasSuffix(".mpkg") || low.hasSuffix(".dmg") {
                    hasInstaller = true
                }
            }
        }
        return hasInstaller && topLevel.count <= 6
    }

    /// Reads names from the central directory at the end of the archive; file contents are never unpacked.
    static func entryNames(at url: URL) -> [String]? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size >= 22 else { return nil }

        let tailLength = min(size, 65_557)
        guard (try? handle.seek(toOffset: size - tailLength)) != nil,
              let tailData = try? handle.read(upToCount: Int(tailLength)) else { return nil }
        let tail = [UInt8](tailData)
        guard let end = lastIndex(of: [0x50, 0x4B, 0x05, 0x06], in: tail), end + 22 <= tail.count else { return nil }

        var length = UInt64(le32(tail, end + 12))
        var offset = UInt64(le32(tail, end + 16))
        if length == 0xFFFF_FFFF || offset == 0xFFFF_FFFF {
            // ZIP64: the 20-byte locator right before the end record points to the 64-bit record.
            guard end >= 20, le32(tail, end - 20) == 0x0706_4B50 else { return nil }
            let recordOffset = le64(tail, end - 20 + 8)
            guard recordOffset < size, (try? handle.seek(toOffset: recordOffset)) != nil,
                  let recordData = try? handle.read(upToCount: 56), recordData.count == 56 else { return nil }
            let record = [UInt8](recordData)
            guard le32(record, 0) == 0x0606_4B50 else { return nil }
            length = le64(record, 40)
            offset = le64(record, 48)
        }
        guard offset < size, length <= size - offset, length <= UInt64(maximumDirectoryBytes),
              (try? handle.seek(toOffset: offset)) != nil,
              let directoryData = try? handle.read(upToCount: Int(length)) else { return nil }

        let directory = [UInt8](directoryData)
        var names: [String] = []
        var at = 0
        while at + 46 <= directory.count, le32(directory, at) == 0x0201_4B50 {
            let nameLength = Int(le16(directory, at + 28))
            let skip = nameLength + Int(le16(directory, at + 30)) + Int(le16(directory, at + 32))
            guard at + 46 + nameLength <= directory.count else { break }
            names.append(String(decoding: directory[(at + 46)..<(at + 46 + nameLength)], as: UTF8.self))
            at += 46 + skip
        }
        return names
    }

    private static func lastIndex(of pattern: [UInt8], in bytes: [UInt8]) -> Int? {
        guard bytes.count >= pattern.count else { return nil }
        var index = bytes.count - pattern.count
        while index >= 0 {
            if Array(bytes[index..<(index + pattern.count)]) == pattern { return index }
            index -= 1
        }
        return nil
    }

    private static func le16(_ b: [UInt8], _ at: Int) -> UInt16 { UInt16(b[at]) | UInt16(b[at + 1]) << 8 }
    private static func le32(_ b: [UInt8], _ at: Int) -> UInt32 { UInt32(le16(b, at)) | UInt32(le16(b, at + 2)) << 16 }
    private static func le64(_ b: [UInt8], _ at: Int) -> UInt64 { UInt64(le32(b, at)) | UInt64(le32(b, at + 4)) << 32 }
}
