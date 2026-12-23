import Foundation

/// One CPU slice of a Mach-O executable.
public struct MachOSlice: Equatable, Sendable {
    public enum CPU: Equatable, Sendable {
        case arm64
        case x86_64
        case other(UInt32)
    }

    public let cpu: CPU
    public let offset: UInt64
    public let sizeBytes: Int64
}

/// Reads Mach-O and universal ("fat") headers natively, without `lipo` or `file`.
public enum MachOInspector {
    private static let cpuARM64: UInt32 = 0x0100_000C
    private static let cpuX86_64: UInt32 = 0x0100_0007
    /// Java class files share the 0xCAFEBABE magic; their "slice count" is a version number of 45 or more.
    private static let maxPlausibleSlices = 30

    public static func slices(at url: URL) -> [MachOSlice] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 4096) else { return [] }
        let size = (try? handle.seekToEnd()).map { Int64($0) } ?? 0
        return slices(header: header, fileSize: size)
    }

    public static func slices(header: Data, fileSize: Int64) -> [MachOSlice] {
        let bytes = [UInt8](header)
        guard bytes.count >= 8 else { return [] }

        func be32(_ at: Int) -> UInt32 {
            (UInt32(bytes[at]) << 24) | (UInt32(bytes[at + 1]) << 16) | (UInt32(bytes[at + 2]) << 8) | UInt32(bytes[at + 3])
        }
        func be64(_ at: Int) -> UInt64 { (UInt64(be32(at)) << 32) | UInt64(be32(at + 4)) }
        func le32(_ at: Int) -> UInt32 { be32(at).byteSwapped }

        if le32(0) == 0xFEED_FACF {
            return [MachOSlice(cpu: cpu(le32(4)), offset: 0, sizeBytes: fileSize)]
        }

        let magic = be32(0)
        guard magic == 0xCAFE_BABE || magic == 0xCAFE_BABF else { return [] }
        let is64 = (magic == 0xCAFE_BABF)
        let entrySize = is64 ? 32 : 20
        let declared = Int(be32(4))
        guard (1...maxPlausibleSlices).contains(declared) else { return [] }

        var found: [MachOSlice] = []
        for i in 0..<declared {
            let base = 8 + i * entrySize
            guard base + entrySize <= bytes.count else { break }
            let offset = is64 ? be64(base + 8) : UInt64(be32(base + 8))
            let size = is64 ? be64(base + 16) : UInt64(be32(base + 12))
            guard size <= UInt64(Int64.max) else { continue }
            found.append(MachOSlice(cpu: cpu(be32(base)), offset: offset, sizeBytes: Int64(size)))
        }
        return found
    }

    public static func architecture(of slices: [MachOSlice]) -> AppArchitecture {
        let hasARM = slices.contains { $0.cpu == .arm64 }
        let hasIntel = slices.contains { $0.cpu == .x86_64 }
        switch (hasARM, hasIntel) {
        case (true, true): return .universal
        case (true, false): return .appleSilicon
        case (false, true): return .intelRosetta
        case (false, false): return .unknown
        }
    }

    /// Intel code inside universal binaries of an app bundle. Informational only: removing it would break
    /// the developer's signature and notarization, so the app never strips anything.
    public static func intelBytes(inApp appURL: URL, maxFiles: Int = 4000) -> Int64 {
        let contents = appURL.appendingPathComponent("Contents")
        guard let walker = FileManager.default.enumerator(
            at: contents,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [],
            errorHandler: { _, _ in true }
        ) else { return 0 }

        let codeExtensions: Set<String> = ["", "dylib", "so", "node", "bundle"]
        var total: Int64 = 0
        var checked = 0
        for case let url as URL in walker {
            guard codeExtensions.contains(url.pathExtension.lowercased()),
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true, (values.fileSize ?? 0) >= 16_384 else { continue }
            checked += 1
            if checked > maxFiles { break }
            let found = slices(at: url)
            guard found.contains(where: { $0.cpu == .arm64 }) else { continue }
            total += found.filter { $0.cpu == .x86_64 }.reduce(Int64(0)) { $0 + $1.sizeBytes }
        }
        return total
    }

    private static func cpu(_ raw: UInt32) -> MachOSlice.CPU {
        switch raw {
        case cpuARM64: return .arm64
        case cpuX86_64: return .x86_64
        default: return .other(raw)
        }
    }
}
