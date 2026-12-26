import Foundation
import Testing
@testable import SharedCore

@Suite("v4.0 P1.1: OperationReceipt, signed VolumeObservation & receipt persistence")
struct StageP11ReceiptTests {

    @Test("VolumeObservation preserves positive, zero, negative, and nil deltas honestly")
    func signedDeltasArePreserved() {
        let gained = VolumeObservation(volumeID: "v1", volumeName: "Macintosh HD", before: 86_400_000_000, after: 89_500_000_000)
        #expect(gained.delta == 3_100_000_000)
        #expect(OperationReceipt.formattedSignedDelta(gained.delta).hasPrefix("+"))

        let unchanged = VolumeObservation(volumeID: "v1", volumeName: "Macintosh HD", before: 86_400_000_000, after: 86_400_000_000)
        #expect(unchanged.delta == 0)
        #expect(OperationReceipt.formattedSignedDelta(unchanged.delta) == "0 Б")

        let shrank = VolumeObservation(volumeID: "v1", volumeName: "Macintosh HD", before: 86_400_000_000, after: 86_190_000_000)
        #expect(shrank.delta == -210_000_000)
        #expect(OperationReceipt.formattedSignedDelta(shrank.delta).hasPrefix("−"))

        let unknown = VolumeObservation(volumeID: "v1", volumeName: "Macintosh HD", before: 100, after: nil)
        #expect(unknown.delta == nil)
        #expect(OperationReceipt.formattedSignedDelta(unknown.delta) == "—")
    }

    @Test("Trash receipt honestly explains zero free-space change and marks receipt reversible")
    func trashReceiptIsHonest() {
        let undoID = UUID()
        let receipt = OperationReceipt(
            planID: UUID(),
            undoEntryID: undoID,
            summary: "Удаление: Forma Studio",
            mode: .trash,
            movedToTrash: 2,
            processedAllocatedBytes: 4_200_000_000,
            observations: [VolumeObservation(volumeID: "root", volumeName: "Macintosh HD", before: 86_400_000_000, after: 86_400_000_000)],
            itemNames: ["Forma Studio.app", "Кэш предпросмотра"]
        )
        #expect(receipt.isFullyReversible)
        #expect(receipt.headlineTitle == "В Корзину macOS")
        #expect(receipt.honestyExplanation.contains("продолжают занимать место"))
    }

    @Test("Mixed Trash + Quarantine receipt explains administrator requirement clearly")
    func mixedReversibleReceipt() {
        let receipt = OperationReceipt(
            planID: UUID(),
            undoEntryID: UUID(),
            summary: "Удаление",
            mode: .trash,
            movedToTrash: 8,
            quarantined: 2,
            processedAllocatedBytes: 1_500_000_000
        )
        #expect(receipt.isMixedReversible)
        #expect(receipt.headlineTitle == "В Корзину 8 · В карантин 2")
        #expect(receipt.honestyExplanation.contains("пароль администратора"))
    }

    @Test("Permanent delete with negative concurrent write explains external writes and is never reversible")
    func permanentNegativeDelta() {
        let receipt = OperationReceipt(
            planID: UUID(),
            undoEntryID: nil,
            summary: "Очистка",
            mode: .permanentDelete,
            permanentlyDeleted: 3,
            processedAllocatedBytes: 4_200_000_000,
            observations: [VolumeObservation(volumeID: "root", volumeName: "Macintosh HD", before: 50_000_000_000, after: 49_790_000_000)]
        )
        #expect(!receipt.isFullyReversible)
        #expect(receipt.honestyExplanation.contains("стало меньше"))
    }

    @Test("OperationReceiptStore round-trips receipts atomically on disk")
    func storeRoundTrip() throws {
        let box = try Sandbox()
        let url = box.url.appendingPathComponent("receipts.json")
        let r = OperationReceipt(
            planID: UUID(),
            undoEntryID: UUID(),
            summary: "Test",
            mode: .trash,
            movedToTrash: 1,
            processedAllocatedBytes: 4096,
            observations: [VolumeObservation(volumeID: "root", volumeName: "Macintosh HD", before: 1000, after: 1000)],
            itemNames: ["Sample.app"]
        )
        OperationReceiptStore.save([r], to: url)
        let loaded = OperationReceiptStore.load(from: url)
        #expect(loaded.count == 1)
        #expect(loaded[0].planID == r.planID)
        #expect(loaded[0].undoEntryID == r.undoEntryID)
        #expect(loaded[0].observations.first?.delta == 0)
    }

    @Test("VolumeSampler samples root volume cleanly without throwing")
    func volumeSamplerReadsRootVolume() throws {
        let box = try Sandbox()
        let f = try box.write("probe.dat", bytes: 4096)
        let before = VolumeSampler.sampleBefore(urls: [f])
        #expect(before.count == 1)
        #expect((before[0].freeBefore ?? 0) > 0)
        let after = VolumeSampler.sampleAfter(baselines: before)
        #expect(after.count == 1)
        #expect(after[0].after != nil)
    }
}
