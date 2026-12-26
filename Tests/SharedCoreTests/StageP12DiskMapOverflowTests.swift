import Foundation
import Testing
@testable import SharedCore

@Suite("v4.0 P1.2: Disk Map >120 overflow totals and Slice comparison ratios")
struct StageP12DiskMapOverflowTests {

    @Test("DiskTreeScanner.scanDetailed reports exact totalFolderBytes and overflow tail beyond maxChildren=120")
    func scanDetailedCountsBeyond120Items() throws {
        let box = try Sandbox()
        let root = try box.folder("wide_dir")
        for i in 1...135 {
            let name = String(format: "file_%03d.bin", i)
            try box.write("wide_dir/\(name)", bytes: 4096)
        }

        let result = DiskTreeScanner.scanDetailed(at: root, includeHidden: true, maxChildren: 120, populateSubchildren: false)
        #expect(!result.isRootUnreadable)
        #expect(result.nodes.count == 120)
        #expect(result.tailCount == 15)
        #expect(result.tailBytes > 0)

        let visibleSum = result.nodes.reduce(Int64(0)) { $0 + $1.allocatedBytes }
        #expect(visibleSum + result.tailBytes == result.totalFolderBytes)
        #expect(result.totalFolderBytes > visibleSum)
    }

    @Test("DiskSliceComparison computes exact cutRatio for growth and nil for shrink or unchanged")
    func sliceComparisonMath() throws {
        let grew = DiskSliceComparison(
            path: "/Users/test/Library/Developer/Xcode/DerivedData",
            beforeBytes: 11_600_000_000,
            afterBytes: 24_000_000_000,
            baselineLabel: "18 дек."
        )
        #expect(grew.isGrowth)
        #expect(grew.deltaBytes == 12_400_000_000)
        let ratio = try #require(grew.cutRatio)
        #expect(abs(ratio - (11.6 / 24.0)) < 0.001)

        let shrank = DiskSliceComparison(path: "/tmp/a", beforeBytes: 10_000, afterBytes: 5_000, baselineLabel: "prev")
        #expect(!shrank.isGrowth)
        #expect(shrank.cutRatio == nil)
        #expect(shrank.deltaBytes == -5_000)

        let brandNew = DiskSliceComparison(path: "/tmp/b", beforeBytes: 0, afterBytes: 10_000, baselineLabel: "prev")
        #expect(!brandNew.isGrowth)
        #expect(brandNew.cutRatio == nil)
    }
}
